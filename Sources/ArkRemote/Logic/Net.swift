// Ported from maa-automation/web/net.js
//
// Mailbox protocol: send / readMessages / envelope / joinChunks / unwrap / latestState.
// The page globals that net.js reads from view.js (NTFY, cfg, snap, save_cache) live here too,
// on `Relay`, because this is the lowest layer of the logic. Rendering is left to SwiftUI
// observation, so view.js's render() has no counterpart.
//
// Not a straight port: the browser's DecompressionStream("gzip") → `Gzip.inflate` below, the system zlib on every
// platform (the iOS / macOS SDKs and the Android Swift SDK each ship a `zlib` module that links libz).

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Observation
#if !SKIP   // a C module: kept out of the Kotlin skipstone generates for this file (Kotlin has no `zlib`)
import zlib
#endif
import SkipFuse   // @Observable types only drive the Android UI with SkipFuse imported (skipstone warning)

/// view.js: `const NTFY = "https://ntfy.sh"`.
let ntfyDefaultBase = "https://ntfy.sh"

/// A server the replay test (scripts/replay/run.py) runs on this Mac, named in UserDefaults `key`. Only this machine's
/// loopback or the Android emulator's alias of the host (10.0.2.2) is taken, so such a key can never send anything
/// anywhere else; nil when the key is unset or names any other host. Nothing in the app writes these keys.
func loopbackOverride(_ key: String) -> String? {
    var v = (UserDefaults.standard.string(forKey: key) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    while v.hasSuffix("/") { v.removeLast() }
    guard !v.isEmpty, let u = URL(string: v), u.scheme == "http" || u.scheme == "https",
          ["127.0.0.1", "localhost", "10.0.2.2"].contains(u.host ?? "") else { return nil }
    return v
}

/// The mailbox server: ntfy.sh, unless the replay test has pointed "ark-ntfy-base" at its local ntfy server
/// (scripts/replay/ntfy_local.py).
var ntfyBase: String { loopbackOverride("ark-ntfy-base") ?? ntfyDefaultBase }

/// The Tencent COS bucket the machine stores its whole state in (maa-automation relay/ark_relay/phone.py
/// `state_cos`, COS_BUCKET / COS_REGION of the machine's .env). Since 2026-10-02 (the user, 22:22) a big state
/// is no longer cut into ntfy pieces: the relay PUTs the envelope there, public-read, and posts only
/// `state <ts> <bytes>` on the topic.
let cosBase = "https://ark-evidence-1315873325.cos.ap-shanghai.myqcloud.com"

/// UserDefaults key to override the anonymous write-only COS bucket URL for `cmd/*` durable commands (unit / replay tests).
/// Accepts only loopback (`127.0.0.1`, `localhost`, `10.0.2.2`) or official Tencent COS HTTPS endpoints
/// (`<bucket>.cos.<region>.myqcloud.com`); unset or invalid values fall back to `DiagUpload.bucket` / `DiagUpload.defaultBucket`.
let cmdBucketOverrideKey = "ark-cmd-bucket"

/// Validates a COS bucket override URL so arbitrary third-party hosts can never be injected via UserDefaults.
/// Allows loopback test servers over http/https (`127.0.0.1`, `localhost`, `10.0.2.2`) or HTTPS Tencent COS endpoints
/// matching `<bucket>.cos.<region>.myqcloud.com` (no embedded userinfo, path, query, fragment, or custom port).
func validatedCosBucketURL(_ raw: String?) -> String? {
    var v = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    while v.hasSuffix("/") { v.removeLast() }
    guard !v.isEmpty,
          let c = URLComponents(string: v),
          let scheme = c.scheme?.lowercased(),
          let host = c.host?.lowercased(),
          !host.isEmpty,
          c.user == nil, c.password == nil,
          c.query == nil, c.fragment == nil,
          c.path.isEmpty else { return nil }
    if ["127.0.0.1", "localhost", "10.0.2.2"].contains(host) {
        return (scheme == "http" || scheme == "https") ? v : nil
    }
    guard scheme == "https", c.port == nil else { return nil }
    let labels = host.split(separator: ".", omittingEmptySubsequences: false)
    guard labels.count == 5,
          !labels[0].isEmpty,
          labels[1] == "cos",
          !labels[2].isEmpty,
          labels[3] == "myqcloud",
          labels[4] == "com" else { return nil }
    let allowedLabel = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789-")
    guard labels[0].unicodeScalars.allSatisfy({ allowedLabel.contains($0) }),
          labels[2].unicodeScalars.allSatisfy({ allowedLabel.contains($0) }),
          !labels[0].hasPrefix("-"), !labels[0].hasSuffix("-"),
          !labels[2].hasPrefix("-"), !labels[2].hasSuffix("-") else { return nil }
    return v
}

/// The Tencent COS bucket URL (without trailing slash) for anonymous write-only `cmd/*` command persistence
/// (`ark-diag-1315873325`, ap-shanghai, zero keys, `x-cos-forbid-overwrite: true`).
var cmdCosBase: String {
    if let v = validatedCosBucketURL(UserDefaults.standard.string(forKey: cmdBucketOverrideKey)) { return v }
    if let v = validatedCosBucketURL(DiagUpload.bucket) { return v }
    return DiagUpload.defaultBucket
}

/// net.js `now()`: whole seconds since the epoch.
func nowSec() -> Int { Int(Date().timeIntervalSince1970) }
/// JS `Date.now()`: milliseconds since the epoch.
func nowMs() -> Double { (Date().timeIntervalSince1970 * 1000).rounded(.down) }

// MARK: - JSON value

/// A JSON value. The relay's snapshot is a free-form object read by deep paths
/// (`snap.master[game].values[path]`), so it stays untyped; this enum keeps it Sendable and Codable.
enum JSONValue: Codable, Sendable, Equatable {
    case null
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null; return }
        if let b = try? c.decode(Bool.self) { self = .bool(b); return }
        if let i = try? c.decode(Int.self) { self = .int(i); return }
        if let d = try? c.decode(Double.self) { self = .double(d); return }
        if let s = try? c.decode(String.self) { self = .string(s); return }
        if let a = try? c.decode([JSONValue].self) { self = .array(a); return }
        self = .object(try c.decode([String: JSONValue].self))
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let b): try c.encode(b)
        case .int(let i): try c.encode(i)
        case .double(let d): try c.encode(d)
        case .string(let s): try c.encode(s)
        case .array(let a): try c.encode(a)
        case .object(let o): try c.encode(o)
        }
    }

    static func parse(_ data: Data) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: data)
    }
    static func parse(_ text: String) throws -> JSONValue {
        try parse(Data(text.utf8))
    }
    /// Returns true if any `Double` anywhere in this JSON tree is non-finite (`NaN`, `+inf`, `-inf`).
    var hasNonFiniteNumber: Bool {
        switch self {
        case .double(let d): return !d.isFinite
        case .array(let a): return a.contains(where: { $0.hasNonFiniteNumber })
        case .object(let o): return o.values.contains(where: { $0.hasNonFiniteNumber })
        default: return false
        }
    }

    /// Strict JSON encoding for outgoing wire commands: rejects non-finite numbers (`NaN` / `±Inf`) with a
    /// plain-Chinese `AppError` BEFORE sending instead of silently falling back to literal `"null"`.
    func encodedStrictly() throws -> Data {
        if hasNonFiniteNumber {
            throw AppError("数值不对（含无效数字或无穷大），没发出去")
        }
        do {
            return try JSONEncoder().encode(self)
        } catch {
            throw AppError("指令内容编不成有效数据，没发出去")
        }
    }

    func encoded() -> Data {
        (try? JSONEncoder().encode(self)) ?? Data("null".utf8)
    }
    func encodedString() -> String {
        String(decoding: encoded(), as: UTF8.self)
    }

    subscript(key: String) -> JSONValue? {
        if case .object(let o) = self { return o[key] }
        return nil
    }
    subscript(index: Int) -> JSONValue? {
        if case .array(let a) = self, index >= 0, index < a.count { return a[index] }
        return nil
    }

    var object: [String: JSONValue]? { if case .object(let o) = self { return o }; return nil }
    var array: [JSONValue]? { if case .array(let a) = self { return a }; return nil }
    var string: String? { if case .string(let s) = self { return s }; return nil }
    var bool: Bool? { if case .bool(let b) = self { return b }; return nil }
    var isNull: Bool { if case .null = self { return true }; return false }

    /// JS `Number(x)`: numbers as is, numeric strings parsed, booleans 0/1, null 0; nil for NaN.
    var number: Double? {
        switch self {
        case .int(let i): return Double(i)
        case .double(let d): return d.isNaN ? nil : d
        case .bool(let b): return b ? 1 : 0
        case .null: return 0
        case .string(let s):
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
            if t.isEmpty { return 0 }
            return Double(t)
        default: return nil
        }
    }
    /// Strict numeric value: only real JSON numbers or non-empty numeric strings (never turns `.null`, `.bool`, or `""` into 0).
    var strictNumber: Double? {
        switch self {
        case .int(let i): return Double(i)
        case .double(let d): return d.isFinite ? d : nil
        case .string(let s):
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !t.isEmpty, let d = Double(t), d.isFinite else { return nil }
            return d
        default: return nil
        }
    }
    /// JS truthiness.
    var truthy: Bool {
        switch self {
        case .null: return false
        case .bool(let b): return b
        case .int(let i): return i != 0
        case .double(let d): return d != 0 && !d.isNaN
        case .string(let s): return !s.isEmpty
        case .array, .object: return true
        }
    }
    /// Safe display/comparison string: JSON `null`, objects, and non-finite numbers become `""` instead of literal `"null"` / `"[object Object]"` / `"NaN"`.
    var jsString: String {
        switch self {
        case .null: return ""
        case .bool(let b): return b ? "true" : "false"
        case .int(let i): return String(i)
        case .double(let d): return jsNumberString(d)
        case .string(let s): return s
        case .array(let a): return a.map { $0.isNull ? "" : $0.jsString }.joined(separator: ",")
        case .object: return ""
        }
    }
}

/// JS number → string for the values the relay sends (integers print without ".0"; non-finite numbers become `""`).
func jsNumberString(_ d: Double) -> String {
    if !d.isFinite { return "" }
    if d == d.rounded(), abs(d) < 1e15 { return String(Int(d)) }
    return String(d)
}

/// `Int(d)` traps on a value that is infinite or outside Int's range; a number from the machine, COS or a game's API
/// that big is no usable number, so it reads as missing (edge audit 18: an `at` of 1e20 ended the app).
func safeInt(_ d: Double?) -> Int? {
    guard let d, d.isFinite, d >= Double(Int.min), d < Double(Int.max) else { return nil }
    return Int(d)
}

/// Two-digit zero pad, `String(x).padStart(2, "0")`.
func pad2(_ x: Int) -> String { x < 10 ? "0\(x)" : String(x) }

/// `new Date(ms).toTimeString().slice(0, 5)`: local "HH:MM".
func clockHHMM(ms: Double) -> String {
    let d = Date(timeIntervalSince1970: ms / 1000)
    let c = Calendar.current.dateComponents([.hour, .minute], from: d)
    return "\(pad2(c.hour ?? 0)):\(pad2(c.minute ?? 0))"
}

/// view.js `ago(ts)` (seconds), used by the status lines in live.js.
func ago(_ ts: Int) -> String {
    let s = max(0, nowSec() - ts)
    if s < 60 { return "\(s) 秒前" }
    if s < 3600 { return "\(s / 60) 分钟前" }
    if s < 86400 { return "\(s / 3600) 小时 \(s % 3600 / 60) 分前" }
    return "\(s / 86400) 天前"
}

/// `encodeURIComponent`.
func encodeURIComponent(_ s: String) -> String {
    var allowed = CharacterSet.alphanumerics
    allowed.insert(charactersIn: "-_.!~*'()")
    // CharacterSet.alphanumerics includes non-ASCII letters; restrict to ASCII as JS does.
    var out = ""
    for scalar in s.unicodeScalars {
        if scalar.isASCII, allowed.contains(scalar) {
            out.unicodeScalars.append(scalar)
        } else {
            for b in String(scalar).utf8 {
                let hex = Array("0123456789ABCDEF")
                out += "%" + String(hex[Int(b >> 4)]) + String(hex[Int(b & 15)])
            }
        }
    }
    return out
}

// MARK: - Errors

/// An error whose message is shown to the user as is (the JS `new Error("…")`).
struct AppError: LocalizedError, Sendable {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// The `e.message` of a thrown error.
func errorMessage(_ error: Error) -> String {
    if let e = error as? AppError { return e.message }
    if let e = error as? NtfyLimit { return e.errorDescription ?? "" }
    if let e = error as? URLError { return "URLError \(e.code.rawValue): \(e.localizedDescription)" }
    return error.localizedDescription
}

/// ntfy refused a send with 429. Its body says which limit (maa-automation relay/ark_relay/phone.py _ntfy_code, ntfy
/// server/errors.go): 42901 the request burst, back in seconds; 42908 the day's messages per IP, back at UTC midnight
/// ("every day at midnight (UTC)", docs.ntfy.sh/config visitor-message-daily-limit). 「歇几秒再点」 was wrong for the
/// second, the one usually hit (edge audit 26); and a limit is not a lost network (edge audit 12).
struct NtfyLimit: LocalizedError, Sendable {
    let daily: Bool
    let cosReason: String?
    init(daily: Bool, cosReason: String? = nil) {
        self.daily = daily
        self.cosReason = cosReason
    }
    var errorDescription: String? {
        let base: String
        if daily {
            let next = (nowSec() / 86400 + 1) * 86400   // the next UTC midnight, said on this phone's clock
            base = "今天信箱的发送额度用完了，\(clockHHMM(ms: Double(next) * 1000)) 恢复（429）"
        } else {
            base = "太频繁了，歇几秒再点（429）"
        }
        if let cosReason, !cosReason.isEmpty {
            return "\(base)；COS \(cosReason)"
        }
        return base
    }
}

// MARK: - HTTP

/// `fetch(url, {cache: "no-store", ...})` with the basic `URLSession.data(for:)` call only.
func httpFetch(_ urlString: String, method: String = "GET", headers: [String: String] = [:], body: Data? = nil,
               noStore: Bool = true, timeout: TimeInterval? = nil) async throws -> (Data, Int) {
    guard let url = URL(string: urlString) else { throw AppError("网址不对：\(urlString)") }
    var req = URLRequest(url: url)
    req.httpMethod = method
    if noStore { req.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData }
    if let timeout { req.timeoutInterval = timeout }
    for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
    req.httpBody = body
    let t0 = nowMs()
    let data: Data, resp: URLResponse
    do {
        (data, resp) = try await URLSession.shared.data(for: req)
    } catch {
        // 诊断记录 (Pages/Phone/PhoneDiag.swift): a no-op unless the switch is on
        DiagLog.shared.record("fetch", ["method": method, "url": DiagLog.redact(urlString), "ms": "\(Int(nowMs() - t0))", "error": DiagLog.redact(errorMessage(error))])
        throw error
    }
    let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
    DiagLog.shared.record("fetch", ["method": method, "url": DiagLog.redact(urlString), "ms": "\(Int(nowMs() - t0))", "status": "\(status)", "bytes": "\(data.count)"])
    return (data, status)
}

// MARK: - Relay config and snapshot (view.js globals)

/// view.js `cfg = {topic, pin}`, stored under `ark-remote-cfg` like the page.
struct RelayConfig: Codable, Sendable, Equatable {
    var topic: String
    var pin: String
}

/// view.js ask(title, msg, "好", false, { single: true }): an alert with one 「好」 (a reason is a sentence, not a toast).
struct AlertNote: Sendable, Equatable {
    let title: String
    let message: String
}

/// net.js pinScan: how many states the mailbox held and how many matched the PIN.
struct PinScan: Sendable, Equatable {
    var seen = 0
    var matched = 0
}

/// Delivery receipt of one command send (`ntfy` instant + COS `cmd/*` durable backup for non-live-only actions).
struct SendReceipt: Sendable, Equatable {
    /// Client-generated unique command id (`<ts_ms>-<uuid8>`), stamped into envelope `"cmd_id"`.
    let cmdId: String
    /// Unix epoch seconds stamped into envelope `"ts"` and COS object key `cmd/<ts>-<cmd_id>.json`.
    let ts: Int
    /// COS object key (`cmd/<ts>-<cmd_id>.json`), or empty string for live-only actions that skip COS.
    let cosKey: String
    /// Whether the ntfy instant POST succeeded (2xx).
    let ntfyOK: Bool
    /// Whether the COS durable PUT succeeded (2xx or COS overwrite-conflict 409).
    let cosOK: Bool
    /// Whether the COS backup PUT was still running detached in background when `send(_:)` returned after ntfy 200 OK.
    let cosPending: Bool
    /// Error summary when ntfy failed, else nil.
    let ntfyError: String?
    /// Error summary when COS failed, else nil.
    let cosError: String?

    init(
        cmdId: String,
        ts: Int,
        cosKey: String,
        ntfyOK: Bool,
        cosOK: Bool,
        cosPending: Bool = false,
        ntfyError: String?,
        cosError: String?
    ) {
        self.cmdId = cmdId
        self.ts = ts
        self.cosKey = cosKey
        self.ntfyOK = ntfyOK
        self.cosOK = cosOK
        self.cosPending = cosPending
        self.ntfyError = ntfyError
        self.cosError = cosError
    }

    /// Delivery channel summary: `"ntfy+cos"`, `"ntfy+cos-pending"`, `"ntfy-only"`, `"cos-only"`, or `"none"`.
    var channel: String {
        switch (ntfyOK, cosOK) {
        case (true, true): return "ntfy+cos"
        case (true, false): return cosPending ? "ntfy+cos-pending" : "ntfy-only"
        case (false, true): return "cos-only"
        case (false, false): return "none"
        }
    }

    /// Annotates a status receipt when delivery landed via the COS fallback path only (e.g. ntfy 42908).
    func statusText(_ base: String) -> String {
        if !ntfyOK && cosOK { return "\(base)（经云端补收）" }
        return base
    }
}

/// Thread-safe completion latch letting `Relay.send(_:)` check whether the concurrent COS backup already finished
/// without blocking once `ntfy` succeeds.
private final class CosResultBox: @unchecked Sendable {
    private let lock = NSLock()
    private var finished = false
    private var error: Error?

    func complete(with err: Error?) {
        lock.lock()
        finished = true
        error = err
        lock.unlock()
    }

    func snapshot() -> (finished: Bool, error: Error?) {
        lock.lock()
        defer { lock.unlock() }
        return (finished, error)
    }
}

/// A command envelope observed on the ntfy topic (e.g. sent by Mac order-now.sh while the machine is off)
/// so the App can reflect queued switches (`skip_today` / `unskip_today` / `skip_shutdown`) before boot.
struct QueuedCmd: Equatable, Sendable {
    let ts: Int
    let body: JSONValue
}

/// The relay mailbox plus the page state net.js depends on.
@MainActor @Observable final class Relay {
    static let shared = Relay()

    static let cfgKey = "ark-remote-cfg"          // view.js LS
    static let snapKey = "ark-remote-cfg-snap"    // view.js LS + "-snap"

    /// view.js `cfg`; nil until the setup screen has been filled.
    var config: RelayConfig?
    /// view.js `snap`: the newest state the machine reported (the unwrapped body).
    var snap: JSONValue?
    /// PIN-matched command envelopes read from the ntfy topic (Mac order-now.sh / other devices) newer than `snapAt`.
    var queuedCmds: [QueuedCmd] = []
    /// Strong-typed machine presence for safety gates (estop / echo_farm) and self-check,
    /// decoupled from display wording in `statusText`.
    enum MachinePresence: String, Equatable, Sendable {
        case unknown
        case online
        case machineOff
        case error
    }

    /// view.js setStatus(text, state): the status line and its dot ("on" / "off" / "").
    var statusText = ""
    var statusState = ""
    var presence: MachinePresence = .unknown
    /// view.js ask(..., { single: true }): the alert for the page to present; nil when none is up.
    var alert: AlertNote?
    /// net.js pinScan.
    var pinScan = PinScan()
    /// The state on COS carries another PIN (cosState). Kept apart from pinScan, which latestState() zeroes and counts
    /// from ntfy alone: a normal state is on COS and the topic holds only `state <ts> <bytes>` notices (not envelopes),
    /// so a wrong PIN read as 「还没有过心跳」 (edge audit 24).
    @ObservationIgnored var cosPinBad = false
    /// ntfy's clock minus this phone's (ms), from the `time` ntfy stamps on the open / keepalive events of a stream (its
    /// own now; Live.onLiveEvent / onPingEvent). The age of a machine or ntfy stamp is taken against serverNowMs(): with
    /// the phone's clock, a phone 90 s off showed 「关机」 for a running machine, one behind kept 「开机中」 after a power
    /// cut, and a receipt check took a state from before the send as the answer (edge audit 3). 0 until the first event.
    @ObservationIgnored var clockSkewMs: Double = 0
    func serverNowMs() -> Double { nowMs() + clockSkewMs }

    /// Called after `adopt` takes a newer snapshot. view.js render() does
    /// `if (Stamina.fromSnapshot(snap)) Stamina.refresh(true)`; the stamina port hooks that in here.
    @ObservationIgnored var onNewSnapshot: (@MainActor (JSONValue) -> Void)?

    /// net.js chunkBox: sid -> (index -> slice).
    @ObservationIgnored private var chunkBox: [String: [Int: String]] = [:]

    init() {
        let d = UserDefaults.standard
        if let raw = d.string(forKey: Self.cfgKey), let data = raw.data(using: .utf8) {
            config = try? JSONDecoder().decode(RelayConfig.self, from: data)
        }
        if let raw = d.string(forKey: Self.snapKey), let v = try? JSONValue.parse(raw), !v.isNull {
            snap = v
        }
    }

    /// The setup screen's 「开始使用」: topic and PIN trimmed. The topic keeps its case: ntfy topic names are case-sensitive
    /// and the relay posts / listens on ARK_PHONE_TOPIC as written in .env (phone.py:576 strips only, config.py:137), so a
    /// lower-cased copy of a name with capitals would send every command to another mailbox (审查 A6).
    func saveConfig(topic: String, pin: String) {
        let c = RelayConfig(topic: topic.trimmingCharacters(in: .whitespacesAndNewlines),
                            pin: pin.trimmingCharacters(in: .whitespacesAndNewlines))
        config = c
        if let data = try? JSONEncoder().encode(c) {
            UserDefaults.standard.set(String(decoding: data, as: UTF8.self), forKey: Self.cfgKey)
        }
    }

    /// The `at` of the snapshot (seconds), or nil.
    var snapAt: Int? { safeInt(snap?["at"]?.strictNumber) }

    /// Bumped by each saveCache; only the newest one's text is written.
    @ObservationIgnored private var cacheGen = 0

    /// view.js save_cache(). The whole state is encoded off the main thread (it ran on the main actor inside every adopt,
    /// on the refresh path of the 423 ms 状态 stall, see cosState) and written back on it. An encode that finishes after a
    /// newer adopt's is dropped, so the stored state is never older than the newest one. The write lands a few ms after
    /// adopt; only init reads this key (a process killed in between starts from the state before).
    func saveCache() {
        let s = snap ?? .null
        cacheGen &+= 1
        let gen = cacheGen
        Task.detached(priority: .utility) { [self] in
            let text = s.encodedString()
            await MainActor.run {
                guard self.cacheGen == gen else { return }
                UserDefaults.standard.set(text, forKey: Relay.snapKey)
            }
        }
    }

    /// Takes a newer state (view.js: `if (!snap || s.at > snap.at) { snap = s; save_cache(); render(); }`).
    @discardableResult
    func adopt(_ s: JSONValue?) -> Bool {
        guard let s, let at = s["at"]?.strictNumber else { return false }
        if let cur = snapAt, Double(cur) >= at { return false }
        snap = s
        if let atI = safeInt(at) { queuedCmds.removeAll { $0.ts <= atI } }
        saveCache()
        onNewSnapshot?(s)
        return true
    }

    nonisolated static func parseCmdEnvelope(_ e: JSONValue, pin: String) -> QueuedCmd? {
        guard let m = envelope(e), m["kind"]?.string == "cmd", m["pin"]?.jsString == pin,
              let body = try? unwrap(m) else { return nil }
        let ts = safeInt(m["ts"]?.strictNumber) ?? safeInt(e["time"]?.strictNumber) ?? 0
        guard ts > 0 else { return nil }
        return QueuedCmd(ts: ts, body: body)
    }

    func noteQueuedCmd(_ cmd: QueuedCmd) {
        if let cur = snapAt, cmd.ts <= cur { return }
        if !queuedCmds.contains(cmd) {
            queuedCmds.append(cmd)
            queuedCmds.sort { $0.ts < $1.ts }   // the later command wins (StatusMapping), whichever read found it first
            if queuedCmds.count > 64 { queuedCmds.removeFirst(queuedCmds.count - 64) }
        }
    }

    func setStatus(_ text: String, _ state: String, presence: MachinePresence? = nil) {
        let p = presence ?? (state == "on" ? .online : (state == "off" ? .error : .unknown))
        if statusText != text { statusText = text }
        if statusState != state { statusState = state }
        if self.presence != p { self.presence = p }
    }

    /// view.js ask(title, msg, "好", false, { single: true }). One alert at a time (view.js:46, UIAlertController presents
    /// one): the page's single `.alert` shows `alert`; a newer note replaces it rather than being dropped, so a failure is
    /// never swallowed when nothing has cleared an earlier one.
    func showAlert(_ title: String, _ message: String) {
        alert = AlertNote(title: title, message: message)
    }

    // MARK: mailbox

    /// Timeout (seconds) for each leg of `send(_:)` (ntfy POST and COS PUT).
    static let cmdSendTimeout: TimeInterval = 10

    /// Actions that are strictly live-only (never replayed from COS backlog on boot or delayed sweep).
    /// Must go over ntfy directly and surface real ntfy quota/network errors instead of pretending COS succeeded.
    nonisolated static let liveOnlyActions: Set<String> = ["refresh", "watch", "estop"]

    /// Returns true if `body` is a live-only action (`refresh`, `watch`, `estop`).
    nonisolated static func isLiveOnly(_ body: JSONValue) -> Bool {
        guard let action = body["action"]?.string else { return false }
        return liveOnlyActions.contains(action)
    }

    /// The latest delivery receipt from `send(_:)` (for diagnostics / inspection).
    @ObservationIgnored var lastSendReceipt: SendReceipt?

    /// Test-only synchronization flag: when true, `send(_:)` awaits the concurrent COS PUT leg even after ntfy
    /// returns 200 OK so dual-write unit tests observe deterministic final receipts without timing sleeps.
    /// Production default is `false` so UI buttons return immediately on ntfy success while COS finishes detached.
    @ObservationIgnored var awaitCosForTests = false

    /// Test-only handle to await the most recent detached COS backup task after a fast return.
    @ObservationIgnored var lastCosBackupTask: Task<Void, Never>?

    /// The HTTP transport `send(_:)` uses for both ntfy POST and COS PUT; tests replace it so no request leaves the Mac.
    @ObservationIgnored var sendTransport: @Sendable (String, String, [String: String], Data) async throws -> (Data, Int) = { url, method, headers, body in
        try await httpFetch(url, method: method, headers: headers, body: body, noStore: true, timeout: Relay.cmdSendTimeout)
    }

    /// Generates a unique client command id (`<ts_ms>-<uuid8>`), lexicographically sortable within the same second.
    nonisolated static func makeCmdId(nowMs ms: Double) -> String {
        let rawMs = (ms.isFinite && ms >= 0 && ms < Double(Int64.max))
            ? ms.rounded(.down)
            : (Date().timeIntervalSince1970 * 1000).rounded(.down)
        let tsMs = Int64(max(0, rawMs))
        let hex8 = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(8))
        return "\(tsMs)-\(hex8)"
    }

    /// COS object key for a durable command envelope: `cmd/<ts>-<cmd_id>.json`.
    nonisolated static func cmdKey(ts: Int, cmdId: String) -> String {
        "cmd/\(ts)-\(cmdId).json"
    }

    /// Full COS PUT URL for a durable command envelope: `<cmdCosBase>/cmd/<ts>-<cmd_id>.json`.
    nonisolated static func cmdURL(ts: Int, cmdId: String) -> String {
        "\(cmdCosBase)/\(cmdKey(ts: ts, cmdId: cmdId))"
    }

    /// Builds the wire command envelope shared byte-for-byte between ntfy POST and COS `cmd/*` PUT.
    /// Keeps all legacy fields (`v`, `kind`, `pin`, `ts`, `body`) and adds `"cmd_id"` for cross-channel deduplication.
    nonisolated static func commandEnvelope(pin: String, ts: Int, cmdId: String, body: JSONValue) -> JSONValue {
        .object([
            "v": .int(1),
            "kind": .string("cmd"),
            "pin": .string(pin),
            "ts": .int(ts),
            "cmd_id": .string(cmdId),
            "body": body,
        ])
    }

    /// Returns true only when an HTTP 409 response body indicates an idempotent overwrite rejection triggered by
    /// `x-cos-forbid-overwrite: true` (Tencent COS XML `<Code>FileAlreadyExists</Code>`, S3-compatible
    /// `ObjectAlreadyExists` / `KeyAlreadyExists` / `ForbidOverwrite`, or empty 409 body). Unrelated 409 errors
    /// such as `PathConflict` or `OperationAborted` return false so they are not falsely counted as landed.
    nonisolated static func isCosDuplicateConflict(_ data: Data) -> Bool {
        let trimmed = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return true }
        let knownCodes: Set<String> = [
            "FileAlreadyExists",
            "ObjectAlreadyExists",
            "KeyAlreadyExists",
            "ForbidOverwrite",
        ]
        if let start = trimmed.range(of: "<Code>"),
           let end = trimmed.range(of: "</Code>", range: start.upperBound..<trimmed.endIndex) {
            let code = trimmed[start.upperBound..<end.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
            return knownCodes.contains(code)
        }
        if let json = try? JSONValue.parse(data),
           let code = json["code"]?.string ?? json["Code"]?.string {
            return knownCodes.contains(code)
        }
        return false
    }

    private nonisolated static func postNtfy(
        url: String,
        payload: Data,
        transport: @Sendable (String, String, [String: String], Data) async throws -> (Data, Int)
    ) async -> Error? {
        do {
            let (data, status) = try await transport(url, "POST", [:], payload)
            if status == 429 {
                return NtfyLimit(daily: (try? JSONValue.parse(data))?["code"]?.strictNumber == 42908)
            }
            if !(200..<300).contains(status) { return AppError("HTTP \(status)") }
            return nil
        } catch {
            return error
        }
    }

    private nonisolated static func putCosCmd(
        url: String,
        payload: Data,
        transport: @Sendable (String, String, [String: String], Data) async throws -> (Data, Int)
    ) async -> Error? {
        let headers = [
            "Content-Type": "application/json",
            "x-cos-forbid-overwrite": "true",
        ]
        do {
            let (data, status) = try await transport(url, "PUT", headers, payload)
            if (200..<300).contains(status) || (status == 409 && isCosDuplicateConflict(data)) { return nil }
            return AppError("HTTP \(status)")
        } catch {
            return error
        }
    }

    private nonisolated static func dualSendError(ntfy: Error, cos: Error) -> Error {
        if let limit = ntfy as? NtfyLimit {
            return NtfyLimit(daily: limit.daily, cosReason: errorMessage(cos))
        }
        if ntfy is URLError && cos is URLError { return ntfy }
        return AppError("信箱 \(errorMessage(ntfy))；COS \(errorMessage(cos))")
    }

    /// Dual-channel command send (BLOCKER-02):
    /// - Validates finite numbers and strict JSON encoding BEFORE sending (never emits literal `"null"`).
    /// - Live-only actions (`refresh`, `watch`, `estop`) go over `ntfy` directly without COS fallback so quota/network
    ///   failures surface immediately instead of reporting fake COS success.
    /// - Durable commands run `ntfy` POST + COS `cmd/*` PUT concurrently: as soon as `ntfy` succeeds (200 OK), `send`
    ///   returns immediately without blocking on a slow COS upload (COS finishes detached in background with its own
    ///   timeout); if `ntfy` fails (e.g. 42908 or offline), `send` awaits COS and returns `"cos-only"` or throws if both fail.
    @discardableResult
    func send(_ body: JSONValue) async throws -> SendReceipt {
        guard let cfg = config else { throw AppError("还没设置信箱") }
        let ms = serverNowMs()
        let ts = safeInt(ms / 1000) ?? nowSec()
        let cmdId = Self.makeCmdId(nowMs: ms)
        let msg = Self.commandEnvelope(pin: cfg.pin, ts: ts, cmdId: cmdId, body: body)
        let payload = try msg.encodedStrictly()

        #if !os(Android) && canImport(UIKit)
        let grace = BackgroundGrace("cmd-send")
        defer { grace.end() }
        #endif
        let ntfyURL = "\(ntfyBase)/\(cfg.topic)"
        let transport = sendTransport
        let action = body["action"]?.string

        // Live-only actions (refresh / watch / estop) are never executed from COS backlog; do not write to COS or mask ntfy errors.
        if Self.isLiveOnly(body) {
            let ntfyErr = await Self.postNtfy(url: ntfyURL, payload: payload, transport: transport)
            let ntfyReason = ntfyErr.map(errorMessage)
            let receipt = SendReceipt(
                cmdId: cmdId,
                ts: ts,
                cosKey: "",
                ntfyOK: ntfyErr == nil,
                cosOK: false,
                cosPending: false,
                ntfyError: ntfyReason,
                cosError: nil
            )
            lastSendReceipt = receipt

            var diagFields: [String: String] = [
                "cmd_id": cmdId,
                "channel": receipt.channel,
                "ntfy": receipt.ntfyOK ? "ok" : "fail",
                "cos": "skipped",
                "live_only": "1",
            ]
            if let action, !action.isEmpty { diagFields["action"] = action }
            if let ntfyReason { diagFields["ntfy_error"] = ntfyReason }
            DiagLog.shared.record("cmd_send", diagFields)

            if let ntfyErr {
                logger.info("cmd send (live-only \(action ?? "")) failed on ntfy (\(ntfyReason ?? ""))")
                throw ntfyErr
            }
            return receipt
        }

        let cosKey = Self.cmdKey(ts: ts, cmdId: cmdId)
        let cosURL = "\(cmdCosBase)/\(cosKey)"
        let cosBox = CosResultBox()

        let cosTask = Task.detached(priority: .utility) { () -> Error? in
            let err = await Self.putCosCmd(url: cosURL, payload: payload, transport: transport)
            cosBox.complete(with: err)
            return err
        }

        let ntfyErr = await Self.postNtfy(url: ntfyURL, payload: payload, transport: transport)
        if let ntfyErr, Live.isCancel(ntfyErr) {
            cosTask.cancel()
            throw ntfyErr
        }
        let ntfyReason = ntfyErr.map(errorMessage)

        // Fast return when ntfy already succeeded: do not freeze the caller up to cmdSendTimeout waiting for slow COS.
        if ntfyErr == nil && !awaitCosForTests {
            let snap = cosBox.snapshot()
            if !snap.finished {
                let receipt = SendReceipt(
                    cmdId: cmdId,
                    ts: ts,
                    cosKey: cosKey,
                    ntfyOK: true,
                    cosOK: false,
                    cosPending: true,
                    ntfyError: nil,
                    cosError: nil
                )
                lastSendReceipt = receipt

                var diagFields: [String: String] = [
                    "cmd_id": cmdId,
                    "cos_key": cosKey,
                    "channel": receipt.channel,
                    "ntfy": "ok",
                    "cos": "pending",
                ]
                if let action, !action.isEmpty { diagFields["action"] = action }
                DiagLog.shared.record("cmd_send", diagFields)

                #if !os(Android) && canImport(UIKit)
                let cosGrace = BackgroundGrace("cmd-cos-backup")
                #endif
                lastCosBackupTask = Task.detached(priority: .utility) { [weak self] in
                    let cosErr = await cosTask.value
                    let cosReason = cosErr.map(errorMessage)
                    if let cosReason {
                        logger.info("cmd send: ntfy ok, COS background backup failed (\(cosReason)) for \(cosKey)")
                    }
                    var bgDiag: [String: String] = [
                        "cmd_id": cmdId,
                        "cos_key": cosKey,
                        "cos": cosErr == nil ? "ok" : "fail",
                    ]
                    if let action, !action.isEmpty { bgDiag["action"] = action }
                    if let cosReason { bgDiag["cos_error"] = cosReason }
                    await MainActor.run {
                        DiagLog.shared.record("cmd_cos_bg", bgDiag)
                        if let self, self.lastSendReceipt?.cmdId == cmdId {
                            self.lastSendReceipt = SendReceipt(
                                cmdId: cmdId,
                                ts: ts,
                                cosKey: cosKey,
                                ntfyOK: true,
                                cosOK: cosErr == nil,
                                cosPending: false,
                                ntfyError: nil,
                                cosError: cosReason
                            )
                        }
                        #if !os(Android) && canImport(UIKit)
                        cosGrace.end()
                        #endif
                    }
                }
                return receipt
            }
        }

        let cosErr = await cosTask.value
        let cosReason = cosErr.map(errorMessage)
        let receipt = SendReceipt(
            cmdId: cmdId,
            ts: ts,
            cosKey: cosKey,
            ntfyOK: ntfyErr == nil,
            cosOK: cosErr == nil,
            cosPending: false,
            ntfyError: ntfyReason,
            cosError: cosReason
        )
        lastSendReceipt = receipt

        var diagFields: [String: String] = [
            "cmd_id": cmdId,
            "cos_key": cosKey,
            "channel": receipt.channel,
            "ntfy": receipt.ntfyOK ? "ok" : "fail",
            "cos": receipt.cosOK ? "ok" : "fail",
        ]
        if let action, !action.isEmpty { diagFields["action"] = action }
        if let ntfyReason { diagFields["ntfy_error"] = ntfyReason }
        if let cosReason { diagFields["cos_error"] = cosReason }
        DiagLog.shared.record("cmd_send", diagFields)

        if let ntfyErr, let cosErr {
            logger.info("cmd send failed on both ntfy (\(ntfyReason ?? "")) and COS (\(cosReason ?? "")) for \(cosKey)")
            throw Self.dualSendError(ntfy: ntfyErr, cos: cosErr)
        }
        if let cosReason {
            logger.info("cmd send: ntfy ok, COS failed (\(cosReason)) for \(cosKey)")
        } else if let ntfyReason {
            logger.info("cmd send: COS ok, ntfy failed (\(ntfyReason)) for \(cosKey)")
        }
        return receipt
    }

    /// net.js readMessages(since): the `message` events of the topic. `cache: no-store` plus a changing
    /// parameter, both (2026-08-31: a cached answer made a running machine look switched off).
    func readMessages(since: String = "48h") async throws -> [JSONValue] {
        guard let cfg = config else { throw AppError("还没设置信箱") }
        return try await Self.pollTopic(cfg.topic, since: since)
    }

    /// One `/json?poll=1` read of a topic list ("a" or "a,b"); only `message` events.
    nonisolated static func pollTopic(_ topics: String, since: String) async throws -> [JSONValue] {
        let url = "\(ntfyBase)/\(topics)/json?poll=1&since=\(since)&_=\(Int(nowMs()))"
        let (data, status) = try await httpFetch(url)
        if !(200..<300).contains(status) { throw AppError("读不到 \(status)") }
        let text = String(decoding: data, as: UTF8.self)
        return text.split(separator: "\n").compactMap { line -> JSONValue? in
            guard let e = try? JSONValue.parse(String(line)) else { return nil }
            return e["event"]?.string == "message" ? e : nil
        }
    }

    /// net.js envelope(e): an ntfy message → our envelope object (must carry `kind`).
    nonisolated static func envelope(_ e: JSONValue) -> JSONValue? {
        guard let text = e["message"]?.string, let m = try? JSONValue.parse(text) else { return nil }
        guard let kind = m["kind"], kind.truthy else { return nil }
        return m
    }

    /// net.js joinChunks(m): a large state arrives as several messages with the same sid and their own i/n;
    /// only a complete set is restored, never half a state.
    func joinChunks(_ m: JSONValue) throws -> JSONValue? {
        try Self.joinChunks(m, box: &chunkBox)
    }

    /// joinChunks into a box of the caller's: the live stream keeps its own (Live.liveChunks), as latestState empties
    /// this one on every read and would drop a set half-arrived on the stream.
    nonisolated static func joinChunks(_ m: JSONValue, box chunkBox: inout [String: [Int: String]]) throws -> JSONValue? {
        guard let slice = m["gzp"] else { return nil }
        let sid = m["sid"]?.jsString ?? ""
        guard let i = safeInt(m["i"]?.strictNumber),
              let n = safeInt(m["n"]?.strictNumber),
              n > 0, n <= 256, (0..<n).contains(i) else { return nil }
        var got = chunkBox[sid] ?? [:]
        got[i] = slice.string ?? slice.jsString
        chunkBox[sid] = got
        if got.count < n { return nil }
        chunkBox[sid] = nil
        var parts: [String] = []
        parts.reserveCapacity(n)
        for idx in 0..<n {
            guard let part = got[idx] else { return nil }
            parts.append(part)
        }
        return try Self.unwrap(.object(["gz": .string(parts.joined())]))
    }

    /// net.js unwrap(m): plain `body`, or `gz` = base64 of gzip of the JSON text.
    nonisolated static func unwrap(_ m: JSONValue) throws -> JSONValue? {
        if let body = m["body"] { return body }
        guard let gz = m["gz"]?.string, !gz.isEmpty else { return nil }
        guard let bin = Data(base64Encoded: gz, options: .ignoreUnknownCharacters) else { throw AppError("base64 解不开") }
        let raw = try Gzip.inflate(bin)
        return try JSONValue.parse(raw)
    }

    // MARK: the state on COS

    /// phone.py state_key(topic): `state/` + the first 32 hex digits of sha256(topic) + `.json`. The topic is
    /// lower-cased here for the hash only (the stored topic keeps its case, saveConfig); the relay lower-cases too, so both
    /// name the same object.
    nonisolated static func stateURL(topic: String) -> String {
        let t = topic.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let h = Hash.hex(Hash.sha256(Array(t.utf8)))
        return "\(cosBase)/state/\(String(h.prefix(32))).json"
    }

    /// phone.py hb_key(topic): the heartbeat object next to the state, `state/<same hash>.hb.json`.
    nonisolated static func hbURL(topic: String) -> String {
        String(stateURL(topic: topic).dropLast(".json".count)) + ".hb.json"
    }

    /// needtable.py need_key(topic): the need table the relay rebuilds every server day, `state/<same hash>.need.json`
    /// (maa-automation relay/ark_relay/features/needtable/needtable.py; public-read like the state).
    nonisolated static func needURL(topic: String) -> String {
        String(stateURL(topic: topic).dropLast(".json".count)) + ".need.json"
    }

    /// The GET cosHb() makes; tests replace it so no request leaves the Mac.
    @ObservationIgnored var fetchHb: (String) async throws -> (Data, Int) = { try await httpFetch($0) }

    /// One GET of the relay's heartbeat on COS: {"at": s, "every": s, "cos_every": s} (+ "bye": true on a service
    /// stop). nil when there is none (an older relay, a machine without COS) or the network fails.
    func cosHb() async -> JSONValue? {
        guard let cfg = config, !cfg.topic.isEmpty else { return nil }
        do {
            let (data, status) = try await fetchHb(Self.hbURL(topic: cfg.topic))
            guard status == 200 else {
                if status != 404 { logger.info("cosHb HTTP \(status)") }
                return nil
            }
            let m = try JSONValue.parse(data)
            guard m["at"]?.strictNumber != nil else {
                logger.info("cosHb missing numeric at")
                return nil
            }
            return m
        } catch {
            if !Live.isCancel(error) { logger.info("cosHb failed: \(errorMessage(error))") }
            return nil
        }
    }

    /// The relay's notice that a new state is on COS: `state <ts> <bytes>` (not JSON, so older readers skip it).
    nonisolated static func isStateNotice(_ text: String?) -> Bool {
        guard let text else { return false }
        return text.hasPrefix("state ")
    }

    /// One GET of the state object; the body is the same envelope a single ntfy state message carries
    /// (`kind`, `pin`, `body` or `gz`), so it is decoded exactly like one. nil when there is none yet
    /// (an older relay, a machine without COS), the PIN does not match, or the network fails.
    func cosState() async -> JSONValue? {
        guard let cfg = config, !cfg.topic.isEmpty else { return nil }
        let data: Data
        do {
            let (body, status) = try await httpFetch(Self.stateURL(topic: cfg.topic))
            guard status == 200 else {
                if status != 404 { logger.info("cosState HTTP \(status)") }
                return nil
            }
            data = body
        } catch {
            if !Live.isCancel(error) { logger.info("cosState fetch failed: \(errorMessage(error))") }
            return nil
        }
        // Decoded off the main thread: the whole state (base64 → the Swift inflater below → JSONValue's try-each-type
        // decoder) ran on the main actor after the GET, the first thing a pull to refresh does (Live.ping → pingInner).
        // The fluency audit (10-05) puts the 423 ms stall on the user's Android phone (0.4.0 状态 page, starting 381 ms
        // after a drag was released) most likely here; on Android the main actor runs on the UI thread's Looper. Same
        // result, only computed elsewhere.
        let pin = cfg.pin
        let got = await Task.detached(priority: .userInitiated) { Relay.decodeCosState(data, pin: pin) }.value
        guard let pinOK = got.pinOK else { return nil }   // not a state envelope
        if !pinOK {
            pinScan = PinScan(seen: 1, matched: 0)
            cosPinBad = true
            return nil
        }
        cosPinBad = false
        return got.state
    }

    /// cosState's decoding: the envelope, its PIN, then `body` / `gz` (unwrap). pinOK: nil when the object is not a state
    /// envelope, false for a state under another PIN (state nil), true when it matched (state nil if unwrap failed).
    nonisolated static func decodeCosState(_ data: Data, pin: String) -> (state: JSONValue?, pinOK: Bool?) {
        guard let m = try? JSONValue.parse(data), m["kind"]?.string == "state" else { return (nil, nil) }
        if m["pin"]?.jsString != pin { return (nil, false) }
        do {
            return (try unwrap(m), true)
        } catch {
            logger.warning("cosState unwrap failed: \(errorMessage(error))")
            return (nil, true)
        }
    }

    /// The status line when the PIN cannot be right (no state matched it on ntfy, or the one on COS carries another),
    /// else nil. It points at what the App has: there is no settings screen; 「手机 › 粘贴免输入链接」 replaces the mailbox and
    /// PIN (SetupScreen.takeLink → PhoneLink.open → saveConfig).
    func pinMismatchNote() -> String? {
        let ntfyBad = pinScan.seen > 0 && pinScan.matched == 0
        guard ntfyBad || cosPinBad else { return nil }
        return (ntfyBad ? "信箱里有 \(pinScan.seen) 条消息但 PIN 对不上" : "机器存的状态 PIN 对不上")
            + "——到「手机」页点「粘贴免输入链接」重设"
    }

    /// Reads the state object once and takes it when it is newer. Called on open, on refresh and on the
    /// relay's notice only - never on a timer (the user, 15:27: 「又在轮询。」).
    @discardableResult
    func readCosState() async -> Bool {
        adopt(await cosState())
    }

    /// net.js latestState(since): newest state whose PIN matches; counts pinScan on the way.
    func latestState(since: String = "48h") async throws -> JSONValue? {
        guard let cfg = config else { return nil }
        let msgs = try await readMessages(since: since)
        pinScan = PinScan()
        chunkBox.removeAll()
        // added to, not replaced: refresh reads back 2 h only, and dropped a skip sent from the Mac earlier while the machine
        // was off (adopt strikes a command off once a newer state has it)
        for c in msgs.compactMap({ Self.parseCmdEnvelope($0, pin: cfg.pin) }) { noteQueuedCmd(c) }
        for e in msgs.reversed() {
            guard let m = Self.envelope(e), m["kind"]?.string == "state" else { continue }
            pinScan.seen += 1
            if m["pin"]?.jsString != cfg.pin { continue }
            pinScan.matched += 1
            if m["gzp"] != nil {
                // slices are met newest to oldest; restore once complete, else keep looking further back
                if let done = try? joinChunks(m) { return done }
                continue
            }
            do {
                if let body = try Self.unwrap(m) { return body }
            } catch {
                logger.warning("latestState unwrap failed, skipping older state: \(errorMessage(error))")
                continue
            }
        }
        return nil
    }
}

// MARK: - gzip

/// gzip (RFC 1952) as the relay writes it with Python's gzip.compress (relay/ark_relay/phone.py:86), decoded by the
/// system zlib: inflateInit2 with windowBits 16 + MAX_WBITS reads the gzip header and checks the CRC32 / ISIZE trailer
/// (zlib manual, https://www.zlib.net/manual.html, inflateInit2).
enum Gzip {
    /// Hard output ceiling against corrupted/malicious gzip bombs (states are tens of KB; 10 MB is >100× headroom).
    static let maxOutputBytes = 10 * 1024 * 1024

    static func inflate(_ data: Data) throws -> Data {
        guard data.count >= 18, data.starts(with: [0x1f, 0x8b, 8]) else { throw AppError("不是 gzip 数据") }
        var z = z_stream()
        guard inflateInit2_(&z, 16 + MAX_WBITS, zlibVersion(), Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
            throw AppError("gzip 解不开")
        }
        defer { inflateEnd(&z) }
        var input = [UInt8](data)
        var chunk = [UInt8](repeating: 0, count: 64 * 1024)
        var out = Data()
        var ret = Z_OK
        var exceeded = false
        input.withUnsafeMutableBufferPointer { inp in
            z.next_in = inp.baseAddress
            z.avail_in = uInt(inp.count)
            repeat {
                let n = chunk.withUnsafeMutableBufferPointer { buf in
                    z.next_out = buf.baseAddress
                    z.avail_out = uInt(buf.count)
                    ret = zlib.inflate(&z, Z_NO_FLUSH)
                    return buf.count - Int(z.avail_out)
                }
                if out.count + n > Self.maxOutputBytes {
                    exceeded = true
                    break
                }
                out.append(contentsOf: chunk[0..<n])
            } while ret == Z_OK
        }
        if exceeded { throw AppError("gzip 数据过大") }
        guard ret == Z_STREAM_END else { throw AppError(ret == Z_BUF_ERROR ? "gzip 数据不完整" : "gzip 数据损坏") }
        return out
    }
}
