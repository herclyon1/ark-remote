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

        // When no fresher cred is available, the real Skland message is preserved.
        store.onAuth401 = { nil }
        let (arkFail, _) = await store.skland(oldSk)
        XCTAssertEqual(arkFail.error, "森空岛 HTTP 401（用户未登录）")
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
}
