import Foundation
import XCTest
@testable import OpenUsage

/// The "resets in the pocket" line: which Codex reset credits count, and which expiry is nearest.
final class TankResetCreditsTests: XCTestCase {
    private let now = OpenUsageISO8601.date(from: "2026-12-03T21:00:00Z")!

    private func credit(_ status: String, _ expires: String?) -> [String: Any] {
        var c: [String: Any] = ["status": status, "reset_type": "codex_rate_limits"]
        if let expires { c["expires_at"] = expires }
        return c
    }

    func testCountsAvailableUnexpiredAndPicksNearestExpiry() {
        let body: [String: Any] = ["credits": [
            credit("available", "2026-12-26T06:08:03.988188Z"),
            credit("available", "2026-12-12T22:25:48.751198Z"),
            credit("redeemed", "2026-12-05T00:00:00Z"),
            credit("available", "2026-12-01T00:00:00Z"),
        ]]
        let parsed = ResetCredits.parse(body, now: now)
        XCTAssertEqual(parsed?.count, 2)
        XCTAssertEqual(parsed?.nearestExpiry, OpenUsageISO8601.date(from: "2026-12-12T22:25:48.751198Z"))
    }

    func testEmptyListIsZeroWithNoExpiry() {
        let parsed = ResetCredits.parse(["credits": [[String: Any]]()], now: now)
        XCTAssertEqual(parsed, ResetCredits(count: 0, nearestExpiry: nil))
    }

    func testMissingCreditsKeyIsNil() {
        XCTAssertNil(ResetCredits.parse(["available_count": 2], now: now))
    }
}
