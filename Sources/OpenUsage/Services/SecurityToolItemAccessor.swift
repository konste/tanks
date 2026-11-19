import Foundation
import Security

/// Keychain access through `/usr/bin/security`, for logins whose own tools save them that way.
///
/// Saving new data resets which apps may read an item without asking: only the app that saved it
/// keeps access. Every writer of the Claude items — the `claude` CLI on token refresh,
/// `claude_account_switch` on every switch, `allowance_probe.py` — saves through `security`, so
/// Tanks reads and saves through it too: `security` then stays on each item's access list across
/// switches and refreshes, and Tanks' own rebuilds (a new ad-hoc signature each time) never matter.
/// Regression 2026-11-13 to 11-18: the v0.8.0 merge stubbed this to `false`, so Tanks read the live
/// item in-process (prompting "Tanks wants to use…") and its token write-backs left an item only
/// Tanks could read (prompting "security wants to access…" for the switch and the probe).
struct SecurityToolItemAccessor: SecurityItemAccessing {
    var processRunner: any ProcessRunning = SystemProcessRunner()

    /// Ending `security` closes the popup it may be showing before the user can choose Always Allow,
    /// so this only guards against a hung process.
    static let popupWait: TimeInterval = 10 * 60

    /// Every keychain item Tanks touches: the Claude items above and Tanks' own Cursor Admin key,
    /// which through `security` also stops prompting after each rebuild.
    static func handles(service: String) -> Bool { true }

    func readGenericPasswordData(service: String, account: String?) -> (status: OSStatus, data: Data?) {
        let result = run(["find-generic-password"] + accountArguments(account) + ["-s", service, "-w"], service: service)
        return (result.status, result.status == errSecSuccess ? Data(result.output.utf8) : nil)
    }

    /// Reads attributes only, which never shows a popup.
    func firstGenericPasswordAccount(service: String) -> (status: OSStatus, account: String?) {
        SystemSecurityItemAccessor().firstGenericPasswordAccount(service: service)
    }

    /// `-U` updates the matching item in place, or adds it when none exists. `security` refuses to
    /// save without `-a`, so a login without an account is saved under an empty one.
    func updateGenericPasswordData(service: String, account: String?, data: Data) -> OSStatus {
        let value = String(decoding: data, as: UTF8.self)
        return run(["add-generic-password", "-U", "-a", account ?? "", "-s", service, "-w", value], service: service).status
    }

    func addGenericPasswordData(service: String, account: String?, data: Data) -> OSStatus {
        updateGenericPasswordData(service: service, account: account, data: data)
    }

    private func accountArguments(_ account: String?) -> [String] {
        account.map { ["-a", $0] } ?? []
    }

    private func run(_ arguments: [String], service: String) -> (status: OSStatus, output: String) {
        let result: ProcessResult
        do {
            result = try processRunner.run(
                executable: "/usr/bin/security",
                arguments: arguments,
                environment: [:],
                timeout: Self.popupWait
            )
        } catch {
            AppLog.error(.keychain, "security failed for '\(service)': \(error.localizedDescription)")
            return (errSecInternalComponent, "")
        }
        if result.succeeded { return (errSecSuccess, result.stdout) }
        if let status = Self.statusByExitCode[result.exitCode] { return (status, "") }
        AppLog.warn(.keychain, "security exited \(result.exitCode) for '\(service)': \(result.stderr)")
        return (errSecInternalComponent, "")
    }

    /// `security` exits with the low byte of the failing status.
    private static let statusByExitCode = Dictionary(uniqueKeysWithValues: [
        errSecItemNotFound, errSecAuthFailed, errSecUserCanceled, errSecInteractionNotAllowed,
    ].map { ($0 & 0xFF, $0) })
}
