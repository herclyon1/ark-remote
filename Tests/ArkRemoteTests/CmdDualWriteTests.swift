import Foundation
import XCTest
@testable import ArkRemote

/// BLOCKER-02 hybrid command delivery: every `Relay.send(_:)` stamps a unique client `cmd_id` into the envelope and
/// dual-writes in parallel to (1) ntfy POST for sub-second online wakeup and (2) Tencent COS `ark-diag-1315873325`
/// anonymous write-only PUT `cmd/<ts>-<cmd_id>.json` (`x-cos-forbid-overwrite: true`, zero keys, zero encryption,
/// zero polling, no 24h MAX_AGE drop). Either channel landing counts as success; only dual failure throws.
@MainActor final class CmdDualWriteTests: XCTestCase {
    private static let overrideKeys = ["ark-ntfy-base", cmdBucketOverrideKey, "ark-diag-bucket"]
    private var savedDefaults: [(String, Any?)] = []
    private var savedDiagEnabled = false

    override func setUp() async throws {
        savedDefaults = Self.overrideKeys.map { ($0, UserDefaults.standard.object(forKey: $0)) }
        savedDiagEnabled = DiagLog.shared.enabled
        for k in Self.overrideKeys { UserDefaults.standard.removeObject(forKey: k) }
    }

    override func tearDown() async throws {
        for (k, v) in savedDefaults {
            if let v { UserDefaults.standard.set(v, forKey: k) } else { UserDefaults.standard.removeObject(forKey: k) }
        }
        if DiagLog.shared.enabled != savedDiagEnabled {
            DiagLog.shared.setEnabled(savedDiagEnabled)
        }
    }

    private func makeRelay(topic: String = "ark-unit-topic", pin: String = "4321", awaitCos: Bool = true) -> Relay {
        let r = Relay()
        r.config = RelayConfig(topic: topic, pin: pin)
        r.clockSkewMs = 0
        r.awaitCosForTests = awaitCos
        return r
    }

    private struct CapturedRequest: Sendable {
        let url: String
        let method: String
        let headers: [String: String]
        let body: Data
    }

    private final class RequestRecorder: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [CapturedRequest] = []
        func append(_ req: CapturedRequest) {
            lock.lock(); items.append(req); lock.unlock()
        }
        var all: [CapturedRequest] {
            lock.lock(); defer { lock.unlock() }; return items
        }
    }

    /// 1. Envelope carries `cmd_id` alongside all legacy fields (`v`, `kind`, `pin`, `ts`, `body`),
    ///    and both ntfy POST and COS PUT receive the exact same payload bytes.
    func testEnvelopeCarriesCmdIdAndLegacyFields() async throws {
        UserDefaults.standard.set("http://127.0.0.1:18081/", forKey: "ark-ntfy-base")
        UserDefaults.standard.set("http://127.0.0.1:18082/", forKey: cmdBucketOverrideKey)

        let r = makeRelay(topic: "MyTopicCase", pin: "9527")
        let rec = RequestRecorder()
        r.sendTransport = { url, method, headers, body in
            rec.append(CapturedRequest(url: url, method: method, headers: headers, body: body))
            return (Data("{}".utf8), 200)
        }

        let body: JSONValue = .object(["action": .string("run_now"), "confirmed": .bool(true), "queue": .string("早班")])
        let receipt1 = try await r.send(body)
        let receipt2 = try await r.send(body)

        XCTAssertEqual(receipt1.channel, "ntfy+cos")
        XCTAssertTrue(receipt1.ntfyOK)
        XCTAssertTrue(receipt1.cosOK)
        XCTAssertNil(receipt1.ntfyError)
        XCTAssertNil(receipt1.cosError)
        XCTAssertEqual(r.lastSendReceipt, receipt2)

        // cmd_id format: <ts_ms>-<8 lowercase hex>, unique per send
        let idPattern = try NSRegularExpression(pattern: #"^\d{13}-[0-9a-f]{8}$"#)
        for id in [receipt1.cmdId, receipt2.cmdId] {
            let range = NSRange(location: 0, length: (id as NSString).length)
            XCTAssertNotNil(idPattern.firstMatch(in: id, range: range), "unexpected cmd_id: \(id)")
        }
        XCTAssertNotEqual(receipt1.cmdId, receipt2.cmdId)
        XCTAssertEqual(receipt1.cosKey, "cmd/\(receipt1.ts)-\(receipt1.cmdId).json")

        let firstTwo = Array(rec.all.prefix(2))
        XCTAssertEqual(firstTwo.count, 2)
        let ntfyReq = try XCTUnwrap(firstTwo.first { $0.method == "POST" })
        let cosReq = try XCTUnwrap(firstTwo.first { $0.method == "PUT" })

        XCTAssertEqual(ntfyReq.url, "http://127.0.0.1:18081/MyTopicCase")
        XCTAssertEqual(cosReq.url, "http://127.0.0.1:18082/cmd/\(receipt1.ts)-\(receipt1.cmdId).json")
        XCTAssertEqual(cosReq.headers["Content-Type"], "application/json")
        XCTAssertEqual(cosReq.headers["x-cos-forbid-overwrite"], "true")
        XCTAssertNil(cosReq.headers["Authorization"], "COS PUT must stay anonymous (no keys)")
        XCTAssertEqual(ntfyReq.body, cosReq.body, "ntfy and COS must receive byte-identical envelopes")

        let env = try JSONValue.parse(cosReq.body)
        XCTAssertEqual(env["v"], .int(1))
        XCTAssertEqual(env["kind"], .string("cmd"))
        XCTAssertEqual(env["pin"], .string("9527"))
        XCTAssertEqual(env["ts"], .int(receipt1.ts))
        XCTAssertEqual(env["cmd_id"], .string(receipt1.cmdId))
        XCTAssertEqual(env["body"], body)
    }

    /// 2. ntfy POST and COS PUT execute concurrently rather than sequentially.
    func testDualWriteRunsInParallel() async throws {
        let r = makeRelay()
        final class ParallelGate: @unchecked Sendable {
            private let lock = NSLock()
            private var inFlight = 0
            private var maxConcurrent = 0
            private let sem = DispatchSemaphore(value: 0)

            func enterAndSync() -> Bool {
                lock.lock()
                inFlight += 1
                if inFlight > maxConcurrent { maxConcurrent = inFlight }
                let bothArrived = inFlight >= 2
                lock.unlock()
                if bothArrived {
                    sem.signal()
                    return true
                }
                // Wait up to 2 s for the second channel to enter concurrently; sequential execution times out here.
                let hit = sem.wait(timeout: .now() + .seconds(2)) == .success
                return hit
            }

            var peak: Int {
                lock.lock(); defer { lock.unlock() }; return maxConcurrent
            }
        }

        let gate = ParallelGate()
        r.sendTransport = { _, _, _, _ in
            let overlapped = await Task.detached { gate.enterAndSync() }.value
            if !overlapped { throw AppError("second channel did not start concurrently") }
            return (Data("{}".utf8), 200)
        }

        let receipt = try await r.send(.object(["action": .string("run_now"), "confirmed": .bool(true)]))
        XCTAssertEqual(receipt.channel, "ntfy+cos")
        XCTAssertEqual(gate.peak, 2, "ntfy POST and COS PUT must overlap concurrently")
    }

    /// 3. UserDefaults bucket URL override: `ark-cmd-bucket` > `ark-diag-bucket` > default `ark-diag-1315873325`.
    func testCosBucketOverridePriority() {
        XCTAssertEqual(cmdCosBase, "https://ark-diag-1315873325.cos.ap-shanghai.myqcloud.com")
        XCTAssertEqual(Relay.cmdURL(ts: 1700000000, cmdId: "1700000000123-deadbeef"),
                       "https://ark-diag-1315873325.cos.ap-shanghai.myqcloud.com/cmd/1700000000-1700000000123-deadbeef.json")

        UserDefaults.standard.set("http://127.0.0.1:9/", forKey: "ark-diag-bucket")
        XCTAssertEqual(cmdCosBase, "http://127.0.0.1:9")

        UserDefaults.standard.set("  http://127.0.0.1:19999///  ", forKey: cmdBucketOverrideKey)
        XCTAssertEqual(cmdCosBase, "http://127.0.0.1:19999")
    }

    /// 4. COS fails while ntfy succeeds: online operation is NOT blocked, receipt marks `ntfy-only`, DiagLog records it.
    func testCosFailureDoesNotBlockNtfyAndLogsDiag() async throws {
        DiagLog.shared.clear()
        DiagLog.shared.setEnabled(true)

        let r = makeRelay()
        r.sendTransport = { _, method, _, _ in
            if method == "POST" { return (Data("{}".utf8), 200) }
            return (Data("Forbidden".utf8), 403)
        }

        let receipt = try await r.send(.object(["action": .string("skip_shutdown"), "on": .bool(true)]))
        XCTAssertEqual(receipt.channel, "ntfy-only")
        XCTAssertTrue(receipt.ntfyOK)
        XCTAssertFalse(receipt.cosOK)
        XCTAssertNil(receipt.ntfyError)
        XCTAssertEqual(receipt.cosError, "HTTP 403")
        XCTAssertEqual(receipt.statusText("已派：现在跑一趟"), "已派：现在跑一趟")

        let exported = DiagLog.shared.exportObject(appVersion: "test")
        let events = exported["events"]?.array ?? []
        let hit = events.last { $0["kind"]?.string == "cmd_send" }
        XCTAssertEqual(hit?["cmd_id"]?.string, receipt.cmdId)
        XCTAssertEqual(hit?["cos_key"]?.string, receipt.cosKey)
        XCTAssertEqual(hit?["channel"]?.string, "ntfy-only")
        XCTAssertEqual(hit?["ntfy"]?.string, "ok")
        XCTAssertEqual(hit?["cos"]?.string, "fail")
        XCTAssertEqual(hit?["cos_error"]?.string, "HTTP 403")
    }

    /// 5. ntfy hits 42908 daily quota while COS succeeds: command still succeeds via COS and receipt annotates fallback.
    func testNtfy42908FallsBackToCosAndAnnotatesReceipt() async throws {
        DiagLog.shared.clear()
        DiagLog.shared.setEnabled(true)

        let r = makeRelay()
        r.sendTransport = { _, method, _, _ in
            if method == "POST" {
                let err = Data(#"{"code":42908,"http":429,"error":"limit reached: daily message quota reached"}"#.utf8)
                return (err, 429)
            }
            return (Data(), 200)
        }

        let receipt = try await r.send(.object(["action": .string("run_now"), "confirmed": .bool(true)]))
        XCTAssertEqual(receipt.channel, "cos-only")
        XCTAssertFalse(receipt.ntfyOK)
        XCTAssertTrue(receipt.cosOK)
        XCTAssertTrue(receipt.ntfyError?.contains("429") == true, "got: \(receipt.ntfyError ?? "nil")")
        XCTAssertNil(receipt.cosError)
        XCTAssertEqual(receipt.statusText("已派：现在跑一趟"), "已派：现在跑一趟（经云端补收）")

        let exported = DiagLog.shared.exportObject(appVersion: "test")
        let hit = (exported["events"]?.array ?? []).last { $0["kind"]?.string == "cmd_send" }
        XCTAssertEqual(hit?["channel"]?.string, "cos-only")
        XCTAssertEqual(hit?["ntfy"]?.string, "fail")
        XCTAssertEqual(hit?["cos"]?.string, "ok")
        XCTAssertNotNil(hit?["ntfy_error"]?.string)
    }

    /// 6. COS 409 FileAlreadyExists (or empty 409) with `x-cos-forbid-overwrite: true` counts as landed (idempotent duplicate).
    func testCos409CountsAsSuccess() async throws {
        let r = makeRelay()
        r.sendTransport = { _, method, _, _ in
            if method == "POST" { return (Data(), 503) }
            return (Data(), 409)
        }

        let receipt = try await r.send(.object(["action": .string("run_now"), "confirmed": .bool(true)]))
        XCTAssertEqual(receipt.channel, "cos-only")
        XCTAssertTrue(receipt.cosOK)
        XCTAssertFalse(receipt.ntfyOK)
    }

    /// 7. Both channels fail -> throws (preserving NtfyLimit / URLError classification, or combined HTTP statuses).
    func testBothChannelsFailThrows() async {
        // 7a. Missing config makes zero requests
        let unconfigured = Relay()
        unconfigured.config = nil
        let calls = CallCount()
        unconfigured.sendTransport = { _, _, _, _ in calls.add(); return (Data(), 200) }
        do {
            try await unconfigured.send(.object(["action": .string("run_now"), "confirmed": .bool(true)]))
            XCTFail("expected unconfigured throw")
        } catch {
            XCTAssertEqual(errorMessage(error), "还没设置信箱")
            XCTAssertEqual(calls.value, 0)
        }

        // 7b. ntfy 42908 + COS 500 preserves NtfyLimit(daily: true) so Live.isNetwork stays false
        let r1 = makeRelay()
        r1.sendTransport = { _, method, _, _ in
            if method == "POST" { return (Data(#"{"code":42908}"#.utf8), 429) }
            return (Data(), 500)
        }
        do {
            try await r1.send(.object(["action": .string("run_now"), "confirmed": .bool(true)]))
            XCTFail("expected dual failure throw")
        } catch let limit as NtfyLimit {
            XCTAssertTrue(limit.daily)
            XCTAssertFalse(Live.isNetwork(limit))
            XCTAssertEqual(r1.lastSendReceipt?.channel, "none")
        } catch {
            XCTFail("expected NtfyLimit, got \(error)")
        }

        // 7c. Both offline preserves URLError so Live.isNetwork stays true
        let r2 = makeRelay()
        r2.sendTransport = { _, _, _, _ in throw URLError(.notConnectedToInternet) }
        do {
            try await r2.send(.object(["action": .string("run_now"), "confirmed": .bool(true)]))
            XCTFail("expected offline throw")
        } catch {
            XCTAssertTrue(Live.isNetwork(error))
            XCTAssertEqual(r2.lastSendReceipt?.channel, "none")
        }

        // 7d. Both HTTP errors report both statuses clearly
        let r3 = makeRelay()
        r3.sendTransport = { _, method, _, _ in
            return (Data(), method == "POST" ? 502 : 403)
        }
        do {
            try await r3.send(.object(["action": .string("run_now"), "confirmed": .bool(true)]))
            XCTFail("expected combined HTTP throw")
        } catch {
            let msg = errorMessage(error)
            XCTAssertTrue(msg.contains("502") && msg.contains("403"), "expected both codes in: \(msg)")
        }
    }

    /// 8. Emitted COS commands are never dropped or blocked by a 24h MAX_AGE window.
    func testNo24hMaxAgeDropOnCosCommand() async throws {
        let r = makeRelay()
        r.clockSkewMs = -48 * 3600 * 1000   // 48 h behind local clock (> 24 h)
        let rec = RequestRecorder()
        r.sendTransport = { url, method, headers, body in
            rec.append(CapturedRequest(url: url, method: method, headers: headers, body: body))
            return (Data(), 200)
        }

        let receipt = try await r.send(.object(["action": .string("set_master"), "confirmed": .bool(true)]))
        XCTAssertEqual(receipt.channel, "ntfy+cos")
        XCTAssertEqual(rec.all.count, 2)
    }

    /// 9. Real loopback TCP/HTTP end-to-end test using default `Relay.sendTransport` (`httpFetch` + `URLSession.shared`)
    ///    and UserDefaults `ark-ntfy-base` + `ark-cmd-bucket` overrides (proves real wire method, headers, and body).
    func testRealLoopbackHttpDualWrite() async throws {
        let server = try LocalStubHTTPServer()
        defer { server.stop() }

        let base = "http://127.0.0.1:\(server.port)"
        UserDefaults.standard.set(base, forKey: "ark-ntfy-base")
        UserDefaults.standard.set(base, forKey: cmdBucketOverrideKey)

        let r = makeRelay(topic: "loopback-topic", pin: "2468")
        // Do NOT replace r.sendTransport: exercise real httpFetch -> URLSession.shared over 127.0.0.1!
        let payloadBody: JSONValue = .object(["action": .string("weekly_boss"), "index": .int(3)])

        // Pass 1: both ntfy (200) and COS (200) succeed over real HTTP
        server.setResponse(method: "POST", status: 200, body: "{}")
        server.setResponse(method: "PUT", status: 200, body: "")
        let rc1 = try await r.send(payloadBody)
        XCTAssertEqual(rc1.channel, "ntfy+cos")

        let reqs1 = server.takeRequests()
        XCTAssertEqual(reqs1.count, 2)
        let postReq = try XCTUnwrap(reqs1.first { $0.method == "POST" })
        let putReq = try XCTUnwrap(reqs1.first { $0.method == "PUT" })
        XCTAssertEqual(postReq.path, "/loopback-topic")
        XCTAssertEqual(putReq.path, "/\(rc1.cosKey)")
        XCTAssertEqual(putReq.headers["x-cos-forbid-overwrite"], "true")
        XCTAssertTrue(putReq.headers["content-type"]?.contains("application/json") == true)
        XCTAssertNil(putReq.headers["authorization"])
        XCTAssertEqual(postReq.body, putReq.body)
        let parsed = try JSONValue.parse(putReq.body)
        XCTAssertEqual(parsed["cmd_id"], .string(rc1.cmdId))
        XCTAssertEqual(parsed["pin"], .string("2468"))
        XCTAssertEqual(parsed["body"], payloadBody)

        // Pass 2: ntfy returns 42908 over real HTTP, COS returns 200 -> still succeeds as cos-only
        server.setResponse(method: "POST", status: 429, body: #"{"code":42908,"http":429,"error":"daily limit"}"#)
        server.setResponse(method: "PUT", status: 200, body: "")
        let rc2 = try await r.send(payloadBody)
        XCTAssertEqual(rc2.channel, "cos-only")
        XCTAssertFalse(rc2.ntfyOK)
        XCTAssertTrue(rc2.cosOK)
        XCTAssertNotEqual(rc1.cmdId, rc2.cmdId)
    }

    /// 10. D213 guard: neither Net.swift nor DiagUpload.swift imports encryption or Keychain modules.
    func testD213NoEncryptionOrKeychainInCommandTransport() throws {
        let forbiddenTokens = [
            "import CryptoKit",
            "import CommonCrypto",
            "import Security",
            "Sec" + "Item",
            "AES" + ".GCM",
        ]
        for path in ["Sources/ArkRemote/Logic/Net.swift", "Sources/ArkRemote/Logic/DiagUpload.swift"] {
            let code = try RepoFiles.lines(path).map(RepoFiles.code).joined(separator: "\n")
            for forbidden in forbiddenTokens {
                XCTAssertFalse(code.contains(forbidden), "\(path) violates D213 with \(forbidden)")
            }
        }
    }

    /// 11. M4: NaN / ±Infinity anywhere in a command body is rejected BEFORE network send (never encodes literal "null").
    func testNonFiniteDoubleRejectedBeforeSend() async {
        let cases: [(String, JSONValue)] = [
            ("top-level NaN", .object(["action": .string("set_master"), "value": .double(.nan)])),
            ("top-level +Inf", .object(["action": .string("set_master"), "value": .double(.infinity)])),
            ("top-level -Inf", .object(["action": .string("set_master"), "value": .double(-.infinity)])),
            ("nested array NaN", .object(["action": .string("set_master"), "value": .array([.int(1), .double(.nan)])])),
            ("nested object Inf", .object(["action": .string("set_config"), "value": .object(["k": .double(.infinity)])])),
            ("live-only NaN", .object(["action": .string("refresh"), "extra": .double(.nan)])),
        ]

        for (label, body) in cases {
            let r = makeRelay()
            let calls = CallCount()
            r.sendTransport = { _, _, _, _ in
                calls.add()
                return (Data("{}".utf8), 200)
            }
            do {
                try await r.send(body)
                XCTFail("\(label): expected rejection before send, but send succeeded")
            } catch {
                XCTAssertEqual(calls.value, 0, "\(label): must make zero network calls")
                XCTAssertNil(r.lastSendReceipt, "\(label): must not record a fake receipt")
                let msg = Live.why(error)
                XCTAssertTrue(msg.contains("数值不对"), "\(label): expected plain-Chinese numeric error, got: \(msg)")
                XCTAssertFalse(Live.isNetwork(error), "\(label): invalid value is not a network error")
            }
        }
    }

    /// 12. M5: When COS is slow (3 s delay) and ntfy succeeds immediately, `send(_:)` returns in < 0.5 s without freezing UI.
    func testSlowCosDoesNotFreezeWhenNtfySucceeds() async throws {
        let r = makeRelay(awaitCos: false)
        let cosFinished = CallCount()
        let releaseCos = AsyncSignal()

        r.sendTransport = { _, method, _, _ in
            if method == "POST" { return (Data("{}".utf8), 200) }
            // Simulate a 3-second slow COS upload (can be released in defer after assertions so no task lingers).
            await releaseCos.wait(maxNanoseconds: 3_000_000_000)
            cosFinished.add()
            return (Data(), 200)
        }
        defer { releaseCos.signal() }

        let t0 = nowMs()
        let receipt = try await r.send(.object(["action": .string("run_now"), "confirmed": .bool(true)]))
        let elapsedMs = nowMs() - t0

        XCTAssertLessThan(elapsedMs, 500, "send() froze for \(elapsedMs) ms waiting on slow COS")
        XCTAssertTrue(receipt.ntfyOK)
        XCTAssertFalse(receipt.cosOK)
        XCTAssertTrue(receipt.cosPending)
        XCTAssertEqual(receipt.channel, "ntfy+cos-pending")
        XCTAssertEqual(receipt.statusText("已派：现在跑一趟"), "已派：现在跑一趟")
        XCTAssertEqual(cosFinished.value, 0, "send() should have returned before slow COS completed")
    }

    /// 13. M5: Detached background COS backup still finishes cleanly after `send(_:)` returns and updates `lastSendReceipt`.
    func testDetachedCosBackupCompletesInBackground() async throws {
        DiagLog.shared.clear()
        DiagLog.shared.setEnabled(true)

        let r = makeRelay(awaitCos: false)
        let rec = RequestRecorder()
        let releaseCos = AsyncSignal()

        r.sendTransport = { url, method, headers, body in
            if method == "POST" {
                rec.append(CapturedRequest(url: url, method: method, headers: headers, body: body))
                return (Data("{}".utf8), 200)
            }
            await releaseCos.wait(maxNanoseconds: 3_000_000_000)
            rec.append(CapturedRequest(url: url, method: method, headers: headers, body: body))
            return (Data(), 200)
        }

        let receipt = try await r.send(.object(["action": .string("skip_shutdown"), "on": .bool(true)]))
        XCTAssertTrue(receipt.ntfyOK)
        XCTAssertTrue(receipt.cosPending)
        XCTAssertEqual(rec.all.count, 1, "only ntfy should have finished before releaseCos")

        releaseCos.signal()
        await r.lastCosBackupTask?.value

        XCTAssertEqual(rec.all.count, 2, "detached COS backup must complete in background")
        XCTAssertEqual(r.lastSendReceipt?.cmdId, receipt.cmdId)
        XCTAssertEqual(r.lastSendReceipt?.channel, "ntfy+cos")
        XCTAssertEqual(r.lastSendReceipt?.cosOK, true)
        XCTAssertEqual(r.lastSendReceipt?.cosPending, false)

        let events = DiagLog.shared.exportObject(appVersion: "test")["events"]?.array ?? []
        let bgHit = events.last { $0["kind"]?.string == "cmd_cos_bg" }
        XCTAssertEqual(bgHit?["cmd_id"]?.string, receipt.cmdId)
        XCTAssertEqual(bgHit?["cos"]?.string, "ok")
    }

    /// 14. M5: When ntfy fails (e.g. 42908) under default `awaitCosForTests == false`, `send(_:)` MUST still wait for COS.
    func testNtfyFailureStillAwaitsSlowCosFallback() async throws {
        let r = makeRelay(awaitCos: false)
        r.sendTransport = { _, method, _, _ in
            if method == "POST" {
                return (Data(#"{"code":42908,"http":429}"#.utf8), 429)
            }
            try? await Task.sleep(nanoseconds: 120_000_000)
            return (Data(), 200)
        }

        let receipt = try await r.send(.object(["action": .string("run_now"), "confirmed": .bool(true)]))
        XCTAssertEqual(receipt.channel, "cos-only")
        XCTAssertFalse(receipt.ntfyOK)
        XCTAssertTrue(receipt.cosOK)
        XCTAssertFalse(receipt.cosPending)
        XCTAssertEqual(receipt.statusText("已派：现在跑一趟"), "已派：现在跑一趟（经云端补收）")
    }

    /// 15. H1 App-side: LIVE_ONLY actions (`refresh` / `watch` / `estop`) fail cleanly on ntfy 42908 instead of pretending COS succeeded,
    ///     and skip COS writes entirely; durable actions still fall back to COS with 「（经云端补收）」.
    func testLiveOnlyActionsFailOnNtfy42908AndSkipCos() async throws {
        for action in ["refresh", "watch", "estop"] {
            // 15a. ntfy 42908 + mock COS 200 -> MUST throw NtfyLimit(daily: true) and make ZERO COS PUTs
            let rFail = makeRelay(awaitCos: false)
            let recFail = RequestRecorder()
            rFail.sendTransport = { url, method, headers, body in
                recFail.append(CapturedRequest(url: url, method: method, headers: headers, body: body))
                if method == "POST" {
                    return (Data(#"{"code":42908,"http":429,"error":"daily quota"}"#.utf8), 429)
                }
                return (Data(), 200)
            }
            do {
                try await rFail.send(.object(["action": .string(action), "confirmed": .bool(true)]))
                XCTFail("live-only action \(action) must throw on ntfy 42908 instead of returning fake COS success")
            } catch let limit as NtfyLimit {
                XCTAssertTrue(limit.daily, "\(action): expected daily 42908 NtfyLimit")
                XCTAssertFalse(Live.isNetwork(limit), "\(action): 42908 is quota limit, not offline")
                XCTAssertTrue(Live.why(limit).contains("429"), "\(action): user-facing reason must cite 429")
            } catch {
                XCTFail("\(action): expected NtfyLimit, got \(error)")
            }
            XCTAssertEqual(recFail.all.filter { $0.method == "PUT" }.count, 0, "\(action): must not PUT live-only action to COS")
            XCTAssertEqual(recFail.all.filter { $0.method == "POST" }.count, 1)
            XCTAssertEqual(rFail.lastSendReceipt?.channel, "none")

            // 15b. ntfy 200 OK -> succeeds via ntfy-only with ZERO COS PUTs
            let rOK = makeRelay(awaitCos: false)
            let recOK = RequestRecorder()
            rOK.sendTransport = { url, method, headers, body in
                recOK.append(CapturedRequest(url: url, method: method, headers: headers, body: body))
                return (Data("{}".utf8), 200)
            }
            let okReceipt = try await rOK.send(.object(["action": .string(action)]))
            XCTAssertEqual(okReceipt.channel, "ntfy-only")
            XCTAssertTrue(okReceipt.ntfyOK)
            XCTAssertFalse(okReceipt.cosOK)
            XCTAssertEqual(okReceipt.cosKey, "")
            XCTAssertEqual(recOK.all.filter { $0.method == "PUT" }.count, 0, "\(action): must skip COS PUT")
        }

        // 15c. Contrast: durable action (`set_master`) under identical ntfy 42908 + COS 200 still succeeds via COS fallback
        let rDurable = makeRelay(awaitCos: false)
        rDurable.sendTransport = { _, method, _, _ in
            if method == "POST" { return (Data(#"{"code":42908}"#.utf8), 429) }
            return (Data(), 200)
        }
        let durableReceipt = try await rDurable.send(.object(["action": .string("set_master"), "confirmed": .bool(true)]))
        XCTAssertEqual(durableReceipt.channel, "cos-only")
        XCTAssertEqual(durableReceipt.statusText("已派"), "已派（经云端补收）")
    }

    /// 16. L4: HTTP 409 only counts as COS duplicate success for overwrite-conflict codes (or empty 409), not unrelated 409 errors.
    func testCos409OnlyAcceptsOverwriteConflictCodes() async throws {
        let acceptedBodies = [
            "",
            "<Error><Code>FileAlreadyExists</Code><Message>already exists</Message></Error>",
            "<Error><Code>ObjectAlreadyExists</Code></Error>",
            "<Error><Code>KeyAlreadyExists</Code></Error>",
            "<Error><Code>ForbidOverwrite</Code></Error>",
            #"{"code":"FileAlreadyExists"}"#,
        ]
        for bodyText in acceptedBodies {
            let r = makeRelay()
            r.sendTransport = { _, method, _, _ in
                if method == "POST" { return (Data(), 503) }
                return (Data(bodyText.utf8), 409)
            }
            let rc = try await r.send(.object(["action": .string("run_now"), "confirmed": .bool(true)]))
            XCTAssertEqual(rc.channel, "cos-only", "expected 409 overwrite code accepted: \(bodyText)")
            XCTAssertTrue(rc.cosOK)
        }

        let rejectedBodies = [
            "<Error><Code>PathConflict</Code><Message>conflict</Message></Error>",
            "<Error><Code>OperationAborted</Code><Message>aborted</Message></Error>",
            "<Error><Code>PathConflict</Code><Message>FileAlreadyExists</Message></Error>",
            "Conflict",
            #"{"code":"PathConflict"}"#,
        ]
        for bodyText in rejectedBodies {
            let r = makeRelay()
            r.sendTransport = { _, method, _, _ in
                if method == "POST" { return (Data(), 503) }
                return (Data(bodyText.utf8), 409)
            }
            do {
                try await r.send(.object(["action": .string("run_now"), "confirmed": .bool(true)]))
                XCTFail("unrelated 409 body must NOT count as success: \(bodyText)")
            } catch {
                XCTAssertEqual(r.lastSendReceipt?.channel, "none")
                XCTAssertEqual(r.lastSendReceipt?.cosError, "HTTP 409")
            }
        }
    }

    /// 17. L5: `cmdCosBase` restricts overrides to loopback (`127.0.0.1` / `localhost` / `10.0.2.2`) or valid `https://*.cos.*.myqcloud.com`.
    func testCmdCosBaseRejectsArbitraryNonCosHosts() {
        let defaultURL = "https://ark-diag-1315873325.cos.ap-shanghai.myqcloud.com"

        // Valid overrides
        for (input, expected) in [
            ("http://127.0.0.1:18082/", "http://127.0.0.1:18082"),
            ("http://localhost:9000", "http://localhost:9000"),
            ("https://10.0.2.2:8443/", "https://10.0.2.2:8443"),
            ("https://other-bucket-1250000000.cos.ap-guangzhou.myqcloud.com/", "https://other-bucket-1250000000.cos.ap-guangzhou.myqcloud.com"),
        ] {
            UserDefaults.standard.set(input, forKey: cmdBucketOverrideKey)
            XCTAssertEqual(cmdCosBase, expected, "valid override should be accepted: \(input)")
        }

        // Invalid / non-loopback non-COS overrides must fall back cleanly to default bucket
        let rejected = [
            "https://evil.example.com",
            "http://ark-diag-1315873325.cos.ap-shanghai.myqcloud.com",
            "https://ark-diag-1315873325.cos.ap-shanghai.myqcloud.com.evil.com",
            "https://evil.com/ark-diag-1315873325.cos.ap-shanghai.myqcloud.com",
            "https://user:pass@ark-diag-1315873325.cos.ap-shanghai.myqcloud.com",
            "https://ark-diag-1315873325.cos.ap-shanghai.myqcloud.com:8443",
            "https://ark-diag-1315873325.cos.ap-shanghai.myqcloud.com?foo=bar",
            "https://127.0.0.1.evil.com",
            "file:///tmp/bucket",
        ]
        for bad in rejected {
            UserDefaults.standard.set(bad, forKey: cmdBucketOverrideKey)
            XCTAssertEqual(cmdCosBase, defaultURL, "arbitrary override must be rejected: \(bad)")
        }

        // Even an invalid `ark-diag-bucket` fallback must not leak through `cmdCosBase`
        UserDefaults.standard.removeObject(forKey: cmdBucketOverrideKey)
        UserDefaults.standard.set("https://evil.example.com", forKey: "ark-diag-bucket")
        XCTAssertEqual(cmdCosBase, defaultURL)
    }
}

/// Minimal async one-shot latch for deterministic slow-COS unit tests (avoids blocking cooperative threads).
private final class AsyncSignal: @unchecked Sendable {
    private let lock = NSLock()
    private var signaled = false
    private var nextId = 0
    private var waiters: [Int: CheckedContinuation<Void, Never>] = [:]

    func signal() {
        lock.lock()
        signaled = true
        let list = Array(waiters.values)
        waiters.removeAll()
        lock.unlock()
        for w in list { w.resume() }
    }

    private func cancelWaiter(_ id: Int) {
        lock.lock()
        let w = waiters.removeValue(forKey: id)
        lock.unlock()
        w?.resume()
    }

    func wait(maxNanoseconds: UInt64) async {
        let waiterId: Int = lock.withLock {
            nextId += 1
            return nextId
        }
        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                await withTaskCancellationHandler {
                    await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                        self.lock.lock()
                        if self.signaled || Task.isCancelled {
                            self.lock.unlock()
                            cont.resume()
                        } else {
                            self.waiters[waiterId] = cont
                            self.lock.unlock()
                        }
                    }
                } onCancel: {
                    self.cancelWaiter(waiterId)
                }
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: maxNanoseconds)
            }
            _ = await group.next()
            group.cancelAll()
        }
    }
}

// MARK: - Minimal POSIX loopback HTTP stub for real URLSession verification

private final class LocalStubHTTPServer: @unchecked Sendable {
    struct Request: Sendable {
        let method: String
        let path: String
        let headers: [String: String]
        let body: Data
    }

    private let fd: Int32
    let port: UInt16
    private let lock = NSLock()
    private var closed = false
    private var responses: [String: (status: Int, body: String)] = [:]
    private var requests: [Request] = []
    private let queue = DispatchQueue(label: "ark.test.loopback.http", attributes: .concurrent)

    init() throws {
        let s = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard s >= 0 else { throw AppError("socket failed") }
        var yes: Int32 = 1
        Darwin.setsockopt(s, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let bindRC = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(s, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindRC == 0, Darwin.listen(s, 16) == 0 else {
            Darwin.close(s)
            throw AppError("bind/listen failed")
        }
        var bound = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &bound) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.getsockname(s, $0, &len)
            }
        }
        self.fd = s
        self.port = UInt16(bigEndian: bound.sin_port)
        startAcceptLoop()
    }

    func setResponse(method: String, status: Int, body: String) {
        lock.lock()
        responses[method] = (status, body)
        lock.unlock()
    }

    func takeRequests() -> [Request] {
        lock.lock()
        let out = requests
        requests.removeAll()
        lock.unlock()
        return out
    }

    func stop() {
        lock.lock()
        let wasClosed = closed
        closed = true
        lock.unlock()
        if !wasClosed {
            Darwin.shutdown(fd, SHUT_RDWR)
            Darwin.close(fd)
        }
    }

    private func startAcceptLoop() {
        queue.async { [weak self] in
            while let self {
                var caddr = sockaddr_in()
                var clen = socklen_t(MemoryLayout<sockaddr_in>.size)
                let cfd = withUnsafeMutablePointer(to: &caddr) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        Darwin.accept(self.fd, $0, &clen)
                    }
                }
                if cfd < 0 { break }
                self.queue.async { self.handle(client: cfd) }
            }
        }
    }

    private func handle(client cfd: Int32) {
        defer { Darwin.close(cfd) }
        var buf = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        let sep = Data("\r\n\r\n".utf8)
        var headerEnd: Range<Data.Index>? = nil
        var contentLength = 0

        while true {
            let n = Darwin.recv(cfd, &chunk, chunk.count, 0)
            if n <= 0 { break }
            buf.append(contentsOf: chunk[0..<n])
            if headerEnd == nil, let r = buf.range(of: sep) {
                headerEnd = r
                let headStr = String(decoding: buf[..<r.lowerBound], as: UTF8.self)
                for line in headStr.components(separatedBy: "\r\n").dropFirst() {
                    if let idx = line.firstIndex(of: ":") {
                        let k = line[..<idx].trimmingCharacters(in: .whitespaces).lowercased()
                        if k == "content-length" {
                            contentLength = Int(line[line.index(after: idx)...].trimmingCharacters(in: .whitespaces)) ?? 0
                        }
                    }
                }
            }
            if let r = headerEnd, buf.count - r.upperBound >= contentLength { break }
        }
        guard let r = headerEnd else { return }
        let headLines = String(decoding: buf[..<r.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
        let parts = (headLines.first ?? "").split(separator: " ")
        let method = parts.count > 0 ? String(parts[0]) : ""
        let path = parts.count > 1 ? String(parts[1]) : ""
        var headers: [String: String] = [:]
        for line in headLines.dropFirst() {
            if let idx = line.firstIndex(of: ":") {
                let k = line[..<idx].trimmingCharacters(in: .whitespaces).lowercased()
                let v = line[line.index(after: idx)...].trimmingCharacters(in: .whitespaces)
                headers[k] = v
            }
        }
        let body = Data(buf[r.upperBound..<min(buf.count, r.upperBound + contentLength)])

        lock.lock()
        requests.append(Request(method: method, path: path, headers: headers, body: body))
        let resp = responses[method] ?? (200, "{}")
        lock.unlock()

        let respBytes = Data(resp.body.utf8)
        let reply = "HTTP/1.1 \(resp.status) OK\r\nContent-Type: application/json\r\nContent-Length: \(respBytes.count)\r\nConnection: close\r\n\r\n"
        let wire = Data(reply.utf8) + respBytes
        wire.withUnsafeBytes { ptr in
            if let base = ptr.baseAddress {
                _ = Darwin.send(cfd, base, wire.count, 0)
            }
        }
    }
}
