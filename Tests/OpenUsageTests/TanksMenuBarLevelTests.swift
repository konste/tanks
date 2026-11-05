import AppKit
import XCTest
@testable import OpenUsage

/// His ask 2026-11-05: the menu-bar icon turns yellow from 80% and red from 95%, judged on the
/// rounded percentage the label shows.
@MainActor
final class TanksMenuBarLevelTests: XCTestCase {
    func testLevelsFollowTheShownPercentage() {
        XCTAssertEqual(TanksMenuBarRenderer.level(for: nil), .normal)
        XCTAssertEqual(TanksMenuBarRenderer.level(for: 0.75), .normal)
        XCTAssertEqual(TanksMenuBarRenderer.level(for: 0.794), .normal)
        XCTAssertEqual(TanksMenuBarRenderer.level(for: 0.796), .high, "shows 80%")
        XCTAssertEqual(TanksMenuBarRenderer.level(for: 0.80), .high)
        XCTAssertEqual(TanksMenuBarRenderer.level(for: 0.944), .high)
        XCTAssertEqual(TanksMenuBarRenderer.level(for: 0.95), .critical)
        XCTAssertEqual(TanksMenuBarRenderer.level(for: 1.0), .critical)
    }

    func testTintIsYellowThenRed() {
        XCTAssertNil(TanksMenuBarRenderer.tint(for: 0.5))
        XCTAssertEqual(TanksMenuBarRenderer.tint(for: 0.85), .systemYellow)
        XCTAssertEqual(TanksMenuBarRenderer.tint(for: 0.97), .systemRed)
    }
}
