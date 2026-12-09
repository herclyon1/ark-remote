import XCTest
@testable import ArkRemote

/// app-opt-round7-1108 (Gemini's dispatch, paired with the relay's relay-opt-round6-1108 R6-04).
///
/// R7-01: the send time is taken before the POST at every send, as Net.send stamps the envelope's ts, and a state of
/// the send's own second answers it (Pending.reconcile `<`): taken after the reply, a fast machine's state of second T
/// read as older than a sentAt of T + 1 and was skipped.
/// R7-02: a receipt is this change's when its "target" (modes.py add_receipt, phone_channel.receipt_target) is this
/// change's setting, and its "ts" (to the second) is not before the send; an older relay's receipt without them counts
/// by action and minute, as before.
/// R7-03: 森空岛's session is saved again when the machine hands over another role under the same cred; 库街区's
/// waveplates are timed on ntfy's clock (Relay.serverNowMs), as every other age in the app.
@MainActor final class ReceiptMatchTests: XCTestCase {
    private var saved: SharedStateGuard!
    private var skew: Double = 0
    private var stored: [(String, Any?)] = []

    override func setUp() async throws {
        saved = SharedStateGuard()
        skew = Relay.shared.clockSkewMs
        stored = [Pending.pendingKey, Pending.ackedKey].map { ($0, UserDefaults.standard.object(forKey: $0)) }
        Relay.shared.clockSkewMs = 0
    }

    override func tearDown() async throws {
        saved.restore()
        Relay.shared.clockSkewMs = skew
        for (k, v) in stored {
            if let v { UserDefaults.standard.set(v, forKey: k) } else { UserDefaults.standard.removeObject(forKey: k) }
        }
    }

    private func receipt(_ action: String, ts: Int?, target: String?, queued: Bool = false,
                         sent: String = "") -> JSONValue {
        var o: [String: JSONValue] = ["action": .string(action), "ok": .bool(true), "text": .string("好"),
                                      "at": .string(sent)]
        if !sent.isEmpty { o["sent"] = .string(sent) }
        if let ts { o["ts"] = .int(ts) }
        if let target { o["target"] = .string(target) }
        if queued { o["queued"] = .bool(true) }
        return .object(o)
    }

    private func state(at: Int, receipts: [JSONValue]) -> JSONValue {
        .object(["at": .int(at), "relay": .object(["最近指令": .array(receipts)])])
    }

    private func master(_ path: String, sentAt: Int) -> PendingEdit {
        PendingEdit(label: path, src: "master", owner: "终末地", path: path, from: .string("a"), to: .string("b"),
                    sentAt: sentAt)
    }

    // MARK: R7-01

    /// Every `relay.send(` takes its time before the call: no `nowSec()` in the lines that follow it.
    func testSendTimeTakenBeforeThePost() throws {
        for (path, lines) in try RepoFiles.swiftSources() {
            for (i, line) in lines.enumerated() where line.contains("try await relay.send(") {
                let after = lines[(i + 1)..<min(lines.count, i + 9)].prefix { !$0.contains("} catch") }
                XCTAssertFalse(after.contains { $0.contains("nowSec()") }, "\(path):\(i + 1): the send time is read after the POST")
                let before = lines[max(0, i - 3)..<i]
                if path.hasSuffix("Edits.swift") || path.hasSuffix("StatusCommands.swift") || path.hasSuffix("Pending.swift") {
                    XCTAssertTrue(before.contains { $0.contains("nowSec()") }, "\(path):\(i + 1): no send time taken before the POST")
                }
            }
        }
    }

    /// The machine answered within the send's own second: that state clears the change.
    func testStateOfTheSendSecondCounts() {
        let now = nowSec()
        let p = Pending(relay: .shared)
        p.items = ["k": master("AutoEssence/AutoEssenceMenu", sentAt: now)]
        p.liveVals = ["k": .string("b")]
        Relay.shared.snap = state(at: now, receipts: [])
        p.reconcile()
        XCTAssertNil(p.items["k"], "a state stamped in the send's own second is the answer")
        p.items = ["k": master("AutoEssence/AutoEssenceMenu", sentAt: now)]
        Relay.shared.snap = state(at: now - 1, receipts: [])
        p.reconcile()
        XCTAssertNotNil(p.items["k"], "a state from before the send is not")
    }

    // MARK: R7-02

    /// Two settings of one action saved in one second: each receipt answers only its own setting.
    func testReceiptMatchesItsOwnTarget() {
        let now = nowSec()
        let p = Pending(relay: .shared)
        Relay.shared.snap = state(at: now + 1, receipts: [
            receipt("set_master", ts: now, target: "终末地:AutoEssence/AutoEssenceMenu"),
        ])
        XCTAssertTrue(p.machineActed(on: master("AutoEssence/AutoEssenceMenu", sentAt: now)))
        XCTAssertFalse(p.machineActed(on: master("AutoEssence/AutoEssenceObtainMode", sentAt: now)),
                       "another setting's receipt is not this one's")
        // An older relay's receipt (no target, no ts): by action and minute, as before.
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = machineZone
        f.dateFormat = "MM-dd HH:mm"
        let minute = f.string(from: Date(timeIntervalSince1970: Double(now)))
        Relay.shared.snap = state(at: now + 1, receipts: [receipt("set_master", ts: nil, target: nil, sent: minute)])
        XCTAssertTrue(p.machineActed(on: master("AutoEssence/AutoEssenceObtainMode", sentAt: now)))
    }

    /// A receipt with "ts" counts to the second: one from before the send (an earlier press of the same setting, the
    /// same minute) does not.
    func testReceiptTsCountsToTheSecond() {
        let now = nowSec()
        let p = Pending(relay: .shared)
        let edit = master("AutoEssence/AutoEssenceMenu", sentAt: now)
        Relay.shared.snap = state(at: now, receipts: [receipt("set_master", ts: now - 30,
                                                              target: "终末地:AutoEssence/AutoEssenceMenu")])
        XCTAssertFalse(p.machineActed(on: edit), "30 s before the send is an earlier press")
        Relay.shared.snap = state(at: now, receipts: [receipt("set_master", ts: now - 1,
                                                              target: "终末地:AutoEssence/AutoEssenceMenu")])
        XCTAssertTrue(p.machineActed(on: edit), "within the 2 s the whole seconds may differ by")
    }

    /// 排队中 ends with the final receipt of the same send (ts and target), not with another setting's.
    func testQueuedEndsWithItsOwnFinalReceipt() {
        let now = nowSec()
        let p = Pending(relay: .shared)
        let edit = master("AutoEssence/AutoEssenceMenu", sentAt: now)
        let q = receipt("set_master", ts: now, target: "终末地:AutoEssence/AutoEssenceMenu", queued: true)
        Relay.shared.snap = state(at: now, receipts: [q, receipt("set_master", ts: now, target: "终末地:Other/Path")])
        XCTAssertTrue(p.isQueued(edit), "another setting's final receipt does not end this one's queue")
        Relay.shared.snap = state(at: now, receipts: [q, receipt("set_master", ts: now,
                                                                 target: "终末地:AutoEssence/AutoEssenceMenu")])
        XCTAssertFalse(p.isQueued(edit))
    }

    func testTargetOfEachKind() {
        XCTAssertEqual(Pending.target(of: master("A/B", sentAt: 0)), "终末地:A/B")
        XCTAssertEqual(Pending.target(of: PendingEdit(label: "方舟", src: "mas", owner: "MAA", path: "Stage.Stage",
                                                      to: .string("1-7"), sentAt: 0)), "MAA:Stage.Stage")
        XCTAssertEqual(Pending.target(of: PendingEdit(label: "晚班", src: "relay", to: .bool(false), sentAt: 0,
                                                      body: .object(["action": .string("skip_today"),
                                                                     "queue": .string("晚班")]))), "晚班")
        XCTAssertEqual(Pending.target(of: PendingEdit(label: "周本", src: "wb", to: .int(1), sentAt: 0)), "")
    }

    // MARK: R7-03

    /// The same cred with another role: saved; with the same role, or none handed over: not.
    func testSessionSavedWhenTheRoleChanges() {
        let s = StaminaStore.shared
        s.saveTokens(.object(["sk": .object(["cred": .string("C"), "uid": .string("1"), "efRole": .string("R1"),
                                             "efServer": .string("1")])]))
        func snap(_ sk: [String: JSONValue]) -> JSONValue { .object(["密钥": .object(["sk": .object(sk)])]) }
        XCTAssertFalse(s.fromSnapshot(snap(["cred": .string("C"), "uid": .string("1"), "efRole": .string("R1")])))
        XCTAssertFalse(s.fromSnapshot(snap(["cred": .string("C")])), "nothing new handed over")
        XCTAssertTrue(s.fromSnapshot(snap(["cred": .string("C"), "uid": .string("1"), "efRole": .string("R2"),
                                           "efServer": .string("1")])), "another 终末地 role")
        XCTAssertEqual(s.tokens?["sk"]?["efRole"]?.string, "R2")
        XCTAssertTrue(s.fromSnapshot(snap(["cred": .string("C"), "uid": .string("2"), "efRole": .string("R2"),
                                           "efServer": .string("1")])), "another account")
    }

    /// 库街区's full-time stamp is read against ntfy's clock: a phone an hour slow does not show waveplates an hour short.
    func testWaveplatesOnNtfysClock() async throws {
        let s = StaminaStore.shared
        Relay.shared.clockSkewMs = 3_600_000                       // the phone is an hour behind ntfy
        let server = Relay.shared.serverNowMs() / 1000
        let widget: JSONValue = .object([
            "success": .bool(true), "code": .int(200),
            "data": .object([
                "serverTime": .double(server - 60),
                "energyData": .object(["cur": .int(200), "total": .int(240),
                                       "refreshTimeStamp": .double(server + 3600)]),   // full in an hour: 10 short
            ]),
        ])
        s.fetch = { _, _, _, _, _ in (widget.encoded(), 200) }
        let w = await s.kuro(.object(["token": .string("t"), "did": .string("d"), "roleId": .string("1"),
                                      "serverId": .string("s")]))
        XCTAssertEqual(w.waveplates, 230, "240 less the 10 an hour from full; on the phone's clock it read 220")
    }

    /// Wave G2 (A1-4): exact cmd_id matches only its own pending item even when two identical actions share the same second.
    func testReceiptMatchesByExactCmdId() {
        let now = nowSec()
        let p = Pending(relay: .shared)
        var e1 = master("AutoEssence/AutoEssenceMenu", sentAt: now)
        e1.cmdId = "cid-aaa"
        var e2 = master("AutoEssence/AutoEssenceMenu", sentAt: now)
        e2.cmdId = "cid-bbb"
        p.items = ["k1": e1, "k2": e2]
        p.liveVals = ["k1": .string("a"), "k2": .string("a")]
        let rQueued: JSONValue = .object([
            "action": .string("set_master"), "ok": .bool(true), "text": .string("排队中"),
            "at": .string("12-08 01:15"), "ts": .int(now), "cmd_id": .string("cid-aaa"), "queued": .bool(true),
        ])
        Relay.shared.snap = state(at: now, receipts: [rQueued])
        p.reconcile()
        if case .sent(let txt1) = p.tag(for: "k1") {
            XCTAssertTrue(txt1.contains("排队中"), txt1)
        } else {
            XCTFail("expected queued tag for k1")
        }
        if case .sent(let txt2) = p.tag(for: "k2") {
            XCTAssertFalse(txt2.contains("排队中"), "k2 must not be matched by k1's cmd_id receipt: \(txt2)")
        } else {
            XCTFail("expected waiting sent tag for k2")
        }
        // Now machine acts on cid-aaa (still liveVal == "a" != "b"): only k1 goes mismatch, k2 remains waiting!
        let rActed: JSONValue = .object([
            "action": .string("set_master"), "ok": .bool(true), "text": .string("已写入"),
            "at": .string("12-08 01:15"), "ts": .int(now), "cmd_id": .string("cid-aaa"), "queued": .bool(false),
        ])
        Relay.shared.snap = state(at: now, receipts: [rQueued, rActed])
        p.reconcile()
        if case .mismatch = p.tag(for: "k1") {} else { XCTFail("expected mismatch for k1") }
        if case .sent(let txt2) = p.tag(for: "k2") {
            XCTAssertFalse(txt2.contains("排队中"), txt2)
        } else {
            XCTFail("k2 must stay waiting when only cid-aaa acted")
        }
    }

    /// Wave G2 (A1-1): structured plan_blocks disambiguates two scheduled shifts running identical games directly by queue name.
    func testStructuredPlanBlocksDisambiguateIdenticalGameQueues() throws {
        let r = Relay.shared
        r.setStatus("开机中 · 刚刚更新", "on", presence: .online)
        r.snap = try JSONValue.parse("""
            {"at": \(nowSec()),
             "queues": [{"名": "早班", "定时": true, "脚本": ["MAA"]},
                        {"名": "晚班", "定时": true, "脚本": ["MAA"]}],
             "plan": "",
             "plan_blocks": [
               {"queue": "早班", "times": [{"time": "09:00", "tokyo": "10:00"}],
                "games": [{"script": "MAA", "name": "明日方舟", "hints": ["刷 DS-2"]}], "after": "跑完自动关机"},
               {"queue": "晚班", "times": [{"time": "21:30", "tokyo": "22:30"}],
                "games": [{"script": "MAA", "name": "明日方舟", "hints": ["刷 DS-2"]}], "after": "跑完自动关机"}
             ],
             "relay": {"最近指令": []}}
            """)
        let d = StatusData.from(relay: r, live: Live.shared, stamina: StaminaStore.shared, pending: Pending.shared,
                                currentQueue: "早班", estopAt: 0)
        XCTAssertEqual(d.plan.map(\.queueName), ["早班", "晚班"])
        XCTAssertEqual(d.plan.map(\.after), ["跑完自动关机", "跑完自动关机"])
    }

    /// Per-game relay execution (12-09): while MAA runs, editing OK-WW/MaaEnd says 「几秒内生效」 (never blanket 「跑完再生效」),
    /// only MAA edits show running-game wait; queued receipts display per-game text instead of blanket 「排队中 · 跑完执行」;
    /// and a COS heartbeat with `run: null` immediately clears stale `snap.run.在跑的`.
    func testPerGameWaitNoteAndQueuedReceiptText() {
        let now = nowSec()
        let r = Relay.shared
        let live = Live.shared
        let oldAlive = live.alive, oldHbRun = live.hbRun, oldHbRunAt = live.hbRunAt
        defer { live.alive = oldAlive; live.hbRun = oldHbRun; live.hbRunAt = oldHbRunAt }

        live.alive = true
        live.hbRun = .object(["script": .string("MAA"), "name": .string("明日方舟"), "queue": .string("早班"), "started": .int(now - 60)])
        live.hbRunAt = now
        r.snap = .object([
            "at": .int(now - 10),
            "run": .object(["在跑的": .array([.string("MAA")]), "当前": .object(["script": .string("MAA"), "queue": .string("早班")])]),
            "relay": .object(["最近指令": .array([])]),
        ])

        let p = Pending(relay: r)
        let wwEdit = PendingEdit(label: "鸣潮 · 无音区", src: "master", owner: "OK-WW", path: "DailyTask.json/Which Tacet Suppression to Farm",
                                 from: .int(1), to: .int(2), sentAt: now, cmdId: "cid-ww")
        let arkEdit = PendingEdit(label: "方舟 · 关卡", src: "mas", owner: "MAA", path: "Info.Stage",
                                  from: .string("1-7"), to: .string("DS-2"), sentAt: now, cmdId: "cid-ark")

        // Editing OK-WW while MAA runs -> applies immediately!
        p.items = ["ww": wwEdit]
        XCTAssertFalse(p.blockedByRunning(wwEdit))
        XCTAssertEqual(p.waitNote, "几秒内生效")

        // Editing MAA while MAA runs -> waits on 明日方舟.
        p.items = ["ark": arkEdit]
        XCTAssertTrue(p.blockedByRunning(arkEdit))
        XCTAssertEqual(p.waitNote, "「明日方舟」跑完再生效")

        // Mixed pending items: per-game queued receipt text on MAA + immediate wait note for OK-WW.
        let arkQueued: JSONValue = .object([
            "action": .string("set_config"), "ok": .bool(true),
            "text": .string("「明日方舟」还在跑，排队等它跑完执行"),
            "at": .string("12-09 09:10"), "ts": .int(now), "cmd_id": .string("cid-ark"), "queued": .bool(true),
        ])
        r.snap = .object([
            "at": .int(now),
            "run": .object(["在跑的": .array([.string("MAA")])]),
            "relay": .object(["最近指令": .array([arkQueued])]),
        ])
        p.items = ["ark": arkEdit, "ww": wwEdit]
        if case .sent(let txt) = p.tag(for: "ark") {
            XCTAssertEqual(txt, "「明日方舟」还在跑，排队等它跑完执行")
        } else {
            XCTFail("expected per-game queued tag for ark")
        }
        XCTAssertEqual(p.bar?.text, "1 项排队中，另 1 项已寄出 · 几秒内生效")

        // When only MAA edit remains queued, bar displays the specific per-game text.
        p.items = ["ark": arkEdit]
        XCTAssertEqual(p.bar?.text, "「明日方舟」还在跑，排队等它跑完执行")

        // Once COS heartbeat reports run ended (hbRun = nil at newer hbRunAt), stale snap.run.在跑的 no longer blocks MAA waitNote.
        live.hbRun = nil
        live.hbRunAt = now + 5
        r.snap = .object(["at": .int(now), "run": .object(["在跑的": .array([.string("MAA")])]), "relay": .object(["最近指令": .array([])])])
        XCTAssertFalse(p.blockedByRunning(arkEdit))
        XCTAssertEqual(p.waitNote, "几秒内生效")
    }

    /// `elsewhere == true` is shown grey (not red) and must not turn the top PendingBar red with 「机器没接受（见红字）」.
    func testElsewhereMismatchDoesNotShowRedBar() {
        let now = nowSec()
        let p = Pending(relay: .shared)
        var e = master("AutoEssence/AutoEssenceMenu", sentAt: now - 10)
        e.mismatchAt = now
        e.elsewhere = true
        p.items = ["k": e]
        XCTAssertEqual(p.bar?.hasMismatch, false)
        XCTAssertEqual(p.bar?.text, "1 项改动已在别处修改")
    }

    /// Unreadable master config clears stale liveVals for that game so reconcile never misfires against an earlier snapshot.
    func testEwUpdateLiveValsClearsStaleKeysOnUnreadableMaster() {
        let p = Pending.shared
        let oldLive = p.liveVals
        defer { p.liveVals = oldLive }
        p.liveVals["master|MaaEnd|AutoEssence/Mode"] = .string("old")
        ewUpdateLiveVals(game: "MaaEnd", master: EWMaster())
        XCTAssertNil(p.liveVals["master|MaaEnd|AutoEssence/Mode"])
    }
}
