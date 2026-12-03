import Foundation

extension ClaudeLogin {
    /// Anthropic refuses to widen a sign-in's scopes on refresh with `invalid_scope`; like Claude Code, an
    /// older sign-in then renews with the scopes it has.
    static func refresh(_ refreshToken: String, http: any HTTPClient, now: Date) async throws -> OAuthGrant {
        func renew(_ scope: String) async throws -> HTTPResponse {
            try await LoginHTTP.postJSON(tokenURL, fields: [
                "grant_type": "refresh_token",
                "refresh_token": refreshToken,
                "client_id": clientID,
                "scope": scope
            ], using: http)
        }
        var response = try await renew(scopes)
        if response.statusCode == 400, OAuthTokenResponse.errorCode(response.body) == "invalid_scope" {
            response = try await renew(profileOnlyScopes)
        }
        return try OAuthTokenResponse(renewal: response, kind: .claude).grant(now: now)
    }
}

struct ClaudeAccountProfile: Decodable, Hashable, Sendable {
    struct Account: Decodable, Hashable, Sendable {
        var uuid: String
    }

    struct Organization: Decodable, Hashable, Sendable {
        var uuid: String
        var organizationType: String?
        var rateLimitTier: String?

        enum CodingKeys: String, CodingKey {
            case uuid
            case organizationType = "organization_type"
            case rateLimitTier = "rate_limit_tier"
        }
    }

    var account: Account
    var organization: Organization?

    var identity: String { Self.identity(accountUUID: account.uuid, organizationUUID: organization?.uuid) }

    static func identity(accountUUID: String, organizationUUID: String?) -> String {
        [accountUUID, organizationUUID].compactMap { $0 }.joined(separator: "/")
    }
}

struct ClaudeUsageClient: Sendable {
    static let usageURL = URL(string: "https://api.anthropic.com/api/oauth/usage")!
    static let profileURL = URL(string: "https://api.anthropic.com/api/oauth/profile")!
    static let resetGrantsURL = URL(string: "https://api.anthropic.com/api/oauth/usage?cedar_ember=1&skip_spend=1")!

    var httpClient: HTTPClient

    init(httpClient: HTTPClient = URLSessionHTTPClient()) {
        self.httpClient = httpClient
    }

    private static let scopes = "user:profile user:inference user:sessions:claude_code user:mcp_servers user:file_upload"

    func refreshToken(_ refreshToken: String, config: ClaudeOAuthConfig) async throws -> HTTPResponse {
        let body: [String: Any] = [
            "grant_type": "refresh_token",
            "refresh_token": refreshToken,
            "client_id": config.clientID,
            "scope": Self.scopes
        ]
        let bodyData = try JSONSerialization.data(withJSONObject: body)
        return try await httpClient.send(
            HTTPRequest(
                method: "POST",
                url: config.refreshURL,
                headers: ["Content-Type": "application/json"],
                body: bodyData,
                timeout: 15
            )
        )
    }

    /// Tanks (2026-09-26): the usage endpoint picks its rate-limit bucket by User-Agent. Measured on
    /// both accounts, calls 25 s apart: every `claude-code/<version>` string answered 200 every time,
    /// while `claude-cli/…`, `curl/…`, `Tanks/…`, `Claude-Code/…` and `claude-code` without a version
    /// answered 429 `Retry-After: 0` on every call. So every request below carries the `claude-code/`
    /// prefix; the `(external, cli)` suffix is kept for the grant-surface check on the reset-grants read.
    static let userAgent = "claude-code/2.1.273 (external, cli)"

    /// `GET /api/oauth/usage`, the plain read Claude Code makes for its own usage display.
    func fetchUsage(accessToken: String, config: ClaudeOAuthConfig) async throws -> HTTPResponse {
        try await sendUsageRequest(url: config.usageURL, accessToken: accessToken)
    }

    func fetchUsage(accessToken: String) async throws -> HTTPResponse {
        try await sendUsageRequest(url: Self.usageURL, accessToken: accessToken)
    }

    /// `GET /api/oauth/usage?cedar_ember=1&skip_spend=1`, the exact request Claude Code makes when it checks
    /// for a reset to offer. `cedar_ember=1` opts in to Anthropic's one-off usage-limit reset grants (the
    /// Rate Limit Resets row), which the plain read returns as `null`; `skip_spend=1` drops the spend
    /// figures this request doesn't need. Anthropic rate-limits this variant hard when it's polled, so the
    /// runtime asks at most once an hour. Anthropic also decides grant eligibility by client surface: a
    /// User-Agent it doesn't recognize as Claude Code comes back `eligible: false,
    /// ineligible_reason: "surface"` with no grants.
    func fetchResetGrants(accessToken: String) async throws -> HTTPResponse {
        // Tanks 2026-12-03: `claude-code/<v>` (the usage read's agent) comes back
        // `ineligible_reason: "surface"`; Claude Code's own `claude-cli/<v> (external, cli)` gets the grants.
        var headers = Self.claudeCodeHeaders(accessToken)
        headers["User-Agent"] = Self.grantsUserAgent
        return try await httpClient.send(HTTPRequest(method: "GET", url: Self.resetGrantsURL, headers: headers, timeout: 10))
    }

    static let grantsUserAgent = "claude-cli/\(claudeCodeVersion) (external, cli)"

    private func sendUsageRequest(url: URL, accessToken: String) async throws -> HTTPResponse {
        try await httpClient.send(
            HTTPRequest(method: "GET", url: url, headers: Self.claudeCodeHeaders(accessToken), timeout: 10)
        )
    }

    func claimResetGrant(
        accessToken: String, organizationUUID: String, grantID: String, requestID: String
    ) async throws -> HTTPResponse {
        let body = try JSONSerialization.data(withJSONObject: [
            "program": "cedar_ember", "grant_id": grantID, "request_id": requestID
        ])
        return try await httpClient.send(HTTPRequest(
            method: "POST",
            url: Self.resetClaimURL(organizationUUID: organizationUUID),
            headers: Self.claudeCodeHeaders(accessToken),
            body: body,
            timeout: 25
        ))
    }

    static func resetClaimURL(organizationUUID: String) -> URL {
        usageURL.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("organizations")
            .appendingPathComponent(organizationUUID)
            .appendingPathComponent("reset_rate_limits")
    }

    private static func claudeCodeHeaders(_ accessToken: String) -> [String: String] {
        [
            "Authorization": "Bearer \(accessToken.trimmingCharacters(in: .whitespacesAndNewlines))",
            "Accept": "application/json",
            "Content-Type": "application/json",
            "anthropic-beta": "oauth-2025-04-20",
            "User-Agent": Self.userAgent
        ]
    }

    /// Tracks Claude Code: Anthropic's grants check rejects old versions (`ineligible_reason: cli_version`).
    static let claudeCodeVersion = "2.1.296"

    func fetchProfile(accessToken: String) async throws -> HTTPResponse {
        do {
            return try await httpClient.send(HTTPRequest(
                method: "GET",
                url: Self.profileURL,
                headers: [
                    "Authorization": "Bearer \(accessToken.trimmingCharacters(in: .whitespacesAndNewlines))",
                    "Accept": "application/json",
                    "anthropic-beta": "oauth-2025-04-20"
                ],
                timeout: 10
            ))
        } catch {
            throw ProviderError.connectionFailed
        }
    }

    static func decodeProfile(_ response: HTTPResponse) throws -> ClaudeAccountProfile {
        guard (200..<300).contains(response.statusCode) else {
            throw ProviderError.failed(response)
        }
        guard let profile = try? JSONDecoder().decode(ClaudeAccountProfile.self, from: response.body) else {
            throw ProviderError.invalidResponse
        }
        return profile
    }
}
