import XCTest
@testable import ArkRemote

/// The 状态 page's text after the HIG review (app-1013 review 状态 7 / 9, 月卡-回执 1 / 5).
/// - A plan hint from the machine reads in Chinese typography: full-width comma and brackets, no space between two
///   Chinese characters, nothing cut.
/// - A receipt's time is 「12:57」 today and 「昨天 20:23」 yesterday, so the time column stays narrow.
final class StatusTextTests: XCTestCase {
    func testPlanHintPunctuation() {
        XCTAssertEqual(statusTidyHint("梦枢天罗,落渊南丘"), "梦枢天罗、落渊南丘")
        XCTAssertEqual(statusTidyHint("剿灭 本周已打满"), "剿灭本周已打满")
        XCTAssertEqual(statusTidyHint("周一、四 跑"), "周一、四跑")
        XCTAssertEqual(statusTidyHint("理智 YW-4 (固定)"), "理智 YW-4（固定）")
        XCTAssertEqual(statusTidyHint("刷 1-7"), "刷 1-7")
        XCTAssertEqual(statusTidyHint("a, b (c)"), "a, b (c)")
    }

    /// The machine's decorative emoji go from every name shown (owner decision E5); ★ and plain text stay.
    func testMachineNamesWithoutEmoji() {
        XCTAssertEqual(ewDisplayLabel("🎱基质刷取"), "基质刷取")
        XCTAssertEqual(ewDisplayLabel("⚔️协议空间"), "协议空间")
        XCTAssertEqual(ewDisplayLabel("🧺自动采集"), "自动采集")
        // HIG review 1014: the machine's half-width brackets beside the App's full-width punctuation
        XCTAssertEqual(ewDisplayLabel("执行周期(游戏时间)"), "执行周期（游戏时间）")
        XCTAssertEqual(ewDisplayLabel("刷第几个无音区 (F2列表)"), "刷第几个无音区（F2列表）")
        XCTAssertEqual(ewDisplayLabel("Level (1-5)"), "Level (1-5)")
        XCTAssertEqual(ewDisplayLabel("🟨无瑕基质"), "无瑕基质")
        XCTAssertEqual(ewDisplayLabel("🟪高纯基质"), "高纯基质")
        XCTAssertEqual(ewDisplayLabel("★6 黯色火炬"), "★6 黯色火炬")
        XCTAssertEqual(ewDisplayLabel("干员养成（作战记录、协议圆盘）"), "干员养成（作战记录、协议圆盘）")
        XCTAssertEqual(ewDisplayLabel("早班 → 晚班 · 1-7"), "早班 → 晚班 · 1-7")
        XCTAssertEqual(statusTidyHint("🎱基质刷取 · 随机模式"), "基质刷取 · 随机模式")
    }

    /// A machine master's names are shown without emoji, while the values that are sent stay as the machine has them.
    func testMasterDecodeStripsNamesNotValues() throws {
        let json = """
        {"values": {"AutoEssence/@enabled": true, "AutoEssence/Mode": "🎱x"},
         "labels": {"AutoEssence/@enabled": "🎱基质刷取"},
         "options": {"AutoEssence/Mode": [["🟨无瑕基质", "🎱x"]]}}
        """
        let m = try XCTUnwrap(EWMaster(jsonString: json))
        XCTAssertEqual(m.labels["AutoEssence/@enabled"], "基质刷取")
        XCTAssertEqual(m.options["AutoEssence/Mode"]?.first?.label, "无瑕基质")
        XCTAssertEqual(m.options["AutoEssence/Mode"]?.first?.value, "🎱x")
        XCTAssertEqual(m.values["AutoEssence/Mode"]?.key, "🎱x")
    }

    func testReceiptTimeToday() throws {
        let now = try XCTUnwrap(Calendar.current.date(from: DateComponents(year: 2026, month: 10, day: 14, hour: 9)))
        XCTAssertEqual(receiptShortAt("10-14 12:57", now: now), "12:57")
        XCTAssertEqual(receiptShortAt("10-13 20:23", now: now), "昨天 20:23")
        XCTAssertEqual(receiptShortAt("10-11 08:00", now: now), "10-11 08:00")
    }

    func testReceiptDayAcrossMonth() throws {
        let now = try XCTUnwrap(Calendar.current.date(from: DateComponents(year: 2026, month: 11, day: 1, hour: 9)))
        XCTAssertEqual(receiptDayWord("11-01", now: now), "")
        XCTAssertEqual(receiptDayWord("10-31", now: now), "昨天")
        XCTAssertNil(receiptDayWord("10-30", now: now))
    }

    /// 刷哪一类: the row shows the name alone, the products go to the menu item's subtitle (HIG review 1014, E7).
    func testProtocolTabMenuSplitsNameAndProducts() {
        let p = "ProtocolSpace/ProtocolSpaceTab"
        let full = ewYieldLabel(p, "干员养成", "OperatorProgression")
        XCTAssertEqual(full, "干员养成（作战记录、协议圆盘、折金票、协议棱柱）")
        let parts = ewMenuParts(p, full)
        XCTAssertEqual(parts?.title, "干员养成")
        XCTAssertEqual(parts?.subtitle, "作战记录、协议圆盘、折金票、协议棱柱")
        XCTAssertNil(ewMenuParts(p, "危境预演"))
        XCTAssertNil(ewMenuParts("ProtocolSpace/CrisisDrills", "第一档（某材料）"))   // other rows keep their brackets
    }

    /// A wrapped 无音区 value breaks between the two set names only (HIG review 1014).
    func testSetNamesDoNotBreakInside() {
        let v = ewUnbrokenNames("雪落无声之愿 ＋ 剪心辑梦之影")
        XCTAssertEqual(v.replacingOccurrences(of: "\u{2060}", with: ""), "雪落无声之愿 ＋ 剪心辑梦之影")
        XCTAssertEqual(v.split(separator: " ").count, 3)
        XCTAssertEqual(v.split(separator: " ").first.map(String.init), "雪\u{2060}落\u{2060}无\u{2060}声\u{2060}之\u{2060}愿")
    }

    /// 4-25: JSON null / non-finite / object values must never leak literal "null", "[object Object]", or "NaN" to UI.
    @MainActor
    func testJsonAndEWNullNeverLeakLiteralNullToUI() throws {
        XCTAssertEqual(JSONValue.null.jsString, "")
        XCTAssertEqual(JSONValue.object(["a": .int(1)]).jsString, "")
        XCTAssertEqual(JSONValue.double(.nan).jsString, "")
        XCTAssertEqual(JSONValue.double(.infinity).jsString, "")
        XCTAssertEqual(EWValue.null.key, "")
        XCTAssertEqual(EWValue.null.display, "")
        XCTAssertEqual(EWValue.boxes(["k": "v"]).key, "")
        XCTAssertEqual(EWValue.number(.nan).key, "")

        let masterJSON = """
        {"values": {"A/Null": null, "A/List": ["x", null, "y"], "A/Box": {"k1": null, "k2": "ok"}}}
        """
        let m = try XCTUnwrap(EWMaster(jsonString: masterJSON))
        XCTAssertEqual(m.values["A/Null"]?.key, "")
        XCTAssertEqual(m.values["A/List"], .list(["x", "y"]))
        XCTAssertEqual(m.values["A/Box"], .boxes(["k1": "", "k2": "ok"]))

        // StatusMapping must not show literal "null" when relay fields or receipt subfields are JSON null.
        let snap = try JSONValue.parse("""
        {
          "at": 1765240000,
          "queues": [{"名": "日常早班", "定时": true, "脚本": ["MAA"], "时刻": ["09:00"]}],
          "plan_blocks": [{"time": "09:00", "queue": "日常早班", "games": [{"name": "明日方舟", "hints": [null, "理智 1-7"]}]}],
          "relay": {
            "今天跳过": null,
            "debug_mode": null,
            "最近指令": [{"ok": true, "action": "set_master", "text": null, "at": null, "sent": null}]
          }
        }
        """)
        let relay = Relay()
        relay.snap = snap
        let pending = Pending(relay: relay)
        let data = StatusData.from(relay: relay, live: Live.shared, stamina: StaminaStore.shared,
                                   pending: pending, currentQueue: "日常早班", estopAt: 0)
        XCTAssertEqual(data.plan.first?.runsToday, true)
        XCTAssertFalse(data.plan.first?.games.first?.hints.contains("null") == true)
        XCTAssertNil(data.debugModeUntil)
        XCTAssertEqual(data.receipts.first?.text, "")
        XCTAssertEqual(data.receipts.first?.at, "")
        XCTAssertEqual(data.receipts.first?.sent, "")
        let boxEdit = PendingEdit(label: "箱", src: "master", owner: "MaaEnd", path: "P/Box",
                                  from: .null, to: .object(["k": .null]), sentAt: 0)
        XCTAssertFalse(pending.valueLabel(boxEdit, .object(["k": .null])).contains("null"))
        XCTAssertTrue(pending.valueLabel(boxEdit, .object(["k": .null])).contains("（空）"))
    }
}
