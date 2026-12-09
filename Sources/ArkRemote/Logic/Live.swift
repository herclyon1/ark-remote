// Ported from maa-automation/web/live.js
//
// ToDesk-style online verdict: ping / _ping, the heartbeat window, startLive, updateLive.
//
// `minAt` means "only accept a state reported after this moment". It must be passed after a save,
// otherwise the state published *before* the change can arrive and the page shows "not changed"
// (2026-08-31: the machine already had the new value, the page still showed the old one).
//
// On/off has one basis: **is the newest state fresh enough**. (2026-09-01, the user: "every time it
// takes ages, and a running machine sometimes shows as off".) An idle machine pushes no state, so the
// page depends on the reply to `refresh`:
//   · a live stream receives the reply — it arrives within a second or two of being pushed;
//   · after 4 s without it, `refresh` is sent once more, so one lost message is not fatal;
//   · at 8 s an ordinary poll is the fallback (in case the stream was cut by the network);
//   · the verdict states its basis (「没应答刷新」) instead of pretending to be certain.
//
// Presence (user 2026-09-02: "like ToDesk: open it and it says online or offline, no manual refresh, no
// polling; manual refresh is the fallback, not the routine"): on open, look once for a heartbeat in the
// last 90 s, and send `watch` — the machine beats at once, then every 30 s for 10 minutes (renewed every
// 8 minutes while in the foreground). A live stream turns the dot on at a heartbeat or state, off at
// once on `bye` (clean shutdown); a hard power cut flips after 90 s without a heartbeat. updateLive's
// timer is a local clock and touches no network. The machine does not beat blindly: ntfy.sh allows
// 250 messages per IP per day.
//
// Not a straight port:
//   · EventSource (SSE) → ntfy's `/json` stream (`NtfyStream`): on iOS / macOS read with URLSession.bytes(for:) and
//     AsyncBytes.lines, on Android with Android's own HTTP stack, a blocking readLine()
//     per stream (NtfyStreamer.kt; FoundationNetworking's data task kept a core busy while idle, 0.5.2 r3);
//     same event fields (event, topic, message, time). Reconnects after 3 s like EventSource. No polling
//     (user 2026-09-02, quoted under Presence above).
//   · setInterval → Task loops started by `start()`; document.hidden → `foreground`, set by the page from
//     scenePhase; `visibilitychange` → `becameVisible()`; navigator.onLine / online / offline →
//     `deviceOnline`, set by the page.
//   · view.js render() is SwiftUI observation; `alive` replaces the 「现在在跑」 card's re-render.
//   · why(err): URLError codes are mapped as well as the browser's message words.
//   · window.__viewReady guard is gone: there is no script load order here.
//   · Since 2026-10-02 a big state is on Tencent COS and the topic only says `state <ts> <bytes>` (Net.swift
//     `cosBase`): read on open (becameVisible), on refresh (pingInner) and on that notice - no timer.
//   · Since 2026-10-03 the heartbeat is on COS too (`state/<hash>.hb.json`, relay phone.py HB_COS_SEC): 10-02 19:19
//     ntfy's 250 a day ran out, every beat after it was refused, and at 23:58 the App read 「关机 · 最后心跳 22:34」
//     while the machine was running. It is read on open / back to the foreground (becameVisible), on refresh
//     (pingInner), and after every `watch` (open, foreground, the 8-minute renewal) at 5, 10 and 15 s until it
//     counts - the relay only rewrites it while someone watches, so the first read after an idle spell is stale. No
//     timer of its own.

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Observation
import SkipFuse   // @Observable types only drive the Android UI with SkipFuse imported

@MainActor @Observable final class Live {
    static let shared = Live()

    /// A state younger than this means the machine is on (ms).
    static let freshMs: Double = 3 * 60 * 1000
    static let justMs: Double = 60 * 1000
    /// The verdict window at the normal pace (one beat every 30 s), ms.
    static let hbFreshMs: Double = 90 * 1000
    static let watchRenewMs: Double = 8 * 60 * 1000
    static let confirmMs: Double = 8 * 1000
    /// After a `watch`, read the COS heartbeat again at these moments (ms after the watch went out), stopping at the
    /// first that counts. First check at 1.5 s picks up the relay's immediate hb.json write (with live script progress).
    static let hbFollowUpMs: [Double] = [1500, 4500, 10000]
    /// 「正在确认」 lasts this long instead of confirmMs while the machine keeps its heartbeat on COS, so the line
    /// goes from that straight to 「开机中」 when the last follow-up read lands, with no 「关机」 in between.
    static let confirmCosMs: Double = 16 * 1000
    /// Did the last read find a heartbeat object on COS (a relay that writes one)?
    @ObservationIgnored var cosHbSeen = false
    static let hbSeenKey = "ark-remote-hb"

    /// Seconds between beats, as the heartbeat message itself reports ("hb 30" / "hb 300"). At the daily
    /// cap the machine slows to one beat in 5 minutes; a fixed 90 s window would then show a false red for
    /// 3.5 of every 5 minutes. The window must not grow blindly either: that slows down its one purpose.
    var hbEvery = 30
    /// ms of the last heartbeat (0 = none / bye).
    var lastHb: Double = 0
    /// ms of the last sign of life (heartbeat, state or bye), for 「关机 · 最后心跳 HH:MM」; kept across restarts.
    var hbSeen: Double = 0
    /// Until this moment (ms) the line reads 「正在确认是否在线…」.
    var pendingUntil: Double = 0
    /// Did the last talk to the outside succeed? Without it the page cannot tell "machine off" from
    /// "I have no network", and in a weak-signal spot shows a flat 「关机」.
    var netOk = true
    /// navigator.onLine; the page sets it from the system's network state.
    var deviceOnline = true {
        didSet {
            guard deviceOnline != oldValue else { return }
            NtfyStream.setOnline(deviceOnline)
            netOk = deviceOnline
            updateLive()
            if deviceOnline { backOnline() }
        }
    }
    /// The current verdict (the 「现在在跑」 card follows it).
    var alive = false
    /// Fast running-script progress delivered via COS hb.json (`run`: {script, name, started, est_sec, eta, procs}).
    var hbRun: JSONValue? = nil
    /// Unix seconds of the COS heartbeat that produced `hbRun` (0 = none yet).
    var hbRunAt = 0
    /// The refresh button's busy state while `ping` runs.
    var busy = false
    /// !document.hidden; the page sets it from scenePhase.
    var foreground = true

    /// Stamina.refresh(false), run alongside `ping` (live.js asks the games at the same time).
    @ObservationIgnored var refreshStamina: (@MainActor () async -> Void)?

    @ObservationIgnored let relay: Relay
    @ObservationIgnored let pending: Pending
    @ObservationIgnored private var liveStream: NtfyStream?
    @ObservationIgnored private var pingLatest: JSONValue?
    /// The live stream's half-arrived chunked states: sid -> (index -> slice) (Relay.joinChunks).
    @ObservationIgnored private var liveChunks: [String: [Int: String]] = [:]
    @ObservationIgnored private var timers: [Task<Void, Never>] = []
    @ObservationIgnored private var askWatchTask: Task<Void, Never>?
    @ObservationIgnored private var cosStateTask: Task<Void, Never>?

    init(relay: Relay = .shared, pending: Pending = .shared) {
        self.relay = relay
        self.pending = pending
        hbSeen = UserDefaults.standard.double(forKey: Self.hbSeenKey)
    }

    func hbWindowMs() -> Double {
        max(Self.hbFreshMs, Double(hbEvery) * 2000 + 30000)
    }

    func sawHb(_ ms: Double) {
        if ms > hbSeen {
            hbSeen = ms
            UserDefaults.standard.set(ms, forKey: Self.hbSeenKey)
        }
    }

    /// 「HH:MM」 of the last sign of life, else of the snapshot, else "". With the day in front when it is not today
    /// (「昨天 22:34」): a bare time read the next morning did not say which day (审查 C2).
    func lastBeat() -> String {
        if hbSeen > 0 { return localClockWithDay(Date(timeIntervalSince1970: hbSeen / 1000)) }
        if let at = relay.snapAt, at != 0 { return localClockWithDay(Date(timeIntervalSince1970: TimeInterval(at))) }
        return ""
    }

    func offline() -> Bool { !deviceOnline || !netOk }

    /// live.js why(err): the browser's English error text means nothing to the user.
    nonisolated static func why(_ error: Error) -> String {
        if let l = error as? NtfyLimit { return l.errorDescription ?? "发得太频繁，被限流了" }
        // an answer that is not the JSON asked for (a 5xx page): DecodingError's text is English (edge audit 7)
        if error is DecodingError { return "对方回的不是能读的数据" }
        if let u = error as? URLError {
            switch u.code {
            case .timedOut, .cancelled: return "等太久没回应"
            case .notConnectedToInternet, .networkConnectionLost, .cannotFindHost, .cannotConnectToHost,
                 .dnsLookupFailed, .internationalRoamingOff, .dataNotAllowed:
                return "网络不通"
            default: break
            }
        }
        let m = errorMessage(error)
        let low = m.lowercased()
        if low.contains("fetch") || low.contains("network") || low.contains("load failed") { return "网络不通" }
        if m.contains("429") { return "发得太频繁，被限流了" }
        if low.contains("abort") || low.contains("timeout") || low.contains("timed out") { return "等太久没回应" }
        return m.isEmpty ? "原因不明" : m
    }

    /// The request ended because its task was cancelled (a page's .task when the page goes away), not by the network.
    nonisolated static func isCancel(_ error: Error) -> Bool {
        error is CancellationError || (error as? URLError)?.code == .cancelled
    }

    /// The failure is this side's network (why() says 「网络不通」 / 「等太久没回应」), not a refusal by ntfy (429, 5xx):
    /// only then is the line 「先看看你这边有没有网」 (edge audit 8, 12).
    nonisolated static func isNetwork(_ error: Error) -> Bool {
        let w = why(error)
        return w == "网络不通" || w == "等太久没回应"
    }

    // MARK: ping

    /// The 刷新 action: ask the machine for a fresh state and give a verdict with its basis.
    func ping(minAt: Int? = nil) async {
        guard let cfg = relay.config, !cfg.topic.isEmpty, !cfg.pin.isEmpty else {
            relay.setStatus("还没设置信箱，先去设置里填", "off", presence: .error)
            return
        }
        // one ping at a time (刷新 tile, pull to refresh, the ping 2 s after a save): two at once each sent `refresh` twice
        // (four states out of ntfy's 250 a day), the later one cleared pingLatest under the first, and the first to end
        // set busy false while the other still ran (edge audit 9). The running one answers this tap too.
        guard !busy else { return }
        // a beating machine keeps its green 「开机中」 (a grey dot on every refresh read as a flash of 「离线」)
        if !alive { relay.setStatus("正在问机器…", "", presence: .unknown) }
        busy = true
        // stamina: asked at the same time as the machine (an action repeated within a minute reuses the last answer)
        let stam: Task<Void, Never>? = refreshStamina.map { f in Task { @MainActor in await f() } }
        await pingInner(minAt: minAt, cfg: cfg)
        if let stam { await stam.value }
        busy = false
    }

    private static func atOf(_ v: JSONValue?) -> Double? { v?["at"]?.strictNumber }

    private func pingInner(minAt: Int?, cfg: RelayConfig) async {
        let floor = Double(minAt ?? 0)
        var best = relay.snap
        pingLatest = nil
        // 并行读取 COS 状态与 COS 心跳（~150ms），拿到更新的状态立刻上屏，不再等到 11 秒超时才 adopt
        async let cosSnapTask = relay.cosState()
        async let cosHbTask: Void = readCosHb(show: false)
        let cosSnap = await cosSnapTask
        await cosHbTask
        if let s = cosSnap, let sAt = Self.atOf(s), best == nil || sAt > (Self.atOf(best) ?? 0) {
            best = s
            if relay.snapAt == nil || sAt > Double(relay.snapAt ?? 0) { relay.adopt(s) }
        }

        // open the stream before sending, so the reply cannot beat the listener
        let es = NtfyStream(topics: cfg.topic, since: "30s") { [weak self] d in
            self?.onPingEvent(d, pin: cfg.pin)
        }
        es.open()
        defer { es.close() }

        do { try await relay.send(.object(["action": .string("refresh")])) } catch {
            // this phone's action failed, not the machine: said under the title (Feedback), the device line keeps the
            // heartbeat's verdict (it read 「发不出去」 with a grey dot over a running machine)
            Feedback.status("刷新没发出去：" + Self.why(error))
            updateLive()
            return
        }

        // 中继收到 refresh 后会立刻把最新在跑脚本与进度写入 COS hb.json（零 ntfy 额度）；1.2 秒后单次快读立见进度
        let quickHb = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            guard !Task.isCancelled else { return }
            await self?.readCosHb(show: false)
        }
        defer { quickHb.cancel() }

        let t0 = RecKit.mono()
        var resent = false, polled = false
        // a cancelled task (pull to refresh left mid-way) gets no sleep: `try?` returned at once and the loop spun on the
        // main actor for the whole 11 s (edge audit 10)
        while RecKit.mono() - t0 < 11000 && !Task.isCancelled {
            do { try await Task.sleep(nanoseconds: 150_000_000) } catch { break }   // still say what is known (below)
            if let s = pingLatest, let sAt = Self.atOf(s), best == nil || sAt > (Self.atOf(best) ?? 0) { best = s }
            if let b = best, let bAt = Self.atOf(b), bAt >= floor, relay.serverNowMs() - bAt * 1000 < Self.freshMs,
               relay.snapAt == nil || bAt > Double(relay.snapAt ?? 0) {
                relay.adopt(b)
                stateIsLife()
                updateLive()
                return
            }
            if !resent && RecKit.mono() - t0 > 4000 {
                resent = true
                let r = relay
                Task { try? await r.send(.object(["action": .string("refresh")])) }
            }
            if !polled && RecKit.mono() - t0 > 8000 {
                polled = true
                if let s = try? await relay.latestState(since: "2h"), let sAt = Self.atOf(s),
                   best == nil || sAt > (Self.atOf(best) ?? 0) {
                    best = s
                }
                // the reply's notice may have been missed by the stream: the object holds the same state
                if let s = await relay.cosState(), let sAt = Self.atOf(s), best == nil || sAt > (Self.atOf(best) ?? 0) {
                    best = s
                }
            }
        }

        // the whole wait passed without a fresh reply: keep the newest state, and let the heartbeat give the verdict (one
        // basis, header). Judged by the state's age, a machine busy past the 11 s read 「关机」 while its beats kept coming
        // and the 现在在跑 card stayed up, until updateLive's next tick turned it back (2026-12-09).
        if let b = best, let bAt = Self.atOf(b), relay.snapAt == nil || bAt > Double(relay.snapAt ?? 0) { relay.adopt(b) }
        if best == nil { _ = try? await relay.latestState(since: "2h") }   // counts pinScan for updateLive's PIN note
        stateIsLife()
        updateLive()
    }

    /// The ping stream's onmessage: keep the newest state whose PIN matches (chunked states are joined).
    private func onPingEvent(_ d: JSONValue, pin: String) {
        if let ev = d["event"]?.string, ev != "message" { tookServerTime(d); return }
        if Relay.isStateNotice(d["message"]?.string) {
            // the reply is on COS: fetch it and keep it like a state that came in the message
            Task { @MainActor [weak self] in
                guard let self, let body = await self.relay.cosState(), let at = Self.atOf(body) else { return }
                if self.pingLatest == nil || at > (Self.atOf(self.pingLatest) ?? 0) { self.pingLatest = body }
            }
            return
        }
        guard let m = Relay.envelope(d), m["kind"]?.string == "state", m["pin"]?.jsString == pin else { return }
        let body: JSONValue?
        if m["gzp"] != nil { body = try? relay.joinChunks(m) } else { body = try? Relay.unwrap(m) }
        guard let body, let at = Self.atOf(body) else { return }
        if pingLatest == nil || at > (Self.atOf(pingLatest) ?? 0) { pingLatest = body }
    }

    // MARK: presence

    /// live.js updateLive(): the status line from the heartbeat verdict. Local clock only.
    func updateLive() {
        guard relay.config != nil else { return }
        let isAlive = lastHb > 0 && (relay.serverNowMs() - lastHb < hbWindowMs())
        if alive != isAlive { alive = isAlive }
        if isAlive {
            // 「 · 」 separates the parts of the device card's grey line: 「开机中 · 刚刚更新」 / 「开机中 · 1 分钟前更新」.
            // Use the freshest proof-of-life timestamp among full state.json (snapAt) and live COS/ntfy heartbeat
            // (lastHb / hbRunAt), so mid-shift opens never display a 40-minute-old state.json age after hb.json just arrived.
            let freshest = max(relay.snapAt ?? 0, safeInt(lastHb / 1000) ?? 0, hbRunAt)
            if freshest > 0 {
                let ageMs = relay.serverNowMs() - Double(freshest) * 1000
                relay.setStatus(ageMs < Self.justMs ? "开机中 · 刚刚更新" : "开机中 · \(ago(freshest))更新", "on", presence: .online)
            } else {
                relay.setStatus("开机中", "on", presence: .online)
            }
        } else if nowMs() < pendingUntil {
            relay.setStatus("正在确认是否在线…", "", presence: .unknown)
        } else if offline() {
            // when we cannot connect, say only that. The machine may be on; the words just cannot get through.
            relay.setStatus(relay.snapAt.map { "连不上 · 先看看你这边有没有网 · 最后状态 \(ago($0))" }
                            ?? "连不上 · 先看看你这边有没有网", "", presence: .unknown)
        } else if relay.snap == nil, let note = relay.pinMismatchNote() {
            // here, not once by whoever read the mailbox: this 5-s tick wrote 「关机」 over that note
            relay.setStatus(note, "off", presence: .error)
        } else if !lastBeat().isEmpty {
            relay.setStatus("关机 · 最后心跳 \(lastBeat())", "off", presence: .machineOff)   // offline wording set by 验收 2026-09-18
        } else {
            relay.setStatus("关机 · 还没有过心跳", "off", presence: .machineOff)
        }
    }

    /// 「我在看」: the machine beats at once on receipt. No answer within 16 s counts as off.
    func askWatch() {
        guard let cfg = relay.config, !cfg.topic.isEmpty, !cfg.pin.isEmpty else { return }
        if !(lastHb > 0 && relay.serverNowMs() - lastHb < hbWindowMs()) {
            pendingUntil = max(pendingUntil, nowMs() + Self.confirmCosMs)
        }
        updateLive()   // show 「正在确认…」 at once, so the old 「关机」 does not hang 5 more seconds
        let r = relay
        askWatchTask?.cancel()
        askWatchTask = Task { [weak self] in
            do {
                try await r.send(.object(["action": .string("watch")]))
                guard !Task.isCancelled else { return }
                self?.netOk = true
                // the relay answers a watch on COS at once (even when ntfy's quota stopped its beats): read it until
                // it counts, at most three times
                let sent = RecKit.mono()
                for at in Self.hbFollowUpMs {
                    guard !Task.isCancelled, let me = self, me.foreground else { break }
                    let left = sent + at - RecKit.mono()
                    if left > 0 {
                        do { try await Task.sleep(nanoseconds: UInt64(left) * 1_000_000) } catch { break }
                    }
                    guard !Task.isCancelled, me.foreground else { break }
                    let before = me.lastHb
                    await me.readCosHb()
                    if !me.cosHbSeen || me.lastHb > before { break }
                }
            } catch {
                guard !Task.isCancelled else { return }
                // a 429 is ntfy's quota, not our network: the verdict stays with the beats (the one on COS goes on)
                if Self.isNetwork(error) { self?.netOk = false }
                self?.updateLive()
            }
        }
    }

    /// On open / back to the foreground: read the heartbeat history once; a beat means on at once.
    func probeHb() async {
        guard let cfg = relay.config else { return }
        do {
            let (data, status) = try await httpFetch("\(ntfyBase)/\(cfg.topic)-hb/json?poll=1&since=90s&_=\(Int(nowMs()))") // one-shot
            // a 429 (ntfy's quota) or a 5xx is ntfy refusing, not this phone's network: the line must not turn to 「连不上 ·
            // 先看看你这边有没有网」 (askWatch tells them apart the same way, isNetwork), nor overwrite COS beats
            guard (200..<300).contains(status) else {
                logger.info("probeHb HTTP \(status)")
                return
            }
            var hb: Double = 0, bye: Double = 0
            for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
                let l = line.trimmingCharacters(in: .whitespaces)
                if l.isEmpty { continue }
                guard let e = try? JSONValue.parse(l), e["event"]?.string == "message" else { continue }
                let t = (e["time"]?.strictNumber ?? 0) * 1000
                if e["message"]?.string == "bye" {
                    bye = max(bye, t)
                } else {
                    hb = max(hb, t)
                    if let n = Self.hbPace(e["message"]) { hbEvery = n }
                }
            }
            // merge, not overwrite: a beat read from COS a moment earlier must survive a quiet ntfy topic
            lastHb = bye >= hb && bye >= lastHb ? 0 : max(lastHb, hb)
            sawHb(max(hb, bye))
            netOk = true
        } catch {
            if !Self.isCancel(error) { netOk = false }
        }
    }

    /// The relay's heartbeat on COS, read once (never on a timer). It counts as a beat only while it is younger than
    /// 2 × cos_every + 30 s (the relay rewrites it every cos_every s while watched), so a machine whose power was cut
    /// does not read as on; once counted, `every` sets the window like "hb N" does. Its `at` always updates
    /// 「最后心跳」. With `show` false the status line is left alone (refresh sets its own).
    func readCosHb(show: Bool = true) async {
        guard let b = await relay.cosHb(), let atS = b["at"]?.strictNumber, atS > 0 else { return }
        cosHbSeen = true
        let at = min(atS * 1000, relay.serverNowMs())   // a machine clock ahead must not keep 「开机中」 past a power cut
        sawHb(at)
        if b["bye"]?.bool == true {
            if at >= lastHb {
                lastHb = 0
                pendingUntil = 0
            }
            if let atI = safeInt(atS), atI >= hbRunAt {
                hbRunAt = atI
                hbRun = nil
            }
        } else {
            let cosEvery = b["cos_every"]?.strictNumber ?? 30
            let isFresh = relay.serverNowMs() - at < cosEvery * 2000 + 30000
            if isFresh && at > lastHb {
                lastHb = at
                if let n = safeInt(b["every"]?.strictNumber), n > 0 { hbEvery = n }
            }
            if isFresh, let atI = safeInt(atS), atI >= hbRunAt {
                hbRunAt = atI
                if let r = b["run"], r["script"]?.truthy == true {
                    hbRun = r
                } else {
                    hbRun = nil
                }
            }
        }
        if show { updateLive() }
    }

    /// A state the machine stored is proof of life too (like a state on the stream), by the same 90-s rule.
    private func stateIsLife() {
        guard let a = relay.snapAt else { return }
        let at = min(Double(a) * 1000, relay.serverNowMs())   // a stamp in the future counts as now (readCosHb)
        if relay.serverNowMs() - at < Self.hbFreshMs && at > lastHb { lastHb = at }
        sawHb(at)
    }

    /// "hb 30" → 30; anything else → nil (keeps the current pace).
    private static func hbPace(_ msg: JSONValue?) -> Int? {
        guard let s = msg?.string else { return nil }
        let parts = s.split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count == 2, parts[0] == "hb", let n = Int(parts[1]), n != 0 else { return nil }
        return n
    }

    /// live.js startLive(): one stream on the state topic and the heartbeat topic.
    func startLive() {
        liveStream?.close()
        liveStream = nil
        guard let cfg = relay.config else { return }
        let s = NtfyStream(topics: "\(cfg.topic),\(cfg.topic)-hb", since: "30s") { [weak self] d in
            self?.onLiveEvent(d, cfg: cfg)
        }
        liveStream = s
        s.open()
    }

    func stopLive() {
        liveStream?.close()
        liveStream = nil
    }

    /// ntfy stamps an open / keepalive event with its own now: the clock the stamps are judged against (Relay.clockSkewMs).
    private func tookServerTime(_ d: JSONValue) {
        guard let ev = d["event"]?.string, ev == "open" || ev == "keepalive", let t = d["time"]?.strictNumber, t > 0 else { return }
        relay.clockSkewMs = t * 1000 - nowMs()
    }

    private func onLiveEvent(_ d: JSONValue, cfg: RelayConfig) {
        if let ev = d["event"]?.string, ev != "message" { tookServerTime(d); return }
        let t = (d["time"]?.strictNumber ?? 0) * 1000
        if d["topic"]?.string == cfg.topic + "-hb" {
            sawHb(t)
            // by time, not by arrival (edge audit 25): an older beat must not undo a later bye, nor a bye an older beat
            // (probeHb and readCosHb merge the same way)
            if d["message"]?.string == "bye" {
                if t >= lastHb {
                    lastHb = 0
                    pendingUntil = 0
                    hbRun = nil
                }
            } else {
                lastHb = max(lastHb, t)
                if let n = Self.hbPace(d["message"]) { hbEvery = n }
                // 事件驱动：收到机器心跳且当前有脚本在跑（或 COS hb.json 尚未覆盖快照里的在跑列表）时，顺手拉一次 COS hb.json 自动刷新最新步骤与进度（零轮询、零额外配额）
                let snapBusy = hbRunAt < (relay.snapAt ?? 0) && !(relay.snap?["run"]?["在跑的"]?.array ?? []).isEmpty
                if foreground && (hbRun != nil || snapBusy) {
                    Task { @MainActor [weak self] in
                        await self?.readCosHb(show: false)
                    }
                }
            }
            updateLive()
            return
        }
        if Relay.isStateNotice(d["message"]?.string) {
            // a new state is on COS; the notice is proof of life like a state
            lastHb = max(lastHb, t)
            sawHb(t)
            updateLive()
            Task { @MainActor [weak self] in
                guard let self else { return }
                await self.relay.readCosState()
                self.updateLive()
            }
            return
        }
        guard let text = d["message"]?.string, let m = try? JSONValue.parse(text) else { return }
        if let qc = Relay.parseCmdEnvelope(d, pin: cfg.pin) {
            relay.noteQueuedCmd(qc)
            return
        }
        guard m["kind"]?.string == "state", m["pin"]?.jsString == cfg.pin else { return }
        // a state too big for one message comes as gzp slices (phone.py:93-112 pack_chunks: same sid, own i of n), as
        // the ping stream and latestState already join them; only a complete set is adopted. Before, every slice failed
        // unwrap and a chunked state waited for a pull or a tab switch (test pass 1, 问题 8)
        let body: JSONValue?
        if m["gzp"] != nil {
            // a set that never completes (a slice lost) must not pile up: keep the newest few sids
            if liveChunks[m["sid"]?.jsString ?? ""] == nil && liveChunks.count >= 4 { liveChunks.removeAll() }
            body = try? Relay.joinChunks(m, box: &liveChunks)
            if body == nil {
                // a slice is the machine talking: proof of life like a state
                lastHb = max(lastHb, t)
                sawHb(t)
                updateLive()
                return
            }
        } else {
            body = try? Relay.unwrap(m)
        }
        guard let body else { return }
        relay.adopt(body)
        lastHb = max(lastHb, t)   // a state is proof of life too
        sawHb(t)
        updateLive()
    }

    /// The network came back: after a spell off (a subway ride) longer than the machine's 10-minute watch lease it beats
    /// no more, and the line read 「关机」 until the 8-minute renewal (edge audit 5). Ask at once, and read the beat on COS.
    private func backOnline() {
        guard foreground, relay.config != nil else { return }
        startLive()
        askWatch()
        Task { [weak self] in await self?.readCosHb() }
    }

    /// Another mailbox was taken (a pasted / opened 免输入链接, AppShell): what was shown and waited for belongs to the old
    /// machine. Its state is no longer newer-than-checked against (Relay.adopt), its sent changes no longer wait for
    /// a receipt, and its last beat is not this machine's (edge audit 6).
    func mailboxChanged() {
        relay.snap = nil
        relay.queuedCmds = []
        relay.saveCache()
        relay.pinScan = PinScan()
        relay.cosPinBad = false
        pending.clearAll()
        LastGoodStore.clearAll()
        lastHb = 0
        hbSeen = 0
        hbRun = nil
        hbRunAt = 0
        cosHbSeen = false
        UserDefaults.standard.removeObject(forKey: Self.hbSeenKey)
    }

    /// live.js visibilitychange handler (also the boot sequence): stream, heartbeat history, watch.
    /// Checks `foreground` before and after each wait: the call is queued (AppGlue.enterForeground), and a quick switch
    /// away ran enterBackground's stop() first, so this reopened the stream and sent `watch` in the background, where
    /// Android keeps the process and the machine kept beating into ntfy's daily quota (edge audit 20).
    func becameVisible() async {
        guard relay.config != nil, foreground else { return }
        // Immediately enter 「正在确认是否在线…」 and kick off `watch` in parallel with initial probes so opening
        // mid-shift never flashes 「关机」 before the machine answers `watch`.
        if !(lastHb > 0 && relay.serverNowMs() - lastHb < hbWindowMs()) {
            pendingUntil = max(pendingUntil, nowMs() + Self.confirmCosMs)
        }
        startLive()
        askWatch()
        // the newest state the machine stored and the mailbox, once per open (no timer), then the stamina with the 森空岛
        // session that state hands over (an older one answered 401). The mailbox holds the commands sent elsewhere while
        // the machine was off (Relay.queuedCmds): read only on the 状态 tab's first draw, a return from the background
        // still showed the shift as running after a skip sent from the Mac (2026-12-06 22:09).
        let r = relay, stamina = refreshStamina
        cosStateTask?.cancel()
        cosStateTask = Task { @MainActor [weak self] in
            var got = await r.readCosState()
            do { got = r.adopt(try await r.latestState()) || got } catch {
                if Self.isCancel(error) { return }
                if Self.isNetwork(error) { self?.netOk = false }
            }
            guard !Task.isCancelled, let self, self.foreground else { return }
            if got { self.stateIsLife() }
            self.updateLive()
            await stamina?()
        }
        // 并行读取 COS 最新状态、ntfy 心跳与 COS 心跳（含当前在跑脚本进度），首屏秒出在线与进度
        async let hbProbeTask: Void = probeHb()
        async let cosHbTask: Void = readCosHb(show: true)
        await hbProbeTask
        await cosHbTask
        guard foreground else { stopLive(); return }
        updateLive()
    }

    /// setInterval(updateLive, 5000) and the 8-minute watch renewal while in the foreground.
    func start() {
        guard timers.isEmpty else { return }
        timers.append(Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                self?.updateLive()
            }
        })
        timers.append(Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(Self.watchRenewMs) * 1_000_000)
                if let self, self.foreground { self.askWatch() }
            }
        })
    }

    func stop() {
        for t in timers { t.cancel() }
        timers = []
        askWatchTask?.cancel()
        askWatchTask = nil
        cosStateTask?.cancel()
        cosStateTask = nil
        stopLive()
        // what shows on the return, before becameVisible has asked: the old verdict drew 「关机」 over a machine that came on
        // meanwhile for the first frames back (2026-12-07 10:29, 「离线状态短暂过后」)
        if !alive { relay.setStatus("正在确认是否在线…", "", presence: .unknown) }
    }
}

/// An ntfy subscription read as a stream: `GET /<topics>/json?since=…` keeps the connection open and writes
/// one JSON event per line (ntfy sends an `open` event at once and a `keepalive` every 45 s). Events are
/// delivered on the main actor. Reconnects 3 s after a drop until closed, from the last message id seen.
///
/// No polling fallback, like live.js (user 2026-09-02, see the file header).
#if os(Android)
/// Read by Android's own HTTP stack (NtfyStreamer.kt): a thread per stream blocks in readLine() on the socket, so an idle
/// open stream costs no CPU. The FoundationNetworking data task used here before 0.5.2 (swift-corelibs-foundation has no
/// URLSession.AsyncBytes, so a URLSessionDataDelegate cut the lines) kept libdispatch's threads waking each other while
/// the stream sat idle: 23-32 % of a core on the emulator with a mailbox set, ~0 without (0.5.2 r3 idle-cpu, r4).
/// Each read has a generation number; its lines and its end come back through ArkRemoteAppDelegate with it, so a read
/// that was closed or replaced can neither deliver nor reopen.
final class NtfyStream: @unchecked Sendable {
    /// The Kotlin entry points (ArkRemoteAppDelegate.registerStreamer at startup).
    struct Hooks {
        let open: (Int, String) -> Void
        let close: (Int) -> Void
    }
    nonisolated(unsafe) static var hooks: Hooks?
    /// Streams with a read open on the Kotlin side, by generation, until that read has ended.
    nonisolated(unsafe) private static var reads: [Int: NtfyStream] = [:]
    nonisolated(unsafe) private static var lastGen = 0
    nonisolated(unsafe) private static var networkOnline = true
    private static let readsLock = NSLock()

    static func setOnline(_ online: Bool) {
        readsLock.lock()
        networkOnline = online
        readsLock.unlock()
    }

    private static var isNetworkOnline: Bool {
        readsLock.lock()
        defer { readsLock.unlock() }
        return networkOnline
    }

    private let topics: String
    private let since: String
    private let onEvent: @MainActor (JSONValue) -> Void
    private let lock = NSLock()
    private var gen: Int?
    private var closed = false
    private var lastId: String?
    private var retryDelaySec: Double = 3
    /// Events not yet handed to the main actor, and whether a drain is under way: one drain at a time hands them over
    /// in the order they came (edge audit 25).
    private var queue: [JSONValue] = []
    private var draining = false

    init(topics: String, since: String, onEvent: @escaping @MainActor (JSONValue) -> Void) {
        self.topics = topics
        self.since = since
        self.onEvent = onEvent
    }

    func open() {
        guard let hooks = Self.hooks else {
            DiagLog.shared.record("stream", ["state": "dropped", "error": "no stream reader"])
            return
        }
        guard Self.isNetworkOnline else { return }
        lock.lock()
        guard !closed, gen == nil else { lock.unlock(); return }
        let url = "\(ntfyBase)/\(topics)/json?since=\(lastId ?? since)"
        Self.readsLock.lock()
        Self.lastGen += 1
        let g = Self.lastGen
        Self.reads[g] = self
        Self.readsLock.unlock()
        gen = g
        lock.unlock()
        DiagLog.shared.record("stream", ["state": "connecting"])
        hooks.open(g, url)
    }

    func close() {
        lock.lock()
        closed = true
        let g = gen
        gen = nil
        queue = []
        lock.unlock()
        if let g { Self.hooks?.close(g) }
    }

    /// ArkRemoteAppDelegate.onStreamLine, on the read's thread.
    static func line(gen: Int, line: String) {
        readsLock.lock()
        let found = reads[gen]
        readsLock.unlock()
        guard let s = found, let e = try? JSONValue.parse(Data(line.utf8)) else { return }
        s.take(e, gen: gen)
    }

    /// ArkRemoteAppDelegate.onStreamEnd, on the read's thread: reconnect with exponential backoff (3→6→12→24→60 s),
    /// pausing when offline (Live.backOnline reopens immediately when connectivity returns).
    static func ended(gen: Int, error: String) {
        readsLock.lock()
        let found = reads.removeValue(forKey: gen)
        readsLock.unlock()
        guard let s = found else { return }
        s.lock.lock()
        let reconnect = !s.closed && s.gen == gen
        if s.gen == gen { s.gen = nil }
        let delay = s.retryDelaySec
        if reconnect { s.retryDelaySec = min(60, max(3, delay * 2)) }
        s.lock.unlock()
        DiagLog.shared.record("stream", ["state": reconnect ? "dropped" : "closed", "error": error == "closed" ? "" : error])
        guard reconnect, Self.isNetworkOnline else { return }
        DispatchQueue.global().asyncAfter(deadline: .now() + delay) { [weak s] in s?.open() }
    }

    private func take(_ e: JSONValue, gen g: Int) {
        lock.lock()
        guard !closed, gen == g else { lock.unlock(); return }
        if let id = e["id"]?.string { lastId = id }
        if e["event"]?.string == "open" { retryDelaySec = 3 }
        queue.append(e)
        let start = !draining
        draining = true
        lock.unlock()
        if e["event"]?.string == "open" { DiagLog.shared.record("stream", ["state": "open"]) }
        if start { Task { @MainActor in self.drain() } }
    }

    @MainActor private func drain() {
        while true {
            lock.lock()
            guard !closed, !queue.isEmpty else {
                queue = []
                draining = false
                lock.unlock()
                return
            }
            let e = queue.removeFirst()
            lock.unlock()
            onEvent(e)
        }
    }
}
#else
/// Read with Foundation's URLSession.bytes(for:) and AsyncBytes.lines
/// (https://developer.apple.com/documentation/foundation/urlsession/asyncbytes): one Task reads, reconnects and
/// hands each event to the main actor in order; close() cancels it, which cancels the request.
final class NtfyStream: @unchecked Sendable {
    nonisolated(unsafe) private static var networkOnline = true
    private static let onlineLock = NSLock()

    static func setOnline(_ online: Bool) {
        onlineLock.lock()
        networkOnline = online
        onlineLock.unlock()
    }

    private static var isNetworkOnline: Bool {
        onlineLock.lock()
        defer { onlineLock.unlock() }
        return networkOnline
    }

    private let topics: String
    private let since: String
    private let onEvent: @MainActor (JSONValue) -> Void
    private let lock = NSLock()
    private var reader: Task<Void, Never>?
    private var closed = false
    private var lastId: String?

    init(topics: String, since: String, onEvent: @escaping @MainActor (JSONValue) -> Void) {
        self.topics = topics
        self.since = since
        self.onEvent = onEvent
    }

    func open() {
        lock.lock()
        defer { lock.unlock() }
        guard !closed, reader == nil else { return }
        reader = Task { [self] in await read() }
    }

    func close() {
        lock.lock()
        closed = true
        let r = reader
        reader = nil
        lock.unlock()
        r?.cancel()
    }

    private var isClosed: Bool { lock.withLock { closed } }

    private func read() async {
        var backoffSec: Double = 3
        while !isClosed {
            guard Self.isNetworkOnline else { return }
            guard let url = URL(string: "\(ntfyBase)/\(topics)/json?since=\(lock.withLock { lastId } ?? since)") else { return }
            var req = URLRequest(url: url)
            req.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
            req.timeoutInterval = 24 * 3600
            let session = URLSession(configuration: .default)
            DiagLog.shared.record("stream", ["state": "connecting"])
            var failure: Error?
            do {
                let (bytes, resp) = try await session.bytes(for: req)
                let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
                guard (200..<300).contains(status) else { throw AppError("HTTP \(status)") }
                for try await line in bytes.lines {
                    guard let e = try? JSONValue.parse(Data(line.utf8)) else { continue }
                    if let id = e["id"]?.string { lock.withLock { lastId = id } }
                    if e["event"]?.string == "open" {
                        backoffSec = 3
                        DiagLog.shared.record("stream", ["state": "open"])
                    }
                    if isClosed { break }
                    let f = onEvent
                    await MainActor.run { f(e) }   // one at a time, so events are handled in the order they came
                }
            } catch {
                failure = error
            }
            session.invalidateAndCancel()
            let reconnect = !isClosed
            DiagLog.shared.record("stream", ["state": reconnect ? "dropped" : "closed", "error": failure.map { DiagLog.redact(errorMessage($0)) } ?? ""])
            guard reconnect, Self.isNetworkOnline else { return }
            let delayNs = UInt64(backoffSec * 1_000_000_000)
            backoffSec = min(60, backoffSec * 2)
            do { try await Task.sleep(nanoseconds: delayNs) } catch { return }
        }
    }
}
#endif
