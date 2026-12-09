import SwiftUI
import XCTest
@testable import ArkRemote

/// Covers three user-reported improvements:
/// 1. 森空岛 HTTP 401 self-healing (single-flight refresh, noStore, JSON error detail, COS cred fallback).
/// 2. Fast live running-script status via COS hb.json + multi-color ▶️ progress bar metrics.
/// 3. 「补跑一趟，跑完自动关机」 (`run_now` with `shutdown_after: true`).
@MainActor final class LiveProgressAndAuthTests: XCTestCase {
    func testSklandSingleFlightAndNoStore() async throws {
        let saved = SharedStateGuard()
        defer { saved.restore() }
        let store = StaminaStore()
        var refreshHits = 0
        var sawNoStore: [Bool] = []
        store.fetch = { url, _, _, _, noStore in
            sawNoStore.append(noStore)
            if url.contains("/web/v1/auth/refresh") {
                refreshHits += 1
                try? await Task.sleep(nanoseconds: 50_000_000)
                let body = #"{"code":0,"timestamp":"\#(nowSec())","data":{"token":"tok-fresh"}}"#
                return (Data(body.utf8), 200)
            }
            return (Data(#"{"code":0,"data":{}}"#.utf8), 200)
        }
        let sk: JSONValue = .object(["cred": .string("c-sf"), "token": .string("t-old"), "dId": .string("d-1")])
        async let r1 = store.skRefresh(sk)
        async let r2 = store.skRefresh(sk)
        let (ts1, ts2) = try await (r1, r2)
        XCTAssertEqual(refreshHits, 1, "concurrent skRefresh must coalesce so signing token is not overwritten")
        XCTAssertEqual(ts1.token, "tok-fresh")
        XCTAssertEqual(ts2.token, "tok-fresh")
        XCTAssertEqual(sawNoStore, [true])
    }

    func testSkland401RecoversFromCosAndPreservesErrorDetail() async {
        let saved = SharedStateGuard()
        defer { saved.restore() }
        let store = StaminaStore()
        var recovered = 0
        store.fetch = { url, _, headers, _, _ in
            if url.contains("/web/v1/auth/refresh") {
                if headers["cred"] == "cred-old" {
                    return (Data(#"{"code":10002,"message":"用户未登录"}"#.utf8), 401)
                }
                return (Data(#"{"code":0,"timestamp":"\#(nowSec())","data":{"token":"tok-new"}}"#.utf8), 200)
            }
            if url.contains("/api/v1/game/player/info") {
                return (Data(#"{"code":0,"data":{"status":{"ap":{"current":120,"max":180,"lastApAddTime":\#(nowSec())}}}}"#.utf8), 200)
            }
            return (Data(#"{"code":0,"data":{"detail":{"dungeon":{"curStamina":"200","maxStamina":"360","maxTs":"\#(nowSec() + 3600)"}}}}"#.utf8), 200)
        }
        let oldSk: JSONValue = .object(["cred": .string("cred-old"), "token": .string("t0"), "dId": .string("d1"),
                                        "uid": .string("19237299"), "efRole": .string("1001"), "efServer": .string("1")])
        let newSk: JSONValue = .object(["cred": .string("cred-new"), "token": .string("t1"), "dId": .string("d1"),
                                        "uid": .string("19237299"), "efRole": .string("1001"), "efServer": .string("1")])
        store.onAuth401 = {
            recovered += 1
            return newSk
        }
        let (ark, ef) = await store.skland(oldSk)
        XCTAssertEqual(recovered, 1)
        XCTAssertNil(ark.error)
        XCTAssertEqual(ark.current, 120)
        XCTAssertNil(ef.error)
        XCTAssertEqual(ef.current, 200)

        // When no fresher cred is available, the tile says so in words, not 「HTTP 401」 (12-06 21:34).
        store.onAuth401 = { nil }
        let (arkFail, _) = await store.skland(oldSk)
        XCTAssertEqual(arkFail.error, "森空岛登录过期，游戏机换新登录后自动恢复")
    }

    /// 4-17: 库街区 HTTP 401 / code 220 auto-refreshes via onKuroAuth401 (from COS state.json `密钥.kuro`) and retries once;
    /// when refresh fails, surfaces plain-Chinese guidance instead of raw 「库街区 HTTP 401」 or 「code 220」.
    func testKuro401AndCode220RecoversFromCosAndShowsPlainChineseError() async {
        let saved = SharedStateGuard()
        defer { saved.restore() }
        let store = StaminaStore()
        let now = Int(Relay.shared.serverNowMs() / 1000)

        // 1. fromSnapshot adopts `密钥.kuro` (did + token) and preserves did if a later snapshot omits it.
        let snapWithKuro: JSONValue = .object([
            "密钥": .object([
                "kuro": .object(["token": .string("kuro-tok-snap"), "did": .string("kuro-did-snap")]),
            ]),
        ])
        XCTAssertTrue(store.fromSnapshot(snapWithKuro))
        XCTAssertEqual(store.tokens?["kuro"]?["token"]?.string, "kuro-tok-snap")
        XCTAssertEqual(store.tokens?["kuro"]?["did"]?.string, "kuro-did-snap")
        XCTAssertFalse(store.fromSnapshot(snapWithKuro), "identical kuro snapshot must not trigger redundant write")

        // 2. HTTP 401 recovers via onKuroAuth401 and returns live waveplates.
        var recovered = 0
        store.fetch = { url, _, headers, _, _ in
            if headers["token"] == "kuro-old" {
                return (Data(#"{"code":401,"msg":"unauthorized"}"#.utf8), 401)
            }
            if url.contains("/gamer/widget/game3/getData") {
                let body = """
                    {"success":true,"code":200,"data":{"serverTime":\(now),"energyData":{"cur":180,"total":240,"refreshTimeStamp":\(now + 3600)},"storeEnergyData":{"cur":100,"total":480},"weeklyData":{"cur":2,"total":3},"livenessData":{"cur":100,"total":100}}}
                    """
                return (Data(body.utf8), 200)
            }
            return (Data(#"{"success":true,"code":200,"data":{}}"#.utf8), 200)
        }
        let oldKuro: JSONValue = .object(["token": .string("kuro-old"), "did": .string("d1"), "roleId": .string("1001"), "serverId": .string("76402e5b20be2c39f095a152090afddc")])
        let freshKuro: JSONValue = .object(["token": .string("kuro-fresh"), "did": .string("d1"), "roleId": .string("1001"), "serverId": .string("76402e5b20be2c39f095a152090afddc")])
        store.onKuroAuth401 = {
            recovered += 1
            return freshKuro
        }
        let wwRecovered = await store.kuro(oldKuro)
        XCTAssertEqual(recovered, 1)
        XCTAssertNil(wwRecovered.error)
        XCTAssertEqual(wwRecovered.waveplates, 230) // 240 - ceil(3600/360) = 230

        // 3. API code 220 with HTTP 200 also triggers onKuroAuth401 auto-refresh.
        store.fetch = { url, _, headers, _, _ in
            if headers["token"] == "kuro-old" {
                return (Data(#"{"success":false,"code":220,"msg":"登录已过期"}"#.utf8), 200)
            }
            let body = """
                {"success":true,"code":200,"data":{"serverTime":\(now),"energyData":{"cur":200,"total":240,"refreshTimeStamp":\(now + 3600)},"storeEnergyData":{"cur":0,"total":480},"weeklyData":{"cur":3,"total":3},"livenessData":{"cur":100,"total":100}}}
                """
            return (Data(body.utf8), 200)
        }
        let wwRecovered220 = await store.kuro(oldKuro)
        XCTAssertEqual(recovered, 2)
        XCTAssertNil(wwRecovered220.error)
        XCTAssertEqual(wwRecovered220.waveplates, 230)

        // 4. Unrecoverable HTTP 401 & code 220 show plain-Chinese wording, never raw "库街区 HTTP 401" or "code 220".
        store.onKuroAuth401 = { nil }
        let wwFail220 = await store.kuro(oldKuro)
        XCTAssertEqual(wwFail220.error, StaminaStore.kuroAuthExpiredText)
        XCTAssertFalse((wwFail220.error ?? "").contains("HTTP 401"))
        XCTAssertFalse((wwFail220.error ?? "").contains("code 220"))

        store.fetch = { _, _, _, _, _ in (Data("unauthorized".utf8), 401) }
        let wwFail401 = await store.kuro(oldKuro)
        XCTAssertEqual(wwFail401.error, StaminaStore.kuroAuthExpiredText)
    }

    func testSkland401OnSignedEndpointForceRefreshesToken() async {
        let saved = SharedStateGuard()
        defer { saved.restore() }
        let store = StaminaStore()
        var refreshN = 0
        var infoN = 0
        store.fetch = { url, _, _, _, _ in
            if url.contains("/web/v1/auth/refresh") {
                refreshN += 1
                return (Data(#"{"code":0,"timestamp":"\#(nowSec())","data":{"token":"tok-\#(refreshN)"}}"#.utf8), 200)
            }
            if url.contains("/api/v1/game/player/info") {
                infoN += 1
                if infoN == 1 {
                    return (Data(#"{"code":10000,"message":"请求异常"}"#.utf8), 401)
                }
                return (Data(#"{"code":0,"data":{"status":{"ap":{"current":90,"max":180,"lastApAddTime":\#(nowSec())}}}}"#.utf8), 200)
            }
            return (Data(#"{"code":0,"data":{"detail":{"dungeon":{"curStamina":"180","maxStamina":"360"}}}}"#.utf8), 200)
        }
        let sk: JSONValue = .object(["cred": .string("cred-ok"), "token": .string("t0"), "dId": .string("d1"),
                                     "uid": .string("19237299"), "efRole": .string("1001"), "efServer": .string("1")])
        let (ark, ef) = await store.skland(sk)
        XCTAssertEqual(refreshN, 2)
        XCTAssertEqual(infoN, 2)
        XCTAssertEqual(ark.current, 90)
        XCTAssertEqual(ef.current, 180)
    }

    func testFastCosHbRunProgressAndClearOnFinish() async {
        let saved = SharedStateGuard()
        defer { saved.restore() }
        let r = Relay()
        r.config = RelayConfig(topic: "t", pin: "1")
        let tNow = nowSec()
        // Older state.json still lists MAA, while fresher hb.json shows MaaEnd at 50%.
        r.snap = .object([
            "at": .int(tNow - 40),
            "run": .object(["服务": .string("RUNNING"), "在跑的": .array([.string("MAA")])]),
            "relay": .object(["补跑完关机": .object(["queue": .string("晚班")])]),
        ])
        r.fetchHb = { _ in
            let body = #"{"at":\#(tNow - 2),"every":30,"cos_every":30,"run":{"script":"MaaEnd","name":"终末地","started":\#(tNow - 300),"est_sec":600,"at":\#(tNow - 2),"procs":["Endfield"]}}"#
            return (Data(body.utf8), 200)
        }
        let live = Live(relay: r)
        await live.readCosHb()
        let d1 = StatusData.from(relay: r, live: live, stamina: StaminaStore(), pending: Pending(),
                                 currentQueue: "晚班", estopAt: 0, now: Date(timeIntervalSince1970: TimeInterval(tNow)))
        XCTAssertTrue(d1.online)
        XCTAssertEqual(d1.activeRun?.script, "MaaEnd")
        XCTAssertEqual(d1.activeRun?.name, "终末地")
        XCTAssertEqual(d1.activeRun?.percent(at: Date(timeIntervalSince1970: TimeInterval(tNow))), 50)
        XCTAssertEqual(d1.activeRun?.remainingText(at: Date(timeIntervalSince1970: TimeInterval(tNow))), "预计还剩 5 分钟")
        XCTAssertTrue(d1.activeRun?.etaText(at: Date(timeIntervalSince1970: TimeInterval(tNow))).hasPrefix("预计 ") == true)
        XCTAssertEqual(d1.busy, ["终末地"])
        XCTAssertEqual(d1.manualShutdownQueue, "晚班")

        // Overtime clamps at 99% and says still running.
        let over = Date(timeIntervalSince1970: TimeInterval(tNow + 600))
        XCTAssertEqual(d1.activeRun?.percent(at: over), 99)
        XCTAssertEqual(d1.activeRun?.remainingText(at: over), "已超预计，仍在运行")

        // Three games have three distinct native colors.
        let cMaa = StatusPage.scriptColor("MAA")
        let cEnd = StatusPage.scriptColor("MaaEnd")
        let cWw = StatusPage.scriptColor("OK-WW")
        XCTAssertEqual(cMaa, Color.blue)
        XCTAssertEqual(cEnd, Color.orange)
        XCTAssertEqual(cWw, Color.purple)

        // Newer hb.json with no `run` clears activeRun & stale busy immediately.
        r.fetchHb = { _ in
            let body = #"{"at":\#(tNow + 5),"every":30,"cos_every":30}"#
            return (Data(body.utf8), 200)
        }
        await live.readCosHb()
        let d2 = StatusData.from(relay: r, live: live, stamina: StaminaStore(), pending: Pending(),
                                 currentQueue: "晚班", estopAt: 0)
        XCTAssertNil(d2.activeRun)
        XCTAssertEqual(d2.busy, [])
    }

    func testRunNowOffersManualShutdownAfterOption() {
        var d = StatusData()
        d.currentQueue = "晚班"
        var ask: StatusAsk? = nil
        var queue = "晚班"
        var edits: [String: EWEdit] = [:]
        let actions = StatusCommands.actions(d, ask: Binding(get: { ask }, set: { ask = $0 }),
                                             storedQueue: Binding(get: { queue }, set: { queue = $0 }),
                                             edits: Binding(get: { edits }, set: { edits = $0 }))
        let q = actions.runNow()
        XCTAssertNotNil(q)
        XCTAssertEqual(q?.body["action"]?.string, "run_now")
        XCTAssertEqual(q?.body["queue"]?.string, "晚班")
        XCTAssertNil(q?.body["shutdown_after"])
        XCTAssertEqual(q?.altOk, "补跑一趟，跑完自动关机")
        let alt = q?.withAlt()
        XCTAssertEqual(alt?.body["action"]?.string, "run_now")
        XCTAssertEqual(alt?.body["queue"]?.string, "晚班")
        XCTAssertEqual(alt?.body["shutdown_after"]?.bool, true)
        XCTAssertEqual(alt?.okText, "已派：补跑一趟，跑完自动关机")
    }

    func testExternalQueuedSkipTodayReflectedBeforeMachineBoots() {
        let saved = SharedStateGuard()
        defer { saved.restore() }
        let r = Relay()
        r.config = RelayConfig(topic: "t", pin: "1234")
        let snapTs = nowSec() - 3600
        r.snap = .object([
            "at": .int(snapTs),
            "queues": .array([
                .object(["名": .string("早班"), "定时": .bool(true), "脚本": .array([.string("MAA"), .string("MaaEnd"), .string("OK-WW")]), "时刻": .array([.string("09:00")])]),
                .object(["名": .string("晚班"), "定时": .bool(true), "脚本": .array([.string("MAA")]), "时刻": .array([.string("21:30")])]),
            ]),
            "plan": .string("🕘 09:00　东京 10:00\n▸ 明日方舟\n▸ 终末地\n▸ 鸣潮\n🕘 21:30　东京 22:30\n▸ 明日方舟"),
            "relay": .object(["今天跳过队列": .array([]), "下次别关机": .bool(false)]),
        ])
        // Simulate Mac order-now.sh sending skip_today for 晚班 while machine is off.
        let cmdEnv = Relay.commandEnvelope(pin: "1234", ts: snapTs + 1200, cmdId: "c1",
                                           body: .object(["action": .string("skip_today"), "queue": .string("晚班"), "day": .string(statusBeijingToday())]))
        let ntfyEvent: JSONValue = .object(["event": .string("message"), "time": .int(snapTs + 1200), "message": .string(cmdEnv.encodedString())])
        let parsed = Relay.parseCmdEnvelope(ntfyEvent, pin: "1234")
        XCTAssertNotNil(parsed)
        if let parsed { r.noteQueuedCmd(parsed) }

        let d = StatusData.from(relay: r, live: Live(relay: r), stamina: StaminaStore(), pending: Pending(relay: r),
                                currentQueue: "晚班", estopAt: 0)
        let evening = d.plan.first { $0.queueName == "晚班" }
        XCTAssertEqual(evening?.runsToday, false)
        XCTAssertEqual(d.todayActual, "早班 跑 · 晚班 不跑")
        if case .sent(let text, let again)? = d.switchTags[StatusSwitchID.queue("晚班")] {
            XCTAssertTrue(text.contains("开机生效"), text)
            XCTAssertFalse(again)
        } else {
            XCTFail("expected queued external command tag on 晚班")
        }

        // A later unskip found first (live stream) and the earlier skip found after it (a mailbox read): the later one wins,
        // and a second read does not drop what the first found (pingInner reads 2 h back only).
        let unskip = QueuedCmd(ts: snapTs + 1800, body: .object(["action": .string("unskip_today"), "queue": .string("晚班")]))
        r.queuedCmds = []
        r.noteQueuedCmd(unskip)
        if let parsed { r.noteQueuedCmd(parsed) }
        XCTAssertEqual(r.queuedCmds.map(\.ts), [snapTs + 1200, snapTs + 1800])
        let d2 = StatusData.from(relay: r, live: Live(relay: r), stamina: StaminaStore(), pending: Pending(relay: r),
                                 currentQueue: "晚班", estopAt: 0)
        XCTAssertEqual(d2.plan.first { $0.queueName == "晚班" }?.runsToday, true)

        // Once the machine boots and adopts a fresher snapshot, queuedCmds older than snapAt are pruned.
        r.adopt(.object(["at": .int(snapTs + 2400), "queues": .array([]), "relay": .object([:])]))
        XCTAssertTrue(r.queuedCmds.isEmpty)
    }

    /// 2026-12-07 10:29 「离线状态短暂过后刷新成在线」: back from the background, the first frames drew the verdict from before
    /// (「关机」) until becameVisible asked again. Going to the background leaves 「正在确认」 instead; a beating machine keeps its line.
    func testBackgroundLeavesNoStaleOffVerdict() {
        let saved = SharedStateGuard()
        defer { saved.restore() }
        let r = Relay()
        r.config = RelayConfig(topic: "t", pin: "1")
        let live = Live(relay: r)
        r.setStatus("关机 · 最后心跳 08:00", "off", presence: .machineOff)
        live.stop()
        XCTAssertEqual(r.statusText, "正在确认是否在线…")
        XCTAssertEqual(r.presence, .unknown)

        live.lastHb = r.serverNowMs()
        live.updateLive()
        live.stop()
        XCTAssertEqual(r.presence, .online, r.statusText)
    }

    func testSegmentedPickerCleanVectorProgressBarAndLiveStepFields() throws {
        // 1. Segmented picker has no 「未启用定时」 suffix and progress bar has no ▶️ emoji.
        let pageSrc = try RepoFiles.lines("Sources/ArkRemote/Pages/Status/StatusPage.swift").joined(separator: "\n")
        XCTAssertFalse(pageSrc.contains("（未启用定时）"), "segmented picker must not wrap with （未启用定时）")
        XCTAssertFalse(pageSrc.contains("▶️"), "progress bar must use vector icon instead of system emoji")
        XCTAssertTrue(pageSrc.contains("arrowtriangle.down.fill"))

        // 2. Live step, 3-color proportional segments (actual_sec for done), and collapsible steps checklist.
        let tNow = nowSec()
        let raw: JSONValue = .object([
            "script": .string("OK-WW"),
            "name": .string("鸣潮"),
            "started": .int(tNow - 300),
            "est_sec": .int(900),
            "at": .int(tNow - 5),
            "procs": .array([.string("ok-ww")]),
            "queue": .string("早班"),
            "q_idx": .int(2),
            "q_total": .int(3),
            "q_next": .array([.string("终末地")]),
            "step": .string("刷体力 · 凝素领域（体力 239）"),
            "step_idx": .int(2),
            "step_total": .int(4),
            "step_at": .int(tNow - 10),
            "segments": .array([
                .object(["script": .string("MAA"), "name": .string("明日方舟"), "status": .string("done"), "est_sec": .int(480), "actual_sec": .int(720), "elapsed_sec": .int(720)]),
                .object(["script": .string("OK-WW"), "name": .string("鸣潮"), "status": .string("running"), "est_sec": .int(900), "actual_sec": .int(0), "elapsed_sec": .int(300)]),
                .object(["script": .string("MaaEnd"), "name": .string("终末地"), "status": .string("pending"), "est_sec": .int(1200), "actual_sec": .int(0), "elapsed_sec": .int(0)]),
            ]),
            "steps": .array([
                .object(["title": .string("启动登录"), "status": .string("done"), "detail": .string(""), "at": .int(tNow - 240)]),
                .object(["title": .string("刷体力"), "status": .string("running"), "detail": .string("凝素领域（体力 239）"), "at": .int(tNow - 10)]),
                .object(["title": .string("刷聚落"), "status": .string("pending"), "detail": .string(""), "at": .int(0)]),
                .object(["title": .string("领奖励"), "status": .string("pending"), "detail": .string(""), "at": .int(0)]),
            ]),
        ])
        let run = try XCTUnwrap(statusActiveRun(from: raw))
        let nowDate = Date(timeIntervalSince1970: TimeInterval(tNow))
        XCTAssertEqual(run.stepLine(at: nowDate), "此刻在干：刷体力 · 凝素领域（体力 239）（2/4）")
        XCTAssertEqual(run.queueLine, "早班 · 第 2/3 个脚本")
        XCTAssertEqual(run.effectiveSegments.map(\.script), ["MAA", "OK-WW", "MaaEnd"], "strictly preserves AUTO-MAS order")
        XCTAssertEqual(run.segmentWeights(at: nowDate), [720, 900, 1200], "done MAA retains real actual_sec=720")
        XCTAssertEqual(run.activeSegmentIndex, 1)
        XCTAssertEqual(run.activeSegmentPercent(at: nowDate), 33)
        // Overall shift: (720 + 300) / (720 + 900 + 1200) = 1020 / 2820 = 36%
        XCTAssertEqual(run.shiftPercent(at: nowDate), 36)
        // Remaining: (900 - 300) + 1200 = 1800s = 30 min
        XCTAssertEqual(run.shiftRemainingSec(at: nowDate), 1800)
        XCTAssertEqual(run.steps.map(\.title), ["启动登录", "刷体力", "刷聚落", "领奖励"])
        XCTAssertEqual(run.steps.map(\.status), [.done, .running, .pending, .pending])

        // Unified plain-Chinese wording on 班次 hints across all 3 games (never drops farming type like 基质/凝素领域/钱币收集).
        XCTAssertEqual(statusPlainPlanHint("理智 DS-2 (固定)"), "刷体力 · DS-2（固定）")
        XCTAssertEqual(statusPlainPlanHint("体力刷 凝素领域，出 贝币"), "刷体力 · 凝素领域，出贝币")
        XCTAssertEqual(statusPlainPlanHint("理智用于 基质刷取（源石研究园）"), "刷体力 · 基质（源石研究园）")
        XCTAssertEqual(statusPlainPlanHint("理智用于 钱币收集"), "刷体力 · 钱币收集")
        XCTAssertEqual(statusPlainPlanHint("理智任务全部关闭"), "刷体力已关闭")
        XCTAssertEqual(statusPlainPlanHint("理智任务明天不跑"), "明天不刷体力")
        XCTAssertEqual(statusPlainPlanHint("清波片 模拟领域"), "刷体力 · 模拟领域")
        XCTAssertEqual(statusPlainPlanHint("刷理智 1-7"), "刷体力 · 1-7")

        // 3. Skipped shift past its due time says 「今天已跳过」 (never 「今天这班已过」 or 「未启用定时」).
        let skippedPast = StatusPlanBlock(time: "21:30", tokyo: "22:30", queueName: "晚班", runsToday: false,
                                          games: [], passedToday: true, nextRun: "明天 22:30")
        XCTAssertEqual(skippedPast.switchLine, "今天已跳过 · 明天 22:30 照常")
        let permanentOff = StatusPlanBlock(time: "", tokyo: "", queueName: "备用", runsToday: false,
                                           games: [], unscheduled: true)
        XCTAssertEqual(permanentOff.switchLine, "未启用定时")
    }
}
