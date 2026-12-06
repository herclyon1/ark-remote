import XCTest
@testable import ArkRemote

/// The timestamp / 周本 / 信箱空窗 reads go through JSONValue.strictNumber: a null, a bool or "" is unknown, never 0
/// (Neon audit 12-05 P0-1). With `number`, `"从": null` made a blind window from 1970 that swallowed every receipt,
/// and `"at": null` showed 「56 年前更新」.
@MainActor final class StrictNumberReadsTests: XCTestCase {
    func testNullTimestampsAndWeeklyBossReadAsUnknown() {
        let saved = SharedStateGuard()
        defer { saved.restore() }
        Relay.shared.snap = .object([
            "at": .null,
            "relay": .object([
                "信箱空窗": .array([.object(["从": .null, "到": .int(1_700_000_000)]),
                                  .object(["从": .string(""), "到": .int(30)]),
                                  .object(["从": .int(10), "到": .int(20)])]),
                
            ]),
        ])
        XCTAssertNil(Relay.shared.snapAt)
        let w = Pending.shared.blindWindows
        XCTAssertEqual(w.count, 1)
        XCTAssertEqual(w.first?.from, 10)
        XCTAssertEqual(w.first?.to, 20)
    }

    func testEndfieldDungeonIgnoresBoolAndEmptyStamina() {
        // A bool / "" in the named fields is not a reading: fall back to the sanity-looking keys (it used to read true as 1).
        let g = StaminaStore.endfieldFromDungeon(.object(["curStamina": .bool(true), "maxStamina": .string(""),
                                                          "sanityNow": .int(80), "sanityMax": .int(240)]))
        XCTAssertNil(g.error)
        XCTAssertEqual(g.current, 80)
        XCTAssertEqual(g.max, 240)
    }
}
