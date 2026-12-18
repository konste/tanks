import Foundation

/// The upstream v0.8.0 merge (2026-11-12) retired the old multi-source `ClaudeAuthStore` /
/// `ClaudeCredentials` stack in favor of its new `AccountProviderRuntime`/`ClaudeSession` system —
/// this source never used that stack (it reads two specific named keychain items directly, not a
/// probed multi-source candidate list), so it keeps its own minimal copy of just the OAuth
/// document/config/refresh-response shapes the deleted files used to provide.
struct ClaudeOAuthConfig: Hashable, Sendable {
    var usageURL: URL
    var refreshURL: URL
    var clientID: String
}

struct ClaudeOAuth: Codable, Hashable, Sendable {
    var accessToken: String?
    var refreshToken: String?
    var expiresAt: Double?
    var subscriptionType: String?
    var rateLimitTier: String?
    var scopes: [String]?
}

/// Claude Code owns this document, including MCP logins and fields Tanks does not know about. Keep
/// its original JSON alongside the typed view rather than re-encoding that partial model.
struct ClaudeCredentialsFile: Hashable, Sendable {
    let claudeAiOauth: ClaudeOAuth?
    private let document: Data

    init?(data: Data) {
        struct OAuthFields: Decodable {
            var claudeAiOauth: ClaudeOAuth?
        }
        guard let fields = try? JSONDecoder().decode(OAuthFields.self, from: data) else { return nil }
        claudeAiOauth = fields.claudeAiOauth
        document = data
    }

    func mergingRotatedOAuth(_ oauth: ClaudeOAuth) throws -> String {
        guard var object = try JSONSerialization.jsonObject(with: document) as? [String: Any],
              var storedOAuth = object["claudeAiOauth"] as? [String: Any]
        else { throw TankSourceError.refreshFailed("credentials changed") }
        // These are the only fields returned by the refresh endpoint. Leave metadata, unknown
        // nested fields, and every other credential in the document untouched.
        if let accessToken = oauth.accessToken { storedOAuth["accessToken"] = accessToken }
        if let refreshToken = oauth.refreshToken { storedOAuth["refreshToken"] = refreshToken }
        if let expiresAt = oauth.expiresAt { storedOAuth["expiresAt"] = expiresAt }
        object["claudeAiOauth"] = storedOAuth
        let data = try JSONSerialization.data(withJSONObject: object)
        return String(decoding: data, as: UTF8.self)
    }
}

struct ClaudeRefreshResponse: Decodable, Hashable, Sendable {
    var accessToken: String
    var refreshToken: String?
    var expiresIn: Double?

    enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
        case refreshToken = "refresh_token"
        case expiresIn = "expires_in"
    }
}

/// Claude Code subscription usage for one account, read with that account's own OAuth token.
///
/// The signed-in account's token is the live `Claude Code-credentials` keychain item; the other
/// account's is the parked copy `claude_account_switch` keeps. Both are read and written through
/// `/usr/bin/security` (the accessor already does this), the one path that never trips a keychain
/// ACL prompt for an ad-hoc-signed dev build. A refreshed token pair is written back to the item it
/// came from, so a later `acc` borrow finds a valid parked credential.
struct ClaudeTankSource: TankSource {
    static let prodConfig = ClaudeOAuthConfig(
        usageURL: URL(string: "https://api.anthropic.com/api/oauth/usage")!,
        refreshURL: URL(string: "https://platform.claude.com/v1/oauth/token")!,
        clientID: "9d1c250a-e61b-44d9-88ed-5944d1962f5e"
    )

    /// The panel matches this text to offer the copyable `loginCommand`.
    static let signInExpired = "CLI sign-in expired"

    /// One line that signs the CLI back in as `email`, opening the browser with the email filled in.
    static func loginCommand(email: String) -> String { "claude auth login --email \(email)" }

    var account: TankAccount
    var config: TanksConfig
    var keychain: KeychainAccessing = SecurityKeychainAccessor()
    var files: TextFileAccessing = LocalTextFileAccessor()
    var client = ClaudeUsageClient()
    var now: @Sendable () -> Date = Date.init

    /// The marker file `claude_account_switch` maintains (`konstantin` / `admin`).
    func isActive() -> Bool {
        let path = config.claudeActiveMarkerPath.expandingTilde
        let marker = (try? files.readText(path))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return marker == config.claudeMarkerNames[account.id.slot.rawValue]
    }

    var keychainService: String {
        isActive() ? config.claudeLiveKeychainService : (config.claudeParkedKeychainServices[account.id.slot.rawValue] ?? "")
    }

    func fetch() async throws -> AccountReading {
        var reading = try await fetchUsage()
        // Reset grants restore the 5-hour and weekly bars, which the Enterprise plan does not have.
        // The ask is the same usage endpoint on the same token, so it is skipped while switching is
        // off (2026-12-17: the shared endpoint limit was exceeded).
        if !TanksConfig.claudeSwitchingDisabled {
            reading.resetCredits = await resetCredits()
        }
        return reading
    }

    /// Unredeemed free resets (Anthropic's reset grants). Anthropic rate-limits this request hard
    /// when polled, so each account asks at most once an hour; between asks, and when an ask fails,
    /// the last answer stands. Reads the token without refreshing it: the usage read refreshes the
    /// parked one, and Claude Code refreshes the live one.
    private func resetCredits() async -> ResetCredits? {
        let key = account.id.description
        let at = now()
        if let cached = await ClaudeGrantCache.shared.entry(key), at.timeIntervalSince(cached.askedAt) < 3600 {
            return cached.value
        }
        let previous = await ClaudeGrantCache.shared.entry(key)?.value
        guard let credentials = try? loadCredentials(service: keychainService),
              let token = credentials.claudeAiOauth?.accessToken, !token.isEmpty,
              let response = try? await client.fetchResetGrants(accessToken: token),
              let status = try? ClaudeUsageMapper.mapResetGrantStatus(response)
        else {
            await ClaudeGrantCache.shared.set(key, value: previous, askedAt: at)
            return previous
        }
        // "Not eligible" (Anthropic answers `ineligible_reason: "surface"` to this client) says
        // nothing about the pocket, so it prints no line; a 0 there would read as a fact.
        guard status.eligible else {
            await ClaudeGrantCache.shared.set(key, value: nil, askedAt: at)
            return nil
        }
        let grants = status.availableGrants(now: at)
        let value = ResetCredits(items: grants.flatMap { grant in
            Array(repeating: ResetCredits.Item(title: grant.kind.title.capitalizedFirstOnly, expiry: grant.endsAt), count: grant.resetsLeft)
        })
        await ClaudeGrantCache.shared.set(key, value: value, askedAt: at)
        return value
    }

    private func fetchUsage() async throws -> AccountReading {
        if isActive() {
            if let reading = allowanceProbeReading() { return reading }
            if let (backoff, reason) = allowanceProbeBackoff() {
                // The probe backs off for two causes. A dead CLI login (live keychain item blanked by
                // Claude Code once its refresh window closed, 2026-12-07) needs a sign-in, which
                // the panel prints; a 429 is a plain wait.
                if reason.contains("credentials expired") {
                    throw TankSourceError.refreshFailed(Self.signInExpired)
                }
                throw TankSourceError.rateLimited(retryAfterSeconds: backoff)
            }
        }

        let service = keychainService
        let credentials = try loadCredentials(service: service)
        guard var oauth = credentials.claudeAiOauth, let token = oauth.accessToken, !token.isEmpty else {
            throw TankSourceError.notSignedIn("empty token in \(service.hasSuffix("credentials") ? "live" : "parked") item")
        }
        if needsRefresh(oauth) {
            oauth = try await refreshFreshest(service: service, fallback: oauth)
            try save(credentials, oauth: oauth, service: service)
        }

        try await verifyIdentity(accessToken: oauth.accessToken ?? "")

        var response = try await client.fetchUsage(accessToken: oauth.accessToken ?? "", config: Self.prodConfig)
        if response.statusCode == 401 {
            oauth = try await refreshFreshest(service: service, fallback: oauth)
            try save(credentials, oauth: oauth, service: service)
            try await verifyIdentity(accessToken: oauth.accessToken ?? "")
            response = try await client.fetchUsage(accessToken: oauth.accessToken ?? "", config: Self.prodConfig)
        }
        if response.statusCode == 429 {
            let retryAfter = response.retryAfter(now: now()).map { Int($0.rounded(.up)) }
            throw TankSourceError.rateLimited(retryAfterSeconds: retryAfter)
        }
        guard (200..<300).contains(response.statusCode) else { throw TankSourceError.http(response.statusCode) }
        guard let body = ProviderParse.jsonObject(response.body) else { throw TankSourceError.invalidBody("not JSON") }
        return AccountReading(
            account: account,
            plan: Self.formatPlan(subscriptionType: oauth.subscriptionType, rateLimitTier: oauth.rateLimitTier),
            tanks: Self.tanks(from: body, now: now()),
            fetchedAt: now()
        )
    }

    /// Upstream's `AccountProviderRuntime` refactor (v0.8.0) replaced the stored-login plan label with
    /// one derived from a live profile fetch; Tanks still formats straight from the stored OAuth
    /// document, so this keeps the small formatter the deleted `ClaudeUsageMapper.formatPlan` provided.
    private static func formatPlan(subscriptionType: String?, rateLimitTier: String?) -> String? {
        guard let raw = subscriptionType?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        let base = raw.titleCased(separator: { $0 == " " }, lowercasingTail: true)
        guard let tier = rateLimitTier, let match = tier.range(of: #"\d+x"#, options: .regularExpression) else {
            return base
        }
        return "\(base) \(tier[match])"
    }

    // MARK: - allowance_probe.py shortcut

    /// Best-effort: reads `allowance_probe.py`'s own last reading for this account instead of
    /// hitting the usage endpoint again. `nil` for any reason (file missing, wrong account, marked
    /// stale, aged out, unrecognized schema) falls straight through to the normal fetch below.
    private func allowanceProbeReading() -> AccountReading? {
        guard let text = try? files.readTextIfPresent(config.claudeAllowanceProbeStatePath.expandingTilde),
              let data = text.data(using: .utf8), let doc = ProviderParse.jsonObject(data)
        else { return nil }
        guard let docAccount = doc["account"] as? String,
              docAccount.caseInsensitiveCompare(account.email) == .orderedSame,
              doc["stale"] as? Bool != true
        else { return nil }
        guard let readAtText = doc["read_at"] as? String, let readAt = OpenUsageISO8601.date(from: readAtText),
              now().timeIntervalSince(readAt) <= config.claudeAllowanceProbeMaxAge
        else { return nil }

        // Enterprise plan (2026-12-17): the probe writes a `spend` block and empty bars.
        if let spend = doc["spend"] as? [String: Any], let tank = Self.probeSpend(spend) {
            return AccountReading(account: account, plan: "Enterprise", tanks: [tank], fetchedAt: readAt)
        }
        var tanks: [Tank] = []
        if let t = Self.probeWindow(doc["five_hour"], key: "5-hour", label: "5-hour", period: Self.sessionSeconds) {
            tanks.append(t)
        }
        if let t = Self.probeWindow(doc["weekly_all"], key: "week", label: "week", period: Self.weekSeconds) {
            tanks.append(t)
        }
        if let scoped = doc["weekly_scoped"] as? [String: Any], let model = scoped["model"] as? String,
           let t = Self.probeWindow(scoped, key: model.lowercased(), label: model, period: Self.weekSeconds) {
            tanks.append(t)
        }
        if let credits = doc["credits"] as? [String: Any], credits["enabled"] as? Bool == true,
           let usedMinor = ProviderParse.number(credits["used_minor"]) {
            let limitMinor = ProviderParse.number(credits["limit_minor"]) ?? 0
            tanks.append(Tank(
                key: "credits", label: "credits (paid)", used: usedMinor / 100, limit: limitMinor / 100,
                format: .dollars, isPaid: true
            ))
        }
        guard !tanks.isEmpty else { return nil }
        return AccountReading(account: account, plan: nil, tanks: tanks, fetchedAt: readAt)
    }

    /// The probe's `spend` block as the month spend bar: dollars against the monthly maximum, its
    /// window the billing period the probe states (calendar month, Pacific).
    static func probeSpend(_ spend: [String: Any]) -> Tank? {
        // `limit_usd` is null when the account has no monthly maximum (seen from 08:24 PST
        // 2026-12-17): the bar is then dollars spent this month with no cap (limit 0).
        guard let used = ProviderParse.number(spend["used_usd"]) else { return nil }
        let limit = ProviderParse.number(spend["limit_usd"]).map { max($0, 0) } ?? 0
        let start = (spend["period_start"] as? String).flatMap(OpenUsageISO8601.date(from:))
        let end = (spend["period_end"] as? String).flatMap(OpenUsageISO8601.date(from:))
        var tank = spendTank(used: used, limit: limit, start: start, end: end)
        tank.pacePerHour = ProviderParse.number(spend["daily_rate_usd"]).map { $0 / 24 }
        return tank
    }

    /// One bar, `spend`, in dollars against the monthly maximum. Not `isPaid`: on the Enterprise
    /// plan this is the whole meter, and the window rules project it like any capped window.
    static func spendTank(used: Double, limit: Double, start: Date?, end: Date?) -> Tank {
        let period = zip2(start, end).map { $1.timeIntervalSince($0) } ?? 30 * 86400
        return Tank(key: "month", label: "spend", used: used, limit: limit, format: .dollars,
                    resetsAt: end, periodSeconds: period, startsAt: start)
    }

    /// The current calendar month in Pacific time, the period the probe assumes.
    static func calendarMonth(containing date: Date) -> (start: Date, end: Date)? {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "America/Los_Angeles") ?? .current
        guard let start = cal.dateInterval(of: .month, for: date) else { return nil }
        return (start.start, start.end)
    }

    private static func zip2(_ a: Date?, _ b: Date?) -> (Date, Date)? {
        guard let a, let b else { return nil }
        return (a, b)
    }

    private static func probeWindow(_ value: Any?, key: String, label: String, period: TimeInterval) -> Tank? {
        guard let object = value as? [String: Any], let used = ProviderParse.number(object["percent"]) else { return nil }
        let resets = (object["resets_at"] as? String).flatMap(OpenUsageISO8601.date(from:))
        return Tank(key: key, label: label, used: used, limit: 100, format: .percent, resetsAt: resets, periodSeconds: period)
    }

    /// `nil` means no active backoff (file missing, unparsable, or `next_allowed_at` already past):
    /// the caller proceeds to its own fetch as normal. Otherwise the whole seconds still left to wait
    /// and the probe's stated reason.
    private func allowanceProbeBackoff() -> (seconds: Int, reason: String)? {
        guard let text = try? files.readTextIfPresent(config.claudeAllowanceProbeBackoffPath.expandingTilde),
              let data = text.data(using: .utf8), let doc = ProviderParse.jsonObject(data),
              let nextText = doc["next_allowed_at"] as? String, let next = OpenUsageISO8601.date(from: nextText)
        else { return nil }
        let remaining = next.timeIntervalSince(now())
        guard remaining > 0 else { return nil }
        return (Int(remaining.rounded(.up)), doc["reason"] as? String ?? "")
    }

    // MARK: - Mapping

    static let sessionSeconds: TimeInterval = 5 * 3600
    static let weekSeconds: TimeInterval = 7 * 86400

    static func tanks(from body: [String: Any], now: Date = Date()) -> [Tank] {
        // Enterprise plan (2026-12-17): no five_hour or seven_day bars, only monthly spend.
        if body["five_hour"] as? [String: Any] == nil, body["seven_day"] as? [String: Any] == nil,
           (body["limits"] as? [Any] ?? []).isEmpty,
           let extra = body["extra_usage"] as? [String: Any], extra["is_enabled"] as? Bool == true,
           let usedCents = ProviderParse.number(extra["used_credits"]) {
            let limitCents = ProviderParse.number(extra["monthly_limit"]) ?? 0
            let month = calendarMonth(containing: now)
            return [spendTank(used: usedCents / 100, limit: max(limitCents, 0) / 100, start: month?.start, end: month?.end)]
        }
        var tanks: [Tank] = []
        if let t = window(body["five_hour"], key: "5-hour", label: "5-hour", period: sessionSeconds) { tanks.append(t) }
        if let t = window(body["seven_day"], key: "week", label: "week", period: weekSeconds) { tanks.append(t) }
        for entry in body["limits"] as? [Any] ?? [] {
            guard let object = entry as? [String: Any],
                  object["kind"] as? String == "weekly_scoped",
                  let scope = object["scope"] as? [String: Any],
                  let model = scope["model"] as? [String: Any],
                  let name = model["display_name"] as? String,
                  let percent = ProviderParse.number(object["percent"])
            else { continue }
            let share = ProviderParse.number(object["share_percent"]).map { " of the \(Int($0))% share" }
            tanks.append(Tank(
                key: name.lowercased(), label: name, used: percent, limit: 100, format: .percent,
                resetsAt: resetDate(object["resets_at"]), periodSeconds: weekSeconds, note: share
            ))
        }
        if let extra = body["extra_usage"] as? [String: Any], extra["is_enabled"] as? Bool == true,
           let usedCents = ProviderParse.number(extra["used_credits"]) {
            let limitCents = ProviderParse.number(extra["monthly_limit"]) ?? 0
            tanks.append(Tank(
                key: "credits", label: "credits (paid)", used: usedCents / 100, limit: limitCents / 100,
                format: .dollars, isPaid: true
            ))
        }
        return tanks
    }

    private static func window(_ value: Any?, key: String, label: String, period: TimeInterval) -> Tank? {
        guard let object = value as? [String: Any], let used = ProviderParse.number(object["utilization"]) else { return nil }
        return Tank(key: key, label: label, used: used, limit: 100, format: .percent,
                    resetsAt: resetDate(object["resets_at"]), periodSeconds: period)
    }

    private static func resetDate(_ value: Any?) -> Date? {
        if let text = value as? String, let date = OpenUsageISO8601.date(from: text) { return date }
        guard let number = ProviderParse.number(value), number.isFinite else { return nil }
        return Date(timeIntervalSince1970: abs(number) < 1e10 ? number : number / 1000)
    }

    /// A valid, non-expired token in the live keychain item can still belong to the wrong seat —
    /// `claude_account_switch`'s idempotency check only reads the marker file (found 2026-10-09:
    /// admin's token sat live under a "konstantin" marker for days). Verified by account UUID
    /// (`/api/oauth/profile`), permanent per seat, not the monthly extra-usage cap: that cap is
    /// ordinary billing config and moves on its own (found 2026-11-09 — both seats' caps dropped
    /// to $1,000 the same day, which a cap-based check mistook for a wrong-seat swap). Best-effort:
    /// a profile-fetch hiccup doesn't block a usage reading that otherwise works.
    private func verifyIdentity(accessToken: String) async throws {
        guard let expected = config.claudeExpectedAccountID[account.id.slot.rawValue] else { return }
        let response = try? await client.fetchProfile(accessToken: accessToken)
        guard let response, (200..<300).contains(response.statusCode),
              let profile = try? ClaudeUsageClient.decodeProfile(response)
        else { return }
        guard profile.account.uuid.caseInsensitiveCompare(expected) == .orderedSame else {
            throw TankSourceError.notSignedIn(
                "live keychain item is the wrong seat (account \(profile.account.uuid), expected \(expected) for \(account.email)) — run claude then /login"
            )
        }
    }

    // MARK: - Credentials

    private func loadCredentials(service: String) throws -> ClaudeCredentialsFile {
        guard !service.isEmpty else { throw TankSourceError.notSignedIn("no keychain item configured") }
        guard let text = try keychain.readGenericPassword(service: service, account: NSUserName()),
              let data = text.data(using: .utf8)
        else { throw TankSourceError.notSignedIn("keychain item \(service) missing") }
        guard let credentials = ClaudeCredentialsFile(data: data) else {
            throw TankSourceError.notSignedIn("keychain item unreadable")
        }
        return credentials
    }

    private func save(_ credentials: ClaudeCredentialsFile, oauth: ClaudeOAuth, service: String) throws {
        let text = try credentials.mergingRotatedOAuth(oauth)
        try keychain.writeGenericPasswordForCurrentUser(service: service, value: text)
        AppLog.info(.auth, "claude \(account.id): rotated token written back (\(service.hasSuffix("credentials") ? "live" : "parked"))")
    }

    private func needsRefresh(_ oauth: ClaudeOAuth) -> Bool {
        guard let expiresAt = oauth.expiresAt else { return false }
        return expiresAt - now().timeIntervalSince1970 * 1000 <= 5 * 60 * 1000
    }

    /// Re-reads the keychain item right before refreshing: `claude_account_switch` or the real
    /// `claude` CLI can rotate this same item between our read at the top of `fetch()` and here, and
    /// sending its superseded refresh_token races whatever the live item already holds — Anthropic's
    /// reuse detection then revokes the whole token family, which is permanent and un-self-healing
    /// (found 2026-11-09: an account switch took out both Claude accounts for days). Mirrors Codex's
    /// `reloadLiveAuth` guard against the identical class of race.
    private func refreshFreshest(service: String, fallback: ClaudeOAuth) async throws -> ClaudeOAuth {
        let live = (try? loadCredentials(service: service))?.claudeAiOauth
        if let live, let liveToken = live.accessToken, !liveToken.isEmpty, !needsRefresh(live) {
            return live
        }
        return try await refresh(live ?? fallback)
    }

    private func refresh(_ oauth: ClaudeOAuth) async throws -> ClaudeOAuth {
        guard let refreshToken = oauth.refreshToken, !refreshToken.isEmpty else {
            throw TankSourceError.refreshFailed("no refresh token")
        }
        let response = try await client.refreshToken(refreshToken, config: Self.prodConfig)
        guard (200..<300).contains(response.statusCode) else {
            throw TankSourceError.refreshFailed("HTTP \(response.statusCode)")
        }
        guard let refreshed = try? JSONDecoder().decode(ClaudeRefreshResponse.self, from: response.body) else {
            throw TankSourceError.refreshFailed("undecodable body")
        }
        var updated = oauth
        updated.accessToken = refreshed.accessToken
        if let newRefresh = refreshed.refreshToken, !newRefresh.isEmpty { updated.refreshToken = newRefresh }
        if let expiresIn = refreshed.expiresIn {
            updated.expiresAt = (now().timeIntervalSince1970 + expiresIn) * 1000
        }
        return updated
    }
}

/// The last reset-grant answer per Claude account, shared across polls (the source is a value type
/// rebuilt per poll in tests, but one instance per account in the app).
actor ClaudeGrantCache {
    static let shared = ClaudeGrantCache()
    private var entries: [String: (askedAt: Date, value: ResetCredits?)] = [:]

    func entry(_ key: String) -> (askedAt: Date, value: ResetCredits?)? { entries[key] }

    func set(_ key: String, value: ResetCredits?, askedAt: Date) {
        entries[key] = (askedAt, value)
    }
}

private extension String {
    /// `Full Reset` → `Full reset`, matching how Codex titles its credits.
    var capitalizedFirstOnly: String { prefix(1).uppercased() + dropFirst().lowercased() }
}
