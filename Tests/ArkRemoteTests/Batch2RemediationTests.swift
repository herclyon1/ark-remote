import XCTest
@testable import ArkRemote

/// Regression tests for the 2026-12-05 Neon audit remediation (P0/P1 fixes).
@MainActor final class Batch2RemediationTests: XCTestCase {
    func testStrictNumberRejectsNullBoolAndEmptyString() {
        XCTAssertNil(JSONValue.null.strictNumber)
        XCTAssertNil(JSONValue.bool(true).strictNumber)
        XCTAssertNil(JSONValue.bool(false).strictNumber)
        XCTAssertNil(JSONValue.string("").strictNumber)
        XCTAssertNil(JSONValue.string("   ").strictNumber)
        XCTAssertNil(JSONValue.string("abc").strictNumber)
        XCTAssertEqual(JSONValue.int(42).strictNumber, 42)
        XCTAssertEqual(JSONValue.double(3.5).strictNumber, 3.5)
        XCTAssertEqual(JSONValue.string("120").strictNumber, 120)
        XCTAssertFalse(Relay.shared.adopt(.object(["at": .null])))
    }

    func testStatusTimeHHMMRejectsNegatives() {
        XCTAssertNil(statusTimeHHMM("-5:00"))
        XCTAssertNil(statusTimeHHMM("08:-1"))
        XCTAssertNil(statusTimeHHMM("24:00"))
        XCTAssertNil(statusTimeHHMM("12:60"))
        XCTAssertEqual(statusTimeHHMM("8:05"), "08:05")
        XCTAssertEqual(statusTimeHHMM("00:00"), "00:00")
        XCTAssertEqual(statusTimeHHMM("23:59"), "23:59")
    }

    func testSetupTakeLinkReturnsFalseOnCorruptLinkEvenWhenAlreadyConfigured() {
        let saved = SharedStateGuard()
        defer { saved.restore() }
        Relay.shared.config = RelayConfig(topic: "ark-existing", pin: "1234")
        PhoneLink.readClipboard = { "arkremote://link#k=not_valid_base64!!!" }
        XCTAssertFalse(SetupScreen.takeLink())
        XCTAssertEqual(Relay.shared.config, RelayConfig(topic: "ark-existing", pin: "1234"))
    }

    func testPhoneLinkDoesNotMatchSuffixParamsLikeTok() throws {
        let saved = SharedStateGuard()
        defer { saved.restore() }
        Relay.shared.config = nil
        let payload = PhoneLink.enc(#"{"t":"ark-fake","p":"9999"}"#)
        let url = try XCTUnwrap(URL(string: "arkremote://link#tok=\(payload)"))
        XCTAssertFalse(PhoneLink.open(url))
        XCTAssertNil(Relay.shared.config)
    }

    func testStaminaFromLinkMergesInsteadOfWipingOtherGame() throws {
        let saved = SharedStateGuard()
        defer { saved.restore() }
        _ = SharedStateGuard.stubStaminaOffline()
        StaminaStore.shared.saveTokens(.object([
            "sk": .object(["cred": .string("KEEP-SK"), "dId": .string("d1")]),
            "kuro": .object(["token": .string("OLD-KURO"), "did": .string("k1")]),
        ]))
        let kuroOnly = PhoneLink.enc(#"{"kuro":{"token":"NEW-KURO","did":"k2"}}"#)
        let url = try XCTUnwrap(URL(string: "arkremote://link#t=\(kuroOnly)"))
        XCTAssertTrue(StaminaStore.shared.fromLink(url))
        XCTAssertEqual(StaminaStore.shared.tokens?["sk"]?["cred"]?.string, "KEEP-SK")
        XCTAssertEqual(StaminaStore.shared.tokens?["kuro"]?["token"]?.string, "NEW-KURO")
    }

    func testJoinChunksRejectsOutOfBoundsIndex() throws {
        var box: [String: [Int: String]] = [:]
        let badNeg: JSONValue = .object(["sid": .string("s1"), "i": .int(-1), "n": .int(2), "gzp": .string("aa")])
        let badHi: JSONValue = .object(["sid": .string("s1"), "i": .int(2), "n": .int(2), "gzp": .string("bb")])
        XCTAssertNil(try Relay.joinChunks(badNeg, box: &box))
        XCTAssertNil(try Relay.joinChunks(badHi, box: &box))
        XCTAssertTrue(box.isEmpty)
    }

    func testNormalizeNumberInputConvertsFullWidthDigits() {
        XCTAssertEqual(normalizeNumberInput("１２３．５"), "123.5")
        XCTAssertEqual(normalizeNumberInput("０9"), "09")
    }

    func testMailboxChangedClearsLastGoodCaches() {
        let saved = SharedStateGuard()
        defer { saved.restore() }
        let snap: JSONValue = .object([
            "at": .int(nowSec()),
            "config": .object(["MAA": .object(["关卡": .string("1-7")])]),
            "master": .object(["MaaEnd": .object(["values": .object(["AutoEssence/@enabled": .bool(true)])])]),
        ])
        ArknightsBridge.saveConfig(snap: snap)
        EWLastGood.save(snap: snap, game: "MaaEnd")
        XCTAssertNotNil(ArknightsBridge.lastGoodConfig())
        XCTAssertNotNil(EWLastGood.load("MaaEnd"))

        Live.shared.mailboxChanged()
        XCTAssertNil(ArknightsBridge.lastGoodConfig())
        XCTAssertNil(EWLastGood.load("MaaEnd"))
    }
}
