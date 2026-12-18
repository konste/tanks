import Foundation
import XCTest
@testable import OpenUsage

/// Claude on the Enterprise plan (2026-12-17): one dollar bar against the monthly maximum, no
/// 5-hour or weekly windows, and no account switch offered.
final class ClaudeSpendTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testProbeSpendBlockBecomesTheMonthBar() {
        let tank = ClaudeTankSource.probeSpend([
            "used_usd": 893.07, "limit_usd": 1000.0,
            "period_start": "2026-12-01T00:00:00-08:00", "period_end": "2027-01-01T00:00:00-08:00",
        ])
        XCTAssertEqual(tank?.key, "month")
        XCTAssertEqual(tank?.format, .dollars)
        XCTAssertEqual(tank?.used, 893.07)
        XCTAssertEqual(tank?.limit, 1000)
        XCTAssertFalse(tank?.isPaid ?? true)
        XCTAssertEqual(tank?.periodSeconds, 31 * 86400)
    }

    /// The probe's daily rate drives the projection, so the bar crosses the maximum when the probe
    /// says it will, without waiting for Tanks' own samples.
    func testProbePaceDrivesTheProjection() {
        let start = Date(timeIntervalSince1970: 1_796_112_000)
        let tank = ClaudeTankSource.probeSpend([
            "used_usd": 279.1, "limit_usd": 5000.0, "daily_rate_usd": 366.58,
            "period_start": OpenUsageISO8601.string(from: start),
            "period_end": OpenUsageISO8601.string(from: start.addingTimeInterval(31 * 86400)),
        ])
        XCTAssertEqual(tank?.pacePerHour ?? 0, 366.58 / 24, accuracy: 0.001)
        guard let tank else { return XCTFail("no tank") }
        let now = start.addingTimeInterval(16 * 86400)
        let p = TankProjection.make(tank: tank, ring: nil, isActiveAccount: true, now: now)
        XCTAssertEqual(p.ratePerHour ?? 0, 366.58 / 24, accuracy: 0.001)
        let expected = now.addingTimeInterval((5000 - 279.1) / (366.58 / 86400))
        XCTAssertEqual(p.crossesAt?.timeIntervalSince1970 ?? 0, expected.timeIntervalSince1970, accuracy: 1)
    }

    /// Since 08:24 PST 2026-12-17 the response carries spend with no monthly limit.
    func testSpendWithoutAMaximumIsAnUncappedDollarBar() {
        let probe = ClaudeTankSource.probeSpend(["used_usd": 917.38, "limit_usd": NSNull()])
        XCTAssertEqual(probe?.used, 917.38)
        XCTAssertEqual(probe?.limit, 0)
        let direct = ClaudeTankSource.tanks(from: [
            "extra_usage": ["is_enabled": true, "monthly_limit": NSNull(), "used_credits": 91738.0],
        ], now: now)
        XCTAssertEqual(direct.map(\.key), ["month"])
        XCTAssertEqual(direct.first?.limit, 0)
    }

    func testEnterpriseResponseWithoutBarsMapsToTheSpendBar() {
        let tanks = ClaudeTankSource.tanks(from: [
            "extra_usage": ["is_enabled": true, "monthly_limit": 100000, "used_credits": 88591.0],
        ], now: now)
        XCTAssertEqual(tanks.map(\.key), ["month"])
        XCTAssertEqual(tanks.first?.used ?? 0, 885.91, accuracy: 0.001)
        XCTAssertEqual(tanks.first?.limit, 1000)
        XCTAssertNotNil(tanks.first?.resetsAt)
    }

    func testSwitchingOffNamesNoOtherAccount() {
        func acct(_ slot: AccountSlot) -> TankAccount {
            TankAccount(id: TankAccountID(vendor: .claude, slot: slot), email: "\(slot.rawValue)@example.com")
        }
        func spend(_ used: Double, crosses: Date?) -> TankProjection {
            let tank = ClaudeTankSource.spendTank(used: used, limit: 1000, start: now.addingTimeInterval(-16 * 86400),
                                                  end: now.addingTimeInterval(14 * 86400))
            return TankProjection(tank: tank, ratePerHour: 60, projectedAtReset: 2000, crossesAt: crosses, tier: .red)
        }
        let advice = Advisor.advise([
            AccountAssessment(account: acct(.secondary), isActive: true, reading: nil,
                              projections: [spend(893, crosses: now.addingTimeInterval(2 * 3600))]),
            AccountAssessment(account: acct(.primary), isActive: false, reading: nil,
                              projections: [spend(10, crosses: nil)]),
        ], noSwitch: [.claude], now: now)
        XCTAssertNil(advice.first { $0.key.hasPrefix("switch-") }, "\(advice.map(\.key))")
        XCTAssertNil(advice.first { $0.key.hasPrefix("credits:") }, "\(advice.map(\.key))")
        XCTAssertNil(advice.first { $0.key.hasPrefix("spare:") }, "\(advice.map(\.key))")
        let dry = advice.first { $0.key.hasPrefix("runs-dry:claude/secondary:month") }
        XCTAssertNotNil(dry, "\(advice.map(\.key))")
        XCTAssertFalse(dry?.text.contains("primary") ?? true, dry?.text ?? "")
        XCTAssertNil(dry?.action)
    }

    @MainActor func testCappedSpendBarDrivesTheMenuBarGlyph() {
        let tank = ClaudeTankSource.spendTank(used: 893, limit: 1000, start: nil, end: now.addingTimeInterval(86400))
        let p = TankProjection(tank: tank, ratePerHour: 60, projectedAtReset: nil, crossesAt: now.addingTimeInterval(3600), tier: .red)
        XCTAssertEqual(TankStore.binding(among: [p])?.tank.key, "month")
    }
}
