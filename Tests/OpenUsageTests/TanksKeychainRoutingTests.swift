import XCTest
@testable import OpenUsage

/// Guards the 2026-11-18 regression: an upstream merge routed these items in-process, and every
/// account switch and token refresh then raised login-keychain password prompts.
final class TanksKeychainRoutingTests: XCTestCase {
    func testEveryKeychainItemTanksTouchesGoesThroughSecurity() {
        let config = TanksConfig.load()
        let services = [config.claudeLiveKeychainService, config.cursorAdminKeyKeychainService]
            + Array(config.claudeParkedKeychainServices.values)
        for service in services {
            XCTAssertTrue(SecurityToolItemAccessor.handles(service: service), service)
        }
    }
}
