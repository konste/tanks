import Foundation

/// The six accounts and where their credentials live. Defaults describe this Mac; an optional
/// `~/.config/tanks/config.json` overrides the emails (same keys as the JSON below).
struct TanksConfig: Sendable, Codable {
    struct AccountConfig: Sendable, Codable {
        var primary: String
        var secondary: String
    }

    var claude: AccountConfig
    var codex: AccountConfig
    var cursor: AccountConfig

    /// Keychain items `claude_account_switch` keeps: the live item for the signed-in account and
    /// one parked copy per account. Which is which follows the marker file below.
    var claudeLiveKeychainService = "Claude Code-credentials"
    var claudeParkedKeychainServices = [
        AccountSlot.primary.rawValue: "Claude Code-credentials-parked-konstantin",
        AccountSlot.secondary.rawValue: "Claude Code-credentials-parked-admin",
    ]
    var claudeActiveMarkerPath = "~/Library/Application Support/Claude-active-account"
    /// `konstantin` / `admin` as the marker file spells them.
    var claudeMarkerNames = [AccountSlot.primary.rawValue: "konstantin", AccountSlot.secondary.rawValue: "admin"]
    var claudeSwitchTool = "~/.chief-data/code/bin/acc"

    /// Each seat's permanent Anthropic account UUID, from `/api/oauth/profile` (2026-11-09) —
    /// `claude_account_switch`'s "already on X" check only reads the marker file, never the token
    /// itself: found 2026-10-09 that admin's token sat in the live keychain item under a
    /// "konstantin" marker for days, valid and non-empty, so every surface (including this one)
    /// reported konstantin as fine while showing admin's usage. This used to compare each seat's
    /// monthly extra-usage cap instead, which looked stable but is ordinary billing config: both
    /// seats' caps dropped to $1,000 the same day (2026-11-09), which the cap check mistook for a
    /// wrong-seat swap. The account UUID Anthropic assigns a seat never changes. A mismatch here
    /// means the live item needs `claude` + `/login`, not a config change.
    var claudeExpectedAccountID: [String: String] = [
        AccountSlot.primary.rawValue: "0b7fdb16-5b9f-4a7e-89bb-5081d7b6908d", // konstantin@trase.ai
        AccountSlot.secondary.rawValue: "dac58c3e-e8f2-4c03-8b1e-2c222ba79e2b", // admin-konstantin@trase.ai
    ]

    /// `allowance_probe.py`'s own output for the signed-in Claude account, rewritten every 60s by
    /// its launchd job (`com.konste.allowance_probe`, the fleet's allowance-brake input, which never
    /// stops). Tanks reads this instead of calling `/api/oauth/usage` a second time for the active
    /// account (2026-11-10): the endpoint admits roughly one read per two minutes per token, Tanks
    /// and the probe share that one live token, and the two independent pollers collided
    /// constantly — each one's call stealing the other's budget, so Tanks' own resulting 429s held
    /// the active account's cards gray for up to an hour at a stretch, repeatedly, all day. A
    /// missing, mismatched-account, marked-stale, or aged-out file falls back to Tanks' own fetch.
    var claudeAllowanceProbeStatePath = "~/.chief-data/run/allowance-state.json"
    /// Older than this (or the file marks itself stale), the probe's reading is skipped in favor of
    /// Tanks' own fetch — covers the probe's launchd job being unloaded or crashed outright.
    /// 25 min since 2026-12-17: the probe now reads every 10 min (spend moves slowly, and the
    /// endpoint answered 429 for an hour at the 3-min cadence), so a 10-min cutoff would send
    /// Tanks to its own fetch on the same token at every tick boundary.
    var claudeAllowanceProbeMaxAge: TimeInterval = 25 * 60
    /// `allowance_probe.py`'s own backoff state after a 429: `next_allowed_at` is when its next call
    /// is permitted. Tanks honors this for the active account too (2026-11-10, found by Chief) — a
    /// direct fetch here almost certainly hits the same 429 on the same shared live token, and for
    /// the two hours this went unhandled, each of Tanks' own failed 120s-cadence attempts most
    /// likely reset the probe's 3600s penalty rather than letting it expire. A missing file or a
    /// past `next_allowed_at` is not a backoff; Tanks fetches as normal.
    var claudeAllowanceProbeBackoffPath = "~/.chief-data/run/state/allowance-probe-backoff.json"

    var codexLiveAuthPath = "~/.codex/auth.json"
    /// Tanks' own copies of `auth.json`, one per account; the one whose email is not in the live
    /// file is the parked account. Created by `codex login` under `CODEX_HOME=<dir>`.
    var codexParkedAuthDir = "~/.codex-tanks"
    var codexBinary = "/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin/codex"

    /// Cursor Admin API key (Enterprise): keychain generic password, account = the macOS user.
    var cursorAdminKeyKeychainService = "tanks-cursor-admin-key"
    /// The Cursor account normally used; the Admin API does not say which client is signed in.
    var cursorActiveSlot: AccountSlot = .primary
    /// The team's monthly on-demand cap in dollars. The Admin API does not return it; the value is
    /// what the dashboard's `get-hard-limit` reported for team 7238493 on 2026-09-26 (28500), and
    /// `~/.config/tanks/config.json` overrides it when the team changes the cap.
    var cursorTeamOnDemandLimitDollars: Double? = 28500

    var pollInterval: TimeInterval = 60
    /// Claude's usage endpoint admits roughly one read per two minutes per token (measured
    /// 2026-09-26: a 60 s poller got 429 on every other call), and the token is shared with
    /// `allowance_probe.py`, so the signed-in Claude account polls at this slower cadence.
    var claudePollInterval: TimeInterval = 120
    /// Accounts not currently in use change slowly; they are read at this cadence so the advisor
    /// still knows their headroom without spending the shared rate limit on them.
    var idlePollInterval: TimeInterval = 600
    var staggerInterval: TimeInterval = 10
    var rateLimitBackoff: TimeInterval = 300

    func pollInterval(vendor: Vendor, isActive: Bool) -> TimeInterval {
        if !isActive { return idlePollInterval }
        return vendor == .claude ? claudePollInterval : pollInterval
    }

    /// Optional mirror of `~/.chief-data/code/bin/allowance_probe.py`'s output file. Off until the probe's
    /// launchd job is retired, so two writers never race on the file.
    var allowanceStatePath: String?
    var tanksStatePath = "~/.chief-data/run/tanks-state.json"

    static let defaults = TanksConfig(
        claude: AccountConfig(primary: "konstantin@trase.ai", secondary: "admin-konstantin@trase.ai"),
        codex: AccountConfig(primary: "konstantin@trase.ai", secondary: "admin-konstantin@trase.ai"),
        cursor: AccountConfig(primary: "konstantin@trase.ai", secondary: "admin-konstantin@trase.ai")
    )

    static func load(files: TextFileAccessing = LocalTextFileAccessor()) -> TanksConfig {
        let path = ("~/.config/tanks/config.json" as NSString).expandingTildeInPath
        guard files.exists(path), let text = try? files.readText(path),
              let data = text.data(using: .utf8)
        else { return .defaults }
        do {
            return try JSONDecoder().decode(TanksConfig.self, from: data)
        } catch {
            AppLog.warn(.config, "tanks config unreadable, using defaults: \(error.localizedDescription)")
            return .defaults
        }
    }

    /// Exists while Claude account switching is off (the Enterprise plan, 2026-12-17: billing by
    /// monthly spend, no 5-hour or weekly limits). `acc` and `claude_account_switch` refuse while it
    /// is there; Tanks then offers no Claude switch, neither as a button nor as advice.
    static let claudeSwitchingDisabledPath = "~/.chief-data/run/state/acc_disabled"

    static var claudeSwitchingDisabled: Bool {
        FileManager.default.fileExists(atPath: claudeSwitchingDisabledPath.expandingTilde)
    }

    func account(_ id: TankAccountID) -> TankAccount {
        let pair: AccountConfig
        switch id.vendor {
        case .claude: pair = claude
        case .codex: pair = codex
        case .cursor: pair = cursor
        }
        return TankAccount(id: id, email: id.slot == .primary ? pair.primary : pair.secondary)
    }

    var allAccounts: [TankAccount] {
        Vendor.allCases.flatMap { vendor in
            AccountSlot.allCases.map { account(TankAccountID(vendor: vendor, slot: $0)) }
        }
    }
}

extension String {
    var expandingTilde: String { (self as NSString).expandingTildeInPath }
}
