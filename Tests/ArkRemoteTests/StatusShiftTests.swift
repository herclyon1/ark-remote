import SwiftUI
import XCTest
@testable import ArkRemote

/// The 班次 list on 状态, built by StatusData.from. Defects guarded:
/// - a shift row whose time already came today keeps a working switch, although the switch sends skip_today, which the
///   relay takes for today only; flipping it then changes nothing while the row names a time that is still to come;
/// - the tile's next run, or a row's next run, is given without its day (「10:00」 read at 12:57 looks past);
/// - the rows come in the plan's order instead of by time, as one list (Clock's alarms);
/// - a shift skipped today loses its time (the plan leaves it out) although the snapshot gives the shift's 时刻;
/// - a maintenance line sits in the footer instead of under the game it is about;
/// - the skip words differ between the row, the 今天实际 line and the pending / review lines.
/// And the echo-farm time: picked on the phone's clock, sent on the machine's (one clock on the page).
@MainActor final class StatusShiftTests: XCTestCase {
    /// The plan of the real machine on 10-14 (plan.py next_plan): 早班 09:00 / 晚班 21:30 on the machine's clock, the
    /// 终末地 maintenance line before the first time, 晚班 listed first here to check the ordering.
    static func snap(skipped: [String] = [], times: Bool = true) throws -> JSONValue {
        let t1 = times ? #", "时刻": ["09:00"]"# : "", t2 = times ? #", "时刻": ["21:30"]"# : ""
        // a skip turns the shift's timer off, so the plan has no row for it (plan.py lists timed shifts only)
        let evening = skipped.contains("晚班") ? "" : "🕘 21:30　东京 22:30\\n▸ 明日方舟\\n　理智 YW-4（固定）\\n\\n"
        let skip = skipped.map { "\"\($0)\"" }.joined(separator: ", ")
        return try JSONValue.parse("""
            {"at": \(Int(nowMs() / 1000) - 60), "config": {"MAA": {"关卡": "1-7"}},
             "queues": [{"名": "早班", "定时": true, "脚本": ["MAA", "OK-WW", "MaaEnd"]\(t1)},
                        {"名": "晚班", "定时": true, "脚本": ["MAA"]\(t2)}],
             "plan": "📅 明日安排\\n⚠️ 终末地 明天 07:00–13:00 停服维护：这一班先跳过它，13:00 开服后单独补跑\\n\(evening)🕘 09:00　东京 10:00\\n▸ 明日方舟\\n▸ 鸣潮\\n　体力刷 无音区\\n▸ 终末地\\n　理智用于 钱币收集\\n⏻ 跑完自动关机",
             "relay": {"今天跳过队列": [\(skip)], "最近指令": []}}
            """)
    }

    /// A moment on the machine's clock today ("HH:mm", Beijing).
    static func machineAt(_ hhmm: String) -> Date {
        let day = { () -> String in
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.timeZone = machineZone
            f.dateFormat = "yyyy-MM-dd"
            return f.string(from: Date())
        }()
        return machineDate(full: "\(day) \(hhmm)")!
    }

    func data(_ snap: JSONValue, at now: Date, queue: String = "早班") -> StatusData {
        Relay.shared.snap = snap
        return StatusData.from(relay: Relay.shared, live: Live.shared, stamina: StaminaStore.shared, pending: Pending.shared,
                               currentQueue: queue, estopAt: 0, now: now)
    }

    /// The day words assume the phone's day turns within a few hours of the machine's (Tokyo is one hour ahead).
    func requireNearBeijing() throws {
        let diff = abs(TimeZone.current.secondsFromGMT() - machineZone.secondsFromGMT())
        if diff > 3 * 3600 { throw XCTSkip("phone zone too far from the machine's for the day words") }
    }

    func testRowsByTimeWithDayAndSwitchState() throws {
        try requireNearBeijing()
        let guardState = SharedStateGuard()
        defer { guardState.restore() }
        // 11:57 on the machine (12:57 Tokyo): 早班 09:00 is over today, 晚班 21:30 is still to come
        let d = data(try Self.snap(), at: Self.machineAt("11:57"))
        XCTAssertEqual(d.plan.map(\.queueName), ["早班", "晚班"], "one list ordered by time")
        let morning = try XCTUnwrap(d.plan.first), evening = try XCTUnwrap(d.plan.last)
        XCTAssertTrue(morning.passedToday, "早班's 09:00 is over: its switch can change nothing")
        XCTAssertFalse(evening.passedToday)
        let m = phoneHHMM(fromMachine: "09:00"), e = phoneHHMM(fromMachine: "21:30")
        XCTAssertEqual(morning.nextRun, "明天 \(m)")
        XCTAssertEqual(evening.nextRun, "今天 \(e)")
        XCTAssertEqual(morning.switchLine, "今天这班已过 · 明天 \(m) 照常")
        XCTAssertEqual(evening.switchLine, "今天跑")
        XCTAssertEqual(d.nextAt, "明天 \(m)", "the tile says the day of 早班's next run")
        XCTAssertEqual(data(try Self.snap(), at: Self.machineAt("11:57"), queue: "晚班").nextAt, "今天 \(e)")
        XCTAssertEqual(morning.machineNote, m == "09:00" ? "" : "游戏机上是 09:00")
        // before 09:00 both are still to come
        let early = data(try Self.snap(), at: Self.machineAt("08:10"))
        XCTAssertEqual(early.plan.map(\.passedToday), [false, false])
        XCTAssertEqual(early.nextAt, "今天 \(m)")
    }

    func testSkippedShiftKeepsItsTimeAndSaysNotToday() throws {
        try requireNearBeijing()
        let guardState = SharedStateGuard()
        defer { guardState.restore() }
        // the plan has no 晚班 row; the queue's 时刻 gives its time back
        let s = try Self.snap(skipped: ["晚班"])
        let d = data(s, at: Self.machineAt("11:57"))
        let evening = try XCTUnwrap(d.plan.first { $0.queueName == "晚班" })
        XCTAssertEqual(evening.time, "21:30")
        XCTAssertEqual(evening.shownTime, phoneHHMM(fromMachine: "21:30"))
        XCTAssertFalse(evening.runsToday)
        XCTAssertEqual(evening.switchLine, "今天不跑，明天照常")
        XCTAssertEqual(d.todayActual, "早班 跑 · 晚班 不跑")
        // an older relay without 时刻: the row has the shift's name alone
        let old = data(try Self.snap(skipped: ["晚班"], times: false), at: Self.machineAt("11:57"))
        XCTAssertNotNil(old.plan.first { $0.queueName == "晚班" })
    }

    func testMaintenanceLineGoesUnderItsGame() throws {
        let guardState = SharedStateGuard()
        defer { guardState.restore() }
        let d = data(try Self.snap(), at: Self.machineAt("11:57"))
        let ef = try XCTUnwrap(d.plan.first { $0.queueName == "早班" }?.games.first { $0.name == "终末地" })
        XCTAssertEqual(ef.warning, "明天 07:00–13:00 停服维护：这一班先跳过它，13:00 开服后单独补跑")
        XCTAssertFalse(d.planFoot.contains { $0.contains("停服维护") }, "said once, under the game")
        XCTAssertEqual(d.plan.first { $0.queueName == "晚班" }?.games.first?.warning, "", "晚班 does not run 终末地")
    }

    func testSkipWordsAreTheRowsWords() {
        let skip = EWEdit(label: "早班 · 10:00", src: "relay", from: .bool(true), to: .bool(false),
                          body: .object(["action": .string("skip_today"), "queue": .string("早班")]))
        let unskip = EWEdit(label: "晚班 · 22:30", src: "relay", from: .bool(false), to: .bool(true),
                            body: .object(["action": .string("unskip_today"), "queue": .string("晚班")]))
        XCTAssertEqual(EWSave.review(["a": skip, "b": unskip]).map(\.title), ["今天不跑：早班（10:00）", "今天跑：晚班（22:30）"])
        let p = PendingEdit(label: "早班", src: "relay", from: .bool(true), to: .bool(false), sentAt: 0, body: skip.body)
        XCTAssertEqual(Pending.shared.valueLabel(p, .bool(false)), "今天不跑")
        XCTAssertEqual(Pending.shared.valueLabel(p, .bool(true)), "今天跑")
    }

    /// The farm end is picked on the phone's clock and sent on the machine's; the relay (echofarm.py resolve_until) reads a
    /// machine time not after its clock now as tomorrow's, so the converted time must name the same moment there.
    func testEchoFarmTimeIsSentOnTheMachinesClock() throws {
        let tokyo = try XCTUnwrap(TimeZone(identifier: "Asia/Tokyo"))
        guard TimeZone.current == tokyo || TimeZone.current.secondsFromGMT() == tokyo.secondsFromGMT() else {
            throw XCTSkip("the hour difference below is Tokyo's")
        }
        let at1900 = Self.machineAt("18:00")   // 19:00 Tokyo
        XCTAssertEqual(machineHHMM(fromPhone: "09:30", now: at1900), "08:30", "tomorrow morning")
        XCTAssertEqual(machineHHMM(fromPhone: "00:05", now: at1900), "23:05", "after the phone's midnight, before the machine's")
        XCTAssertEqual(machineHHMM(fromPhone: "23:30", now: at1900), "22:30")
        XCTAssertNil(machineHHMM(fromPhone: "25:00", now: at1900))
        XCTAssertEqual(phoneHHMM(fromMachine: "08:30"), "09:30", "the start default is the moment of the old 08:30")
    }

    func testEchoFarmCommandSendsMachineTime() throws {
        let tokyo = try XCTUnwrap(TimeZone(identifier: "Asia/Tokyo"))
        guard TimeZone.current.secondsFromGMT() == tokyo.secondsFromGMT() else { throw XCTSkip("Tokyo only") }
        var ask: StatusAsk? = nil
        var queue = "早班"
        var edits: [String: EWEdit] = [:]
        var d = StatusData()
        d.machineOff = false
        let a = StatusCommands.actions(d, ask: Binding(get: { ask }, set: { ask = $0 }),
                                       storedQueue: Binding(get: { queue }, set: { queue = $0 }),
                                       edits: Binding(get: { edits }, set: { edits = $0 }))
        let q = try XCTUnwrap(a.startEchoFarm(1, "09:30", nil))
        XCTAssertEqual(q.body["until"]?.string, "08:30", "the machine's clock")
        XCTAssertTrue(q.message.contains("到 09:30"), "the phone's clock in the question: \(q.message)")
        XCTAssertFalse(q.message.contains("机器时间"))
        let c = try XCTUnwrap(a.changeEchoFarmUntil("09:30"))
        XCTAssertEqual(c.body["until"]?.string, "08:30")
    }

    /// 2026-10-22: 打哪个 listed only 讨伐强敌, so a weekly-boss farm had to be set up by hand (「做了半截导致我现在还得手动找你」).
    /// The menu now lists the weekly bosses after them; picking one sends its 战歌重奏 position with weekly: true
    /// (echofarm.py start, weekly=), and 讨伐强敌's 1 stays a separate choice without it.
    func testEchoFarmWeeklyBossIsSentAsWeekly() throws {
        var ask: StatusAsk? = nil
        var queue = "早班"
        var edits: [String: EWEdit] = [:]
        var d = StatusData()
        d.machineOff = false
        d.bosses = statusBosses + [StatusBoss(index: 1, name: "周本第 1 个 · 天演溯心", weekly: true),
                                   StatusBoss(index: 2, name: "周本第 2 个", weekly: true)]
        let a = StatusCommands.actions(d, ask: Binding(get: { ask }, set: { ask = $0 }),
                                       storedQueue: Binding(get: { queue }, set: { queue = $0 }),
                                       edits: Binding(get: { edits }, set: { edits = $0 }))
        XCTAssertEqual(Set(d.bosses.map(\.id)).count, d.bosses.count, "every menu choice has its own tag")
        let w = try XCTUnwrap(a.startEchoFarm(StatusBoss.weeklyBase + 1, "09:30", nil))
        XCTAssertEqual(w.body["boss"]?.number, 1, "the 战歌重奏 position, not the menu tag")
        XCTAssertEqual(w.body["weekly"]?.bool, true)
        XCTAssertEqual(w.body["name"]?.string, "周本第 1 个 · 天演溯心")
        XCTAssertTrue(w.message.contains("周本第 1 个"), w.message)
        let o = try XCTUnwrap(a.startEchoFarm(1, "09:30", nil))
        XCTAssertEqual(o.body["boss"]?.number, 1)
        XCTAssertNil(o.body["weekly"], "an overworld boss goes out as before")
        XCTAssertEqual(o.body["name"]?.string, "天傀劫煞")
    }

    /// 2026-11-20 (relay echofarm.py target_*): 按主词条收工 sends the stat, the set ('' = any) and the count, and the question
    /// says the count ends it and the time is only the latest stop. Defects guarded: a target that never reaches the
    /// relay (it would farm by time and say 「到点了」), and a question that reads as 「刷到 HH:MM」.
    func testEchoFarmByStatSendsTheTarget() throws {
        var ask: StatusAsk? = nil
        var queue = "早班"
        var edits: [String: EWEdit] = [:]
        var d = StatusData()
        d.machineOff = false
        d.bosses = statusBosses + [StatusBoss(index: 2, name: "周本第 2 个 · 千傀重楼", weekly: true)]
        let a = StatusCommands.actions(d, ask: Binding(get: { ask }, set: { ask = $0 }),
                                       storedQueue: Binding(get: { queue }, set: { queue = $0 }),
                                       edits: Binding(get: { edits }, set: { edits = $0 }))
        let s = try XCTUnwrap(a.startEchoFarm(StatusBoss.weeklyBase + 2, "09:15",
                                              StatusEchoTarget(stat: "治疗效果加成", set: "茜染怀想之花", count: 30)))
        XCTAssertEqual(s.body["target_stat"]?.string, "治疗效果加成")
        XCTAssertEqual(s.body["target_set"]?.string, "茜染怀想之花")
        XCTAssertEqual(s.body["target_count"]?.number, 30)
        XCTAssertEqual(s.body["weekly"]?.bool, true)
        XCTAssertTrue(s.message.contains("捡满 30 个「茜染怀想之花·治疗效果加成」才停"), s.message)
        XCTAssertTrue(s.message.contains("最晚也在 09:15 停"), s.message)
        let any = try XCTUnwrap(a.startEchoFarm(1, "09:15", StatusEchoTarget(stat: "生命", set: "", count: 5)))
        XCTAssertEqual(any.body["target_set"]?.string, "", "any set goes out as ''")
        XCTAssertTrue(any.message.contains("捡满 5 个「生命」"), any.message)
        let byTime = try XCTUnwrap(a.startEchoFarm(1, "09:15", nil))
        XCTAssertNil(byTime.body["target_count"], "a farm by time sends no target")
        XCTAssertTrue(byTime.message.contains("到 09:15"), byTime.message)
        // a target the relay would refuse is not sent, and the reason is the one under the section
        for bad in [StatusEchoTarget(stat: "治疗效果加成", set: "", count: 0), StatusEchoTarget(stat: "治疗效果加成", set: "", count: -1),
                    StatusEchoTarget(stat: "治疗效果加成", set: "", count: 501), StatusEchoTarget(stat: "", set: "", count: 30),
                    StatusEchoTarget(stat: "治疗", set: "", count: 30), StatusEchoTarget(stat: "生命", set: "茜染", count: 30)] {
            XCTAssertNil(a.startEchoFarm(1, "09:15", bad), "\(bad) sent")
            XCTAssertNotNil(StatusCommands.echoFarmProblem(boss: 1, until: "09:15", target: bad), "\(bad) has no reason")
        }
        XCTAssertNil(StatusCommands.echoFarmProblem(boss: 1, until: "09:15",
                                                   target: StatusEchoTarget(stat: "生命", set: "", count: 500)))
        XCTAssertEqual(Set(statusEchoStats).count, 6)
        XCTAssertEqual(Set(statusEchoSets), Set(WuwaSchema.setIcons.keys), "the sets the relay reads are the app's set icons")
    }

    /// The relay's 刷声骸 of a farm by main stat reaches the page: the target, the counts and the estimate; a farm by
    /// time has none of them. Defect guarded: 已出 / 目标数 not read, so the page shows only a time left.
    func testEchoFarmByStatIsRead() throws {
        let guardState = SharedStateGuard()
        defer { guardState.restore() }
        func snap(_ farm: String) throws -> JSONValue {
            try JSONValue.parse("""
                {"at": \(Int(nowMs() / 1000) - 60), "config": {"MAA": {"关卡": "1-7"}}, "queues": [],
                 "relay": {"今天跳过队列": [], "最近指令": [], "刷声骸": \(farm)}}
                """)
        }
        let byStat = data(try snap(#"{"名字": "千傀重楼", "到": "2026-11-20 08:15", "从": "2026-11-20 03:30", "目标词条": "治疗效果加成", "目标套装": "茜染怀想之花", "目标数": 30, "已出": 4, "总捡": 61, "未读出": 2, "参考剩余分钟": 412}"#),
                          at: Self.machineAt("05:00"))
        let ef = try XCTUnwrap(byStat.echoFarm)
        XCTAssertTrue(ef.byStat)
        XCTAssertEqual([ef.targetStat, ef.targetSet, ef.targetName], ["治疗效果加成", "茜染怀想之花", "茜染怀想之花·治疗效果加成"])
        XCTAssertEqual([ef.targetCount, ef.got, ef.picked, ef.unread], [30, 4, 61, 2])
        XCTAssertEqual(ef.etaMinutes, 412)
        let noEta = data(try snap(#"{"名字": "千傀重楼", "到": "2026-11-20 08:15", "从": "2026-11-20 03:30", "目标词条": "生命", "目标套装": "", "目标数": 3, "已出": 0, "总捡": 0, "未读出": 0, "参考剩余分钟": null}"#),
                         at: Self.machineAt("05:00"))
        XCTAssertNil(noEta.echoFarm?.etaMinutes, "null before the first pickup")
        let byTime = data(try snap(#"{"名字": "千傀重楼", "到": "2026-11-20 08:15", "从": "2026-11-20 03:30"}"#),
                          at: Self.machineAt("05:00"))
        XCTAssertEqual(byTime.echoFarm?.byStat, false)
        // only real numbers count, through safeInt; no stat means it is shown as a farm by time; counts never negative
        for (farm, why) in [(#""目标词条": "生命", "目标数": true"#, "a bool is not a count"),
                            (#""目标词条": "生命", "目标数": "30""#, "a string is not a count"),
                            (#""目标词条": "生命", "目标数": 1e300"#, "out of Int's range (edge audit 18)"),
                            (#""目标数": 30"#, "no target stat"),
                            (#""目标词条": "", "目标数": 30"#, "an empty target stat")] {
            let d = data(try snap(#"{"名字": "千傀重楼", "到": "2026-11-20 08:15", "从": "2026-11-20 03:30", "# + farm + "}"),
                         at: Self.machineAt("05:00"))
            XCTAssertEqual(d.echoFarm?.byStat, false, why)
        }
        let odd = data(try snap(#"{"名字": "千傀重楼", "到": "2026-11-20 08:15", "从": "2026-11-20 03:30", "目标词条": "生命", "目标数": 3, "已出": -2, "总捡": false, "未读出": "4", "参考剩余分钟": -5}"#),
                       at: Self.machineAt("05:00"))
        let o = try XCTUnwrap(odd.echoFarm)
        XCTAssertEqual([o.got, o.picked, o.unread], [0, 0, 0], "negative and non-numbers read as 0")
        XCTAssertNil(o.etaMinutes, "a negative estimate is none")
        let empty = data(try snap(#"{"名字": "千傀重楼", "到": "2026-11-20 08:15", "从": "2026-11-20 03:30", "目标词条": "生命", "目标数": 3, "参考剩余分钟": ""}"#),
                         at: Self.machineAt("05:00"))
        XCTAssertNil(empty.echoFarm?.etaMinutes, "an empty string is not 0 minutes")
    }

    /// 要几个 is a number pad field: iOS gives it no return key, so the page needs the Done bar (as the 终末地 and 月卡
    /// pages with number fields); and with 按主词条收工 the time pickers say 最晚 to VoiceOver too, as their rows do.
    /// Both iOS (.layoutPriority(1)) and Android (.layoutImplementationVersion(0) with a non-expanding title) must
    /// protect the two-line title from being squeezed by the field without a hard-coded width.
    func testEchoCountFieldCanBePutAwayAndPickersSayLatest() throws {
        let lines = try RepoFiles.lines("Sources/ArkRemote/Pages/Status/StatusPage.swift")
        let code = lines.joined(separator: "\n")
        XCTAssertTrue(code.contains("field.keyboardType(.numberPad)") && code.contains(".keyboardDone()"),
                      "a number pad field without the Done bar")
        XCTAssertTrue(code.contains(#"DatePicker(echoByStat ? "最晚刷到几点" : "刷到几点""#), "the start picker's label")
        XCTAssertTrue(code.contains(#"DatePicker(ef.byStat ? "改成最晚刷到几点" : "改成刷到几点""#), "the retime picker's label")
        let fieldBody = try XCTUnwrap(RepoFiles.body(after: "@ViewBuilder private var echoCountField: some View", in: lines))
            .map(RepoFiles.code).joined(separator: "\n")
        XCTAssertFalse(fieldBody.contains(".frame("), "echoCountField must not use a fixed or redundant maxWidth frame")
        let sectionBody = try XCTUnwrap(RepoFiles.body(after: "if echoByStat {", in: lines))
            .map(RepoFiles.code).joined(separator: "\n")
        XCTAssertTrue(sectionBody.contains(".layoutPriority(1)"), "iOS 要几个 row title must keep layoutPriority(1)")
        XCTAssertTrue(sectionBody.contains(".layoutImplementationVersion(0)"),
                      "Android 要几个 row must use layoutImplementationVersion(0) Compose Row so title is not split 50/50")
        XCTAssertFalse(sectionBody.contains(#"rowTitle("要几个""#),
                       "要几个 row title must not use maxWidth .infinity rowTitle beside an expanding TextField")
    }

    /// Retired iPhone-only and archived template features must not creep back into Sources/.
    func testRetiredFeaturesAbsentFromSources() {
        for rel in [
            "Sources/ArkRemote/ViewModel.swift",
            "Sources/ArkRemote/Logic/Medication.swift",
            "Sources/ArkRemote/Pages/Phone/MedicationRows.swift",
            "Sources/ArkRemote/Pages/Phone/BossPiP.swift",
            "Sources/ArkRemote/Pages/Endfield/EndfieldSample.swift",
            "Sources/ArkRemote/Pages/Wuwa/WuwaSample.swift",
        ] {
            XCTAssertFalse(FileManager.default.fileExists(atPath: RepoFiles.url(rel).path), "\(rel) should stay out of production Sources/")
        }
    }

    /// The words under a farm by main stat: the estimate is said to be one and never says 完成; the unread are said not
    /// to count; a target already met says it is about to stop.
    func testEchoFarmCountNote() {
        XCTAssertEqual(statusMinutesText(0), "不到 1 分钟")
        XCTAssertEqual(statusMinutesText(45), "45 分钟")
        XCTAssertEqual(statusMinutesText(120), "2 小时")
        XCTAssertEqual(statusMinutesText(125), "2 小时 5 分")
        var ef = StatusEchoFarm(name: "千傀重楼", from: "03:30", until: "08:15")
        ef.targetStat = "治疗效果加成"; ef.targetCount = 30; ef.got = 4; ef.picked = 61; ef.unread = 2; ef.etaMinutes = 412
        let n = statusEchoCountNote(ef)
        XCTAssertTrue(n.contains("这一趟捡到 61 个"), n)
        XCTAssertTrue(n.contains("2 个没读出（不算数）"), n)
        XCTAssertTrue(n.contains("参考") && n.contains("6 小时 52 分") && n.contains("捡满才停"), n)
        XCTAssertFalse(n.contains("完成"), n)
        ef.etaMinutes = nil; ef.picked = 0; ef.unread = 0; ef.got = 0
        XCTAssertEqual(statusEchoCountNote(ef), "还没捡到声骸，估不出要多久，捡满才停")
        ef.picked = 61
        let noEta = statusEchoCountNote(ef)
        XCTAssertTrue(noEta.contains("这一趟捡到 61 个") && noEta.contains("暂时估不出要多久"), noEta)
        XCTAssertFalse(noEta.contains("还没捡到"), "61 picked up is not 「还没捡到」: \(noEta)")
        ef.got = 30
        XCTAssertTrue(statusEchoCountNote(ef).contains("几分钟内收工"), statusEchoCountNote(ef))
        // a space between words and a number only
        XCTAssertEqual(statusSpan("还剩", 0), "还剩不到 1 分钟")
        XCTAssertEqual(statusSpan("还剩", 45), "还剩 45 分钟")
        XCTAssertEqual(statusSpan("大约还要", 125), "大约还要 2 小时 5 分")
        // 要几个: ASCII or full-width digits, 1...500
        XCTAssertEqual(statusEchoCount("30"), 30)
        XCTAssertEqual(statusEchoCount(" ３０ "), 30)
        XCTAssertEqual(statusEchoCount("500"), 500)
        for bad in ["", "0", "501", "-3", "²", "3.5", "三十", "1000"] {
            XCTAssertNil(statusEchoCount(bad), "「\(bad)」 read as a count")
        }
    }

    /// The 早班 / 晚班 control has no title, and since the 班次 list shows every shift nothing on 状态 changes when it is
    /// flipped. Defect guarded: the control without a line saying what it picks (the game tabs' shift and the shift
    /// 现在跑一趟 runs), so a first-time reader cannot tell what it does.
    func testShiftPickerSaysWhatItPicks() throws {
        let lines = try RepoFiles.lines("Sources/ArkRemote/Pages/Status/StatusPage.swift")
        let section = try XCTUnwrap(RepoFiles.body(after: "listSection(\"status-shift\"", in: lines), "the shift control's section")
        let text = section.joined(separator: "\n")
        XCTAssertTrue(text.contains(".pickerStyle(.segmented)"), "the section holds the 早班 / 晚班 control")
        guard let foot = text.range(of: "footer:") else { return XCTFail("the control's section has no footer") }
        let after = String(text[foot.upperBound...])
        XCTAssertTrue(after.contains("现在跑一趟") && after.contains("安排"),
                      "the footer says the game tabs' schedule and 现在跑一趟 follow the choice")
    }

    /// 4-20 & 4-18: while offline, ALL queued mailbox commands newer than snapAt appear in queuedCommands (not just 3),
    /// missing queue is NEVER silently fabricated as 「早班」, and alarm_hold is parsed & clearable.
    func testOfflineQueuedCommandsShowAllTypesAndNeverGuessMorningShift() throws {
        let guardState = SharedStateGuard()
        defer { guardState.restore() }
        let snap = try Self.snap()
        let snapAt = snap["at"]?.strictNumber.flatMap(safeInt) ?? (nowSec() - 60)
        Relay.shared.snap = snap
        Relay.shared.queuedCmds = [
            // Missing `queue` must NOT silently toggle 早班 off!
            QueuedCmd(ts: snapAt + 10, body: .object(["action": .string("skip_today")])),
            QueuedCmd(ts: snapAt + 20, body: .object(["action": .string("set_config"), "owner": .string("MAA"), "path": .string("Info.Stage"), "value": .string("DS-2")])),
            QueuedCmd(ts: snapAt + 30, body: .object(["action": .string("set_master"), "owner": .string("OK-WW"), "changes": .object(["a": .int(1), "b": .int(2)])])),
            QueuedCmd(ts: snapAt + 40, body: .object(["action": .string("run_now"), "queue": .string("晚班"), "shutdown_after": .bool(true)])),
            QueuedCmd(ts: snapAt + 50, body: .object(["action": .string("weekly_boss"), "index": .int(4)])),
            QueuedCmd(ts: snapAt + 60, body: .object(["action": .string("monthcard"), "game": .string("明日方舟")])),
            QueuedCmd(ts: snapAt + 70, body: .object(["action": .string("alarm_hold"), "on": .bool(true), "reason": .string("模拟器异常")])),
            // Live-only commands (estop/refresh) are dropped by relay on boot and must not clutter queuedCommands.
            QueuedCmd(ts: snapAt + 80, body: .object(["action": .string("refresh")])),
        ]
        let d = StatusData.from(relay: Relay.shared, live: Live.shared, stamina: StaminaStore.shared, pending: Pending.shared,
                                currentQueue: "早班", estopAt: 0, now: Self.machineAt("08:10"))
        // 早班 must remain runsToday=true because skip_today omitted `queue`.
        XCTAssertEqual(d.plan.first(where: { $0.queueName == "早班" })?.runsToday, true)
        XCTAssertEqual(d.queuedCommands.count, 7)
        let summaries = d.queuedCommands.map(\.summary).joined(separator: "\n")
        XCTAssertTrue(summaries.contains("跳过今日班次（未指定班次）"), summaries)
        XCTAssertTrue(summaries.contains("修改「明日方舟」Info.Stage → DS-2"), summaries)
        XCTAssertTrue(summaries.contains("修改「鸣潮」配置（2 项）"), summaries)
        XCTAssertTrue(summaries.contains("补跑「晚班」（跑完自动关机）"), summaries)
        XCTAssertTrue(summaries.contains("修改鸣潮周本 → 第 4 个"), summaries)
        XCTAssertTrue(summaries.contains("更新「明日方舟」月卡记录"), summaries)
        XCTAssertTrue(summaries.contains("开启故障留机锁（模拟器异常）"), summaries)
        XCTAssertEqual(d.alarmHoldReason, "模拟器异常（等待生效）")

        var ask: StatusAsk? = nil
        var queue = "早班"
        var edits: [String: EWEdit] = [:]
        let acts = StatusCommands.actions(d, ask: Binding(get: { ask }, set: { ask = $0 }),
                                          storedQueue: Binding(get: { queue }, set: { queue = $0 }),
                                          edits: Binding(get: { edits }, set: { edits = $0 }))
        let clear = try XCTUnwrap(acts.clearAlarmHold())
        XCTAssertEqual(clear.body["action"]?.string, "alarm_hold")
        XCTAssertEqual(clear.body["off"]?.bool, true)
    }

    /// Empty `{}` or `null` or `{"on": false}` for `relay.故障留机` must NEVER show a phantom alarm hold card.
    func testEmptyOrInactiveAlarmHoldDoesNotShowLock() throws {
        let guardState = SharedStateGuard()
        defer { guardState.restore() }
        let baseSnap = try Self.snap()
        for (label, holdVal) in [
            ("empty object {}", JSONValue.object([:])),
            ("null", JSONValue.null),
            ("explicit off", JSONValue.object(["on": .bool(false), "原因": .string("已解除")])),
            ("empty array", JSONValue.array([])),
        ] {
            var root = baseSnap.object ?? [:]
            var relayObj = root["relay"]?.object ?? [:]
            relayObj["故障留机"] = holdVal
            root["relay"] = .object(relayObj)
            Relay.shared.snap = .object(root)
            Relay.shared.queuedCmds = []
            let d = StatusData.from(relay: Relay.shared, live: Live.shared, stamina: StaminaStore.shared, pending: Pending.shared,
                                    currentQueue: "早班", estopAt: 0, now: Self.machineAt("09:15"))
            XCTAssertNil(d.alarmHoldReason, "Case '\(label)' must not display alarm hold")
        }
        // Positive case: explicit on=true with reason & until shows the hold card.
        var root = baseSnap.object ?? [:]
        var relayObj = root["relay"]?.object ?? [:]
        relayObj["故障留机"] = .object(["on": .bool(true), "原因": .string("模拟器异常"), "到": .string("2026-12-10 21:10")])
        root["relay"] = .object(relayObj)
        Relay.shared.snap = .object(root)
        Relay.shared.queuedCmds = []
        let dOn = StatusData.from(relay: Relay.shared, live: Live.shared, stamina: StaminaStore.shared, pending: Pending.shared,
                                  currentQueue: "早班", estopAt: 0, now: Self.machineAt("09:15"))
        XCTAssertTrue((dOn.alarmHoldReason ?? "").contains("模拟器异常"), String(describing: dOn.alarmHoldReason))
    }

    /// 2026-12-10: raw English internal task IDs in `steps` (e.g. from older heartbeat) must translate to Chinese,
    /// deduplicate against already-completed Chinese rows, and recompute accurate `stepIdx`/`stepTotal`.
    func testRunStepsTranslateEnglishIdsAndDeduplicate() throws {
        let raw = try JSONValue.parse("""
            {
              "script": "MaaEnd",
              "name": "终末地",
              "started": 1796867000,
              "est_sec": 3600,
              "at": 1796868100,
              "step": "采集",
              "step_idx": 13,
              "step_total": 29,
              "steps": [
                {"title": "领奖励", "status": "done", "detail": "赠送干员礼物", "at": 1796867460},
                {"title": "基建", "status": "done", "detail": "装备制造", "at": 1796867480},
                {"title": "基质分解回收", "status": "done", "detail": "", "at": 1796868000},
                {"title": "刷体力", "status": "done", "detail": "基质（源石研究园）", "at": 1796868050},
                {"title": "GiftOperator", "status": "pending", "detail": "", "at": 0},
                {"title": "GearAssembly", "status": "pending", "detail": "", "at": 0},
                {"title": "DecomposeWeaponEssence", "status": "pending", "detail": "", "at": 0},
                {"title": "AutoEssence", "status": "pending", "detail": "", "at": 0},
                {"title": "AutoCollect", "status": "running", "detail": "", "at": 1796868090},
                {"title": "DailyRewards", "status": "pending", "detail": "", "at": 0}
              ]
            }
            """)
        let run = try XCTUnwrap(statusActiveRun(from: raw))
        XCTAssertEqual(run.steps.count, 6, "4 done + 1 running + 1 pending; 4 duplicate English IDs removed")
        XCTAssertEqual(run.stepIdx, 5)
        XCTAssertEqual(run.stepTotal, 6)
        XCTAssertFalse(run.steps.contains(where: { $0.title == "GiftOperator" || $0.title == "AutoCollect" || $0.title == "DailyRewards" }))
        XCTAssertEqual(run.steps.map(\.title), ["领奖励", "基建", "基质分解回收", "刷体力", "采集", "领奖励"])
        XCTAssertEqual(run.steps[4].status, .running)
        XCTAssertEqual(run.steps[5].detail, "日常奖励领取")
    }
}
