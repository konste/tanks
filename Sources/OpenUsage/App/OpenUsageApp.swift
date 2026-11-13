import AppKit

@MainActor
public final class AppDelegate: NSObject, NSApplicationDelegate {
    private var container: TanksContainer?
    private var statusItemController: TanksStatusItemController?
    private var singleInstanceLock: SingleInstanceLock.Token?

    public func applicationDidFinishLaunching(_ notification: Notification) {
        AppLog.bootstrap()
        URLCache.shared = URLCache(memoryCapacity: 0, diskCapacity: 0)
        if let bundleID = Bundle.main.bundleIdentifier {
            switch SingleInstanceLock.acquire(bundleIdentifier: bundleID) {
            case .acquired(let token):
                singleInstanceLock = token
            case .alreadyRunning:
                // Hand focus to the copy that owns the lock. Best-effort: LaunchServices can briefly keep
                // a just-terminated copy in its snapshot, so skip corpses, and the peer may not be
                // visible yet — the lock, not this handoff, decides who survives.
                let myPID = NSRunningApplication.current.processIdentifier
                NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
                    .first { $0.processIdentifier != myPID && !$0.isTerminated && kill($0.processIdentifier, 0) == 0 }?
                    .activate()
                NSApp.terminate(nil)
                return
            case .failed(let message):
                AppLog.error(.lifecycle, "single-instance lock unavailable: \(message)")
            }
        }
        // Let only the `SMAppService` login item drive startup: opt out of AppKit's reopen-on-login
        // so a reboot doesn't also restore us and race the login item in the first place. The lock
        // above resolves same-bundle startup races even if both launch triggers fire; this just avoids
        // the wasted second launch.
        NSApp.disableRelaunchOnLogin()
        AppearanceSetting.applyCurrent()

        Task { [weak self] in
            await self?.finishLaunching()
        }
    }

    private func finishLaunching() async {
        // Tanks: the OpenUsage provider container is replaced by the six-account tank poller.
        let container = TanksContainer()
        self.container = container
        if TanksSnapshot.isRequested {
            TanksSnapshot.armIfRequested(container: container)
        } else {
            statusItemController = TanksStatusItemController(container: container)
        }
    }

    /// Flush queued telemetry on quit. The SDK's lifecycle autocapture is off (we emit our own daily
    /// rollups), so it won't auto-flush on termination — this explicit flush keeps low-frequency events
    /// from being stranded across a clean quit.
    public func applicationWillTerminate(_ notification: Notification) {
        container?.store.stop()
    }
}
