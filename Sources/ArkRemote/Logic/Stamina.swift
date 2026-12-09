// Ported from maa-automation/web/stamina.js
//
// Stamina numbers: the app asks the games' official APIs itself, not through the machine.
// 森空岛 (明日方舟 理智, 终末地 理智) and 库街区 (鸣潮 波片). The 森空岛 session (cred, signing token,
// device id, account ids) is handed over by the machine in the state snapshot (`密钥.sk`) and kept
// on this phone; the 库街区 token and device id are pasted in 「手机 › 游戏账号」.
//
// Reads only on the user's action (open, pull to refresh, the 刷新 tile); repeats within a minute
// reuse the last answer. No timers.
//
// 森空岛 signing (ported from relay/ark_relay/skland.py):
//   secret = path + query + timestamp + JSON({platform,timestamp,dId,vName})
//   sign   = md5(hex(hmac_sha256(token, secret)))
// The timestamp is the server's: GET /web/v1/auth/refresh first, it returns timestamp and a new token.
//
// Signing digests use native CryptoKit on Apple and Android JDK MessageDigest / Mac via CryptoBridge.kt.

import Foundation
import Observation
import SkipFuse   // @Observable types only drive the Android UI with SkipFuse imported (skipstone warning)
#if !os(Android)
import CryptoKit
#endif

/// One 森空岛 game's reading (明日方舟 / 终末地), same keys as the snapshot's 体力 object.
struct GameStamina: Codable, Sendable, Equatable {
    var error: String? = nil
    var current: Int? = nil
    var max: Int? = nil
    var fullAt: String? = nil

    enum CodingKeys: String, CodingKey {
        case error = "错误", current = "理智", max = "上限", fullAt = "回满"
    }
}

/// The 鸣潮 reading from the 库街区 widget.
struct WuwaStamina: Codable, Sendable, Equatable {
    var error: String? = nil
    var waveplates: Int? = nil
    var max: Int? = nil
    var reserve: Int? = nil
    var reserveMax: Int? = nil
    var weekly: Int? = nil
    var weeklyMax: Int? = nil
    var activity: Int? = nil
    var activityMax: Int? = nil
    var fullAt: String? = nil

    enum CodingKeys: String, CodingKey {
        case error = "错误", waveplates = "波片", max = "上限", reserve = "备用", reserveMax = "备用上限"
        case weekly = "周本", weeklyMax = "周本上限", activity = "活跃", activityMax = "活跃上限", fullAt = "回满"
    }
}

/// stamina.js refresh() result: `{明日方舟, 终末地, 鸣潮, 取自: "HH:MM"}`.
struct StaminaReading: Codable, Sendable, Equatable {
    var arknights: GameStamina
    var endfield: GameStamina
    var wuwa: WuwaStamina
    var takenAt: String

    enum CodingKeys: String, CodingKey {
        case arknights = "明日方舟", endfield = "终末地", wuwa = "鸣潮", takenAt = "取自"
    }
}

/// The signing token and the server clock skew from skRefresh.
struct SkTokenSkew: Sendable {
    let token: String
    let skew: Int
}

/// Non-2xx response from 森空岛 with status code and parsed JSON code/message when available.
struct SklandHTTPError: LocalizedError, Sendable {
    let status: Int
    let code: Int?
    let detail: String
    var errorDescription: String? { detail }
}

/// Structured HTTP / API error from 库街区 (replaces fragile message substring checks like `.contains("220")`).
struct KuroHTTPError: LocalizedError, Sendable {
    let httpStatus: Int
    let apiCode: Int?
    let detail: String
    var errorDescription: String? { detail }
    var isAuthExpired: Bool { httpStatus == 401 || apiCode == 220 }
}

/// JS `x || ""` for a string field.
func jsStr(_ v: JSONValue?) -> String {
    guard let v, v.truthy else { return "" }
    return v.jsString
}

/// JSON.stringify of a string.
func jsonQuote(_ s: String) -> String {
    var out = "\""
    for u in s.unicodeScalars {
        switch u {
        case "\"": out += "\\\""
        case "\\": out += "\\\\"
        case "\n": out += "\\n"
        case "\r": out += "\\r"
        case "\t": out += "\\t"
        case "\u{08}": out += "\\b"
        case "\u{0C}": out += "\\f"
        default:
            if u.value < 0x20 {
                let hex = Array("0123456789abcdef")
                out += "\\u00" + String(hex[Int(u.value >> 4)]) + String(hex[Int(u.value & 15)])
            } else {
                out.unicodeScalars.append(u)
            }
        }
    }
    return out + "\""
}

/// URLSearchParams(...).toString(): application/x-www-form-urlencoded.
func formEncode(_ pairs: [(String, String)]) -> String {
    func enc(_ s: String) -> String {
        var out = ""
        let hex = Array("0123456789ABCDEF")
        for b in s.utf8 {
            switch b {
            case 0x30...0x39, 0x41...0x5A, 0x61...0x7A, 0x2A, 0x2D, 0x2E, 0x5F:
                out.unicodeScalars.append(Unicode.Scalar(b))
            case 0x20:
                out += "+"
            default:
                out += "%" + String(hex[Int(b >> 4)]) + String(hex[Int(b & 15)])
            }
        }
        return out
    }
    return pairs.map { "\(enc($0.0))=\(enc($0.1))" }.joined(separator: "&")
}

/// stamina.js stampFrom(epoch): local "MM-DD HH:MM".
func stampFrom(_ epoch: Double?) -> String {
    guard let epoch, epoch != 0 else { return "" }
    let d = Date(timeIntervalSince1970: epoch)
    let c = Calendar.current.dateComponents([.month, .day, .hour, .minute], from: d)
    return "\(pad2(c.month ?? 0))-\(pad2(c.day ?? 0)) \(pad2(c.hour ?? 0)):\(pad2(c.minute ?? 0))"
}

@MainActor @Observable final class StaminaStore {
    static let shared = StaminaStore()

    static let tokensKey = "ark-remote-tokens"
    /// The last good reading, shown at once on the next open (behaviour 2, 2026-09-19).
    static let cacheKey = "ark-remote-stamina"
    static let zonaiDefault = "https://zonai.skland.com"
    /// 森空岛's API host; the replay test's stand-in (scripts/replay/skland_local.py) when it has set "ark-skland-base"
    /// to a loopback address (loopbackOverride: no other host is taken).
    static var zonai: String { loopbackOverride(skBaseKey) ?? zonaiDefault }
    static let skBaseKey = "ark-skland-base"
    static let kuroBase = "https://api.kurobbs.com"
    static let minGapMs: Double = 60 * 1000

    var data: StaminaReading?
    var at: Double = 0
    /// When `data` was read (ms), also for the stored one (`at` is 0 then, so it is read again): 取自 is a bare "HH:MM",
    /// and a reading from yesterday said only 「08:10 读取」 (审查 C2). 0 = unknown.
    var takenMs: Double = 0
    var busy = false
    /// A forced read asked for while one was running (new tokens from a link): run again when it ends.
    @ObservationIgnored private var again = false
    /// Bumped by clear(); a read records it when it starts (readGen). A read that was out when 「清除密钥」 was tapped
    /// wrote the tokens back (skRefresh / kuro saveTokens) and the reading and its cache after it, so the clear did not
    /// hold (edge audit 21): such a read now keeps nothing.
    @ObservationIgnored private var gen = 0
    @ObservationIgnored private var readGen = 0
    /// `{sk: {cred, token, dId, uid, efRole, efServer}, kuro: {token, did, roleId, serverId}}`, kept as JSON
    /// because the machine hands the 森空岛 part over as is.
    var tokens: JSONValue?
    var err = ""
    /// The HTTP call behind the 森空岛 and 库街区 reads (url, method, headers, body, noStore); tests replace it so no
    /// request leaves the Mac.
    @ObservationIgnored var fetch: (String, String, [String: String], Data?, Bool) async throws -> (Data, Int) = {
        try await httpFetch($0, method: $1, headers: $2, body: $3, noStore: $4)
    }
    /// Called once on 森空岛 HTTP 401 to pull a fresher session from COS state.json (wired in AppGlue); returns the new sk or nil.
    @ObservationIgnored var onAuth401: (@MainActor () async -> JSONValue?)? = nil
    /// Called once on 库街区 HTTP 401 / code 220 to pull a fresher session from COS state.json (wired in AppGlue); returns the new kuro or nil.
    @ObservationIgnored var onKuroAuth401: (@MainActor () async -> JSONValue?)? = nil
    static let kuroAuthExpiredText = "库街区登录过期，游戏机换新登录后自动恢复，或到「手机 › 游戏账号」重新粘贴"
    /// Coalesces concurrent /web/v1/auth/refresh calls (StaminaStore + InventoryStore) so one never invalidates the other's signing token.
    @ObservationIgnored private var inflightRefresh: (cred: String, task: Task<SkTokenSkew, Error>)? = nil
    @ObservationIgnored private var lastRefresh: (cred: String, ts: SkTokenSkew, at: Double)? = nil
    static let refreshReuseMs: Double = 30 * 1000
    /// The reading on screen is the stored one from an earlier open.
    var cached = false

    init() {
        // only a configured phone has a reading worth restoring
        if loadTokens() != nil { loadCache() }
    }

    // MARK: credentials in and out

    /// Strip legacy JS-serialized `"undefined"` values once at token persistence boundary.
    private static func sanitizeTokens(_ t: JSONValue) -> JSONValue {
        guard case .object(var root) = t, case .object(var kuro) = root["kuro"] else { return t }
        var changed = false
        for key in ["roleId", "serverId"] {
            if kuro[key]?.string == "undefined" {
                kuro[key] = .string("")
                changed = true
            }
        }
        if changed { root["kuro"] = .object(kuro) }
        return .object(root)
    }

    @discardableResult
    func loadTokens() -> JSONValue? {
        if let raw = UserDefaults.standard.string(forKey: Self.tokensKey), let v = try? JSONValue.parse(raw), !v.isNull {
            tokens = Self.sanitizeTokens(v)
        } else {
            tokens = nil
        }
        return tokens
    }

    func saveTokens(_ t: JSONValue) {
        let clean = Self.sanitizeTokens(t)
        tokens = clean
        UserDefaults.standard.set(clean.encodedString(), forKey: Self.tokensKey)
    }

    /// `{...cur, key: value}`.
    private func merged(_ cur: JSONValue?, _ key: String, _ value: JSONValue) -> JSONValue {
        var o = cur?.object ?? [:]
        o[key] = value
        return .object(o)
    }

    static func decodeB64(_ s: String) throws -> JSONValue {
        var b = s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while b.count % 4 != 0 { b += "=" }
        guard let data = Data(base64Encoded: b) else { throw AppError("base64 解不开") }
        return try JSONValue.parse(data)
    }

    /// stamina.js fromLink(): a link carrying `#t=<base64 JSON>`. The page read location.hash; the app
    /// passes the opened URL (the deep-link hookup is the page step's).
    @discardableResult
    func fromLink(_ url: URL) -> Bool {
        guard let frag = url.fragment, !frag.isEmpty else { return false }
        let hash = "#" + frag
        guard let re = try? Regex("[#&]t=([A-Za-z0-9_-]+)"), let m = hash.firstMatch(of: re),
              m.output.count > 1, let sub = m.output[1].substring else { return false }
        guard let j = try? Self.decodeB64(String(sub)) else { return false }
        if j["sk"] == nil && j["kuro"] == nil { return false }
        var cur = (tokens ?? loadTokens())?.object ?? [:]
        for (k, v) in j.object ?? [:] where k == "sk" || k == "kuro" { cur[k] = v }
        saveTokens(.object(cur))
        return true
    }

    /// stamina.js fromPaste(s): two lines KUROBBS_TOKEN=… / KUROBBS_DID=… (as in ~/.config/ark/.env),
    /// or a whole JSON object.
    @discardableResult
    func fromPaste(_ s: String) throws -> JSONValue {
        let str = s.trimmingCharacters(in: .whitespacesAndNewlines)
        var j: JSONValue? = nil
        if str.hasPrefix("{") || str.hasPrefix("[") {
            j = try JSONValue.parse(str)
        } else {
            var kv: [String: String] = [:]
            let splitter = try Regex("\\r?\\n|[;,\\s]+(?=KUROBBS_)")
            let keyRe = try Regex("^\\s*(KUROBBS_TOKEN|KUROBBS_DID)\\s*[=:]\\s*(\\S+)")
            for line in str.split(separator: splitter) {
                if let m = line.firstMatch(of: keyRe), m.output.count > 2,
                   let k = m.output[1].substring, let v = m.output[2].substring {
                    kv[String(k)] = String(v)
                }
            }
            if let token = kv["KUROBBS_TOKEN"], let did = kv["KUROBBS_DID"] {
                j = .object(["kuro": .object(["token": .string(token), "did": .string(did)])])
            }
        }
        guard let j, j["sk"] != nil || j["kuro"] != nil else {
            throw AppError("没认出密钥：要 KUROBBS_TOKEN=… 和 KUROBBS_DID=… 两行")
        }
        var cur = (tokens ?? loadTokens())?.object ?? [:]
        for (k, v) in j.object ?? [:] { cur[k] = v }
        saveTokens(.object(cur))
        return j
    }

    /// stamina.js fromSnapshot(snap): adopts 森空岛 (`密钥.sk`) and 库街区 (`密钥.kuro`) sessions handed over by the machine; written only when newer/different.
    @discardableResult
    func fromSnapshot(_ snap: JSONValue?) -> Bool {
        guard let secrets = snap?["密钥"] else { return false }
        var cur = tokens ?? loadTokens()
        var updated = false

        if let sk = secrets["sk"], sk.object != nil, !(sk["错误"]?.truthy ?? false),
           let cred = sk["cred"], cred.truthy {
            // The same cred is no change only while the role it reads is the same too: a uid, efRole or efServer the machine
            // now hands over that differs from the kept one (another 终末地 role, a role read for the first time) is saved
            // (app-opt-round7-1108 R7-03, D-06; until then only a first efRole was).
            let sameSk = cur?["sk"]?["cred"] == cred && !["uid", "efRole", "efServer"].contains(where: { k in
                guard let v = sk[k], v.truthy else { return false }
                return cur?["sk"]?[k] != v
            })
            if !sameSk {
                cur = merged(cur, "sk", sk)
                invalidateSkRefreshCache()
                updated = true
            }
        }

        if let kuro = secrets["kuro"], kuro.object != nil, !(kuro["错误"]?.truthy ?? false),
           let token = kuro["token"], token.truthy {
            let oldKuro = cur?["kuro"]
            let sameTok = oldKuro?["token"] == token
            let sameDid = !(kuro["did"]?.truthy ?? false) || oldKuro?["did"] == kuro["did"]
            let sameMeta = !["roleId", "serverId"].contains(where: { k in
                guard let v = kuro[k], v.truthy else { return false }
                return oldKuro?[k] != v
            })
            if !(sameTok && sameDid && sameMeta) {
                var nextKuro = kuro.object ?? [:]
                // Preserve existing did when snapshot omits it so widget headers stay valid.
                if !(nextKuro["did"]?.truthy ?? false), let oldDid = oldKuro?["did"], oldDid.truthy {
                    nextKuro["did"] = oldDid
                }
                cur = merged(cur, "kuro", .object(nextKuro))
                updated = true
            }
        }

        if updated, let cur {
            saveTokens(cur)
        }
        return updated
    }

    func invalidateSkRefreshCache() {
        lastRefresh = nil
        inflightRefresh = nil
    }

    func skFreshAfter401(_ oldSk: JSONValue) async -> JSONValue? {
        invalidateSkRefreshCache()
        guard let fresh = await onAuth401?(), fresh.truthy else { return nil }
        return fresh
    }

    func kuroFreshAfter401(_ oldKuro: JSONValue) async -> JSONValue? {
        guard let fresh = await onKuroAuth401?(), fresh.truthy else { return nil }
        return fresh
    }

    func clear() {
        gen += 1
        invalidateSkRefreshCache()
        tokens = nil
        data = nil
        cached = false
        UserDefaults.standard.removeObject(forKey: Self.tokensKey)
        UserDefaults.standard.removeObject(forKey: Self.cacheKey)
    }

    func loadCache() {
        guard let raw = UserDefaults.standard.string(forKey: Self.cacheKey), let c = try? JSONValue.parse(raw),
              let d = c["data"], d.truthy, let r = try? JSONDecoder().decode(StaminaReading.self, from: d.encoded()) else { return }
        data = r
        at = 0
        takenMs = c["at"]?.strictNumber ?? 0
        cached = true
    }

    // MARK: 森空岛

    private static func skHTTPCheck(_ body: Data, _ status: Int) throws {
        guard (200..<300).contains(status) else {
            let j = try? JSONValue.parse(body)
            let msg = j?["message"]?.truthy == true ? j!["message"]!.jsString : ""
            let code = j?["code"].flatMap { safeInt($0.strictNumber) }
            // a 401 still there after skland() took the machine's newest session: said in words, not 「HTTP 401」 (12-06 21:34)
            let detail = status == 401 ? "森空岛登录过期，游戏机换新登录后自动恢复"
                : msg.isEmpty ? "森空岛 HTTP \(status)" : "森空岛 HTTP \(status)（\(msg)）"
            throw SklandHTTPError(status: status, code: code, detail: detail)
        }
    }

    private static func is401(_ error: Error) -> Bool {
        (error as? SklandHTTPError)?.status == 401
    }

    func skRefresh(_ sk: JSONValue, force: Bool = false) async throws -> SkTokenSkew {
        let cred = jsStr(sk["cred"])
        if !force, let c = lastRefresh, c.cred == cred, RecKit.mono() - c.at < Self.refreshReuseMs {
            return c.ts
        }
        if !force, let cur = inflightRefresh, cur.cred == cred {
            return try await cur.task.value
        }
        let capturedGen = gen
        let task = Task<SkTokenSkew, Error> { @MainActor [weak self] in
            guard let self else { throw CancellationError() }
            let (body, status) = try await self.fetch("\(Self.zonai)/web/v1/auth/refresh", "GET",
                                                      ["cred": cred, "dId": jsStr(sk["dId"])], nil, true)
            try Self.skHTTPCheck(body, status)
            let j = try JSONValue.parse(body)
            if let code = j["code"], code != .int(0) {
                throw AppError("森空岛刷新失败：" + (j["message"].map { $0.truthy ? $0.jsString : code.jsString } ?? code.jsString))
            }
            var skew = 0
            if let t = j["timestamp"], t.truthy, let ts = t.strictNumber, let ti = safeInt(ts) { skew = ti - nowSec() }
            let old = jsStr(sk["token"])
            let token = jsStr(j["data"]?["token"]).isEmpty ? old : jsStr(j["data"]?["token"])
            if token != old && capturedGen == self.gen && self.readGen == self.gen {
                var s = sk.object ?? [:]
                s["token"] = .string(token)
                self.saveTokens(self.merged(self.tokens, "sk", .object(s)))
            }
            let res = SkTokenSkew(token: token, skew: skew)
            if capturedGen == self.gen {
                self.lastRefresh = (cred: cred, ts: res, at: RecKit.mono())
            }
            return res
        }
        inflightRefresh = (cred: cred, task: task)
        defer {
            if inflightRefresh?.cred == cred { inflightRefresh = nil }
        }
        return try await task.value
    }

    /// A signed GET; `path` carries its own query, already encoded.
    func skGet(_ sk: JSONValue, _ ts: SkTokenSkew, _ path: String) async throws -> JSONValue {
        let stamp = String(nowSec() + ts.skew)
        let parts = path.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        let pathname = String(parts[0]), query = parts.count > 1 ? String(parts[1]) : ""
        let dId = jsStr(sk["dId"])
        let caJSON = "{\"platform\":\"3\",\"timestamp\":\(jsonQuote(stamp)),\"dId\":\(jsonQuote(dId)),\"vName\":\"1.0.0\"}"
        let secret = pathname + query + stamp + caJSON
        let sign = Hash.md5Hex(Array(Hash.hmacSHA256Hex(key: Array(ts.token.utf8), message: Array(secret.utf8)).utf8))
        let headers = ["cred": jsStr(sk["cred"]), "sign": sign, "platform": "3", "timestamp": stamp, "dId": dId, "vName": "1.0.0"]
        let (body, status) = try await fetch(Self.zonai + path, "GET", headers, nil, true)
        try Self.skHTTPCheck(body, status)
        let j = try JSONValue.parse(body)
        if let code = j["code"], code != .int(0) {
            throw AppError((j["message"]?.truthy == true ? j["message"]!.jsString : nil) ?? ("code " + code.jsString))
        }
        if let d = j["data"], d.truthy { return d }
        return .object([:])
    }

    func skland(_ sk: JSONValue, allowRetry: Bool = true) async -> (GameStamina, GameStamina) {
        var ts: SkTokenSkew
        do { ts = try await skRefresh(sk) } catch {
            if allowRetry, Self.is401(error), let fresh = await skFreshAfter401(sk) {
                return await skland(fresh, allowRetry: false)
            }
            let e = GameStamina(error: Live.why(error))
            return (e, e)
        }
        func signedGet(_ path: String) async throws -> JSONValue {
            do {
                return try await skGet(sk, ts, path)
            } catch {
                guard Self.is401(error) else { throw error }
                // 签名 token 刚被并发/远端刷新轮换时，强制重拉一次 /auth/refresh 再重试本接口
                invalidateSkRefreshCache()
                ts = try await skRefresh(sk, force: true)
                return try await skGet(sk, ts, path)
            }
        }
        var ark: GameStamina
        var hit401 = false
        do {
            guard sk["uid"]?.truthy == true else { throw AppError("密钥串里没有明日方舟的 uid") }
            let d = try await signedGet("/api/v1/game/player/info?uid=\(encodeURIComponent(jsStr(sk["uid"])))")
            let ap = d["status"]?["ap"] ?? .object([:])
            ark = Self.arknightsLive(ap, nowSec: Double(nowSec() + ts.skew))
        } catch {
            if Self.is401(error) { hit401 = true }
            ark = GameStamina(error: Live.why(error))
        }
        var ef: GameStamina
        do {
            guard sk["efRole"]?.truthy == true else { throw AppError("密钥串里没有终末地的角色") }
            let server = jsStr(sk["efServer"]).isEmpty ? "1" : jsStr(sk["efServer"])
            let d = try await signedGet("/api/v1/game/endfield/card/detail?roleId=\(encodeURIComponent(jsStr(sk["efRole"])))&serverId=\(encodeURIComponent(server))")
            ef = Self.endfieldFromDungeon(d["detail"]?["dungeon"] ?? .object([:]))
        } catch {
            if Self.is401(error) { hit401 = true }
            ef = GameStamina(error: Live.why(error))
        }
        if hit401, allowRetry, let fresh = await skFreshAfter401(sk) {
            return await skland(fresh, allowRetry: false)
        }
        return (ark, ef)
    }

    /// Real sample (2026-09-15, player/info): ap = {current: 2, max: 210, lastApAddTime, completeRecoveryTime}.
    /// `current` is the count at lastApAddTime and 森空岛 never moves it, so the live value is derived:
    /// one point per 6 minutes, capped at max.
    nonisolated static func arknightsLive(_ ap: JSONValue, nowSec: Double) -> GameStamina {
        guard let cur = ap["current"]?.strictNumber, let top = ap["max"]?.strictNumber else {
            return GameStamina(error: "森空岛没给理智")
        }
        var live = cur
        if let last = ap["lastApAddTime"]?.strictNumber, last > 0, nowSec > last {
            live = min(top, cur + ((nowSec - last) / 360).rounded(.down))
        }
        var o = GameStamina(current: safeInt(live), max: safeInt(top))
        if live < top, let full = ap["completeRecoveryTime"], full.truthy { o.fullAt = stampFrom(full.strictNumber) }
        return o
    }

    /// Real sample (2026-09-15, card/detail): dungeon = {"curStamina": "179", "maxTs": "1789490362", "maxStamina": "360"}
    /// (strings). Read those three names first; if they change, recognise by meaning; else list the names seen.
    /// Keys are taken in sorted order (a Swift dictionary has no insertion order).
    nonisolated static func endfieldFromDungeon(_ dg: JSONValue) -> GameStamina {
        let obj = dg.object ?? [:]
        let keys = obj.keys.sorted()
        if keys.isEmpty { return GameStamina(error: "森空岛没给终末地的理智") }
        func num(_ v: JSONValue?) -> Double? { v?.strictNumber }
        func has(_ k: String, _ words: [String]) -> Bool {
            let l = k.lowercased()
            return words.contains { l.contains($0) }
        }
        var cur = num(obj["curStamina"]), top = num(obj["maxStamina"]), full = num(obj["maxTs"])
        if cur == nil || top == nil {
            let cands = keys.filter { has($0, ["stamina", "ap", "sanity", "energy", "power"]) && num(obj[$0]) != nil }
            let big = cands.filter { has($0, ["max", "limit"]) }, small = cands.filter { !has($0, ["max", "limit"]) }
            if cur == nil, !small.isEmpty { cur = small.compactMap { num(obj[$0]) }.min() }
            if top == nil, !big.isEmpty { top = big.compactMap { num(obj[$0]) }.max() }
            if full == nil, let k = keys.first(where: { has($0, ["ts", "time", "recover", "full"]) && (num(obj[$0]) ?? 0) > 1e9 }) {
                full = num(obj[k])
            }
        }
        guard let c = cur else { return GameStamina(error: "终末地的理智没认出来：" + keys.prefix(6).joined(separator: "、")) }
        var o = GameStamina(current: safeInt(c), max: safeInt(top))
        if let f = full, f != 0, c < (top ?? .infinity) { o.fullAt = stampFrom(f) }
        return o
    }

    // MARK: 库街区

    func kuroPost(_ path: String, _ headers: [String: String], _ data: [(String, String)]) async throws -> JSONValue {
        var h = ["source": "android", "version": "3.1.3", "Content-Type": "application/x-www-form-urlencoded; charset=utf-8"]
        for (k, v) in headers { h[k] = v }
        let (body, status) = try await fetch(Self.kuroBase + path, "POST", h, Data(formEncode(data).utf8), false)
        guard (200..<300).contains(status) else {
            let detail = status == 401 ? Self.kuroAuthExpiredText : "库街区 HTTP \(status)"
            throw KuroHTTPError(httpStatus: status, apiCode: nil, detail: detail)
        }
        let j = try JSONValue.parse(body)
        if !(j["success"]?.truthy ?? false) || j["code"] != .int(200) {
            let apiCode = j["code"].flatMap { safeInt($0.strictNumber) }
            let msg = [j["msg"], j["message"]].compactMap { $0 }.first(where: { $0.truthy })?.jsString
            let isExpired = status == 401 || apiCode == 220
            let detail = isExpired ? Self.kuroAuthExpiredText : (msg ?? ("code " + (j["code"]?.jsString ?? "undefined")))
            throw KuroHTTPError(httpStatus: status, apiCode: apiCode, detail: detail)
        }
        var d = j["data"] ?? .null
        if case .string(let s) = d, let parsed = try? JSONValue.parse(s) { d = parsed }
        return d
    }

    func kuro(_ k: JSONValue, allowRetry: Bool = true) async -> WuwaStamina {
        do {
            var roleId = jsStr(k["roleId"]), serverId = jsStr(k["serverId"])
            if roleId.isEmpty {
                let roles = try await kuroPost("/gamer/role/list", ["token": jsStr(k["token"]), "devCode": jsStr(k["did"])], [("gameId", "3")])
                guard let w = (roles.array ?? []).first(where: { $0["gameId"]?.strictNumber == 3 }) else {
                    throw AppError("库街区账号下没有鸣潮角色")
                }
                let rawRole: String
                if let s = w["roleId"]?.string, !s.isEmpty {
                    rawRole = s
                } else if let n = safeInt(w["roleId"]?.strictNumber) {
                    rawRole = String(n)
                } else {
                    throw AppError("库街区没返回角色 ID")
                }
                roleId = rawRole
                serverId = jsStr(w["serverId"])
                var kk = k.object ?? [:]
                kk["roleId"] = .string(roleId)
                kk["serverId"] = .string(serverId)
                if readGen == gen { saveTokens(merged(tokens, "kuro", .object(kk))) }
            }
            // getData is the widget's cached copy (cheap, never rate-limited); refresh makes 库街区 pull the game
            // again and answers 「操作频繁」 when asked a few times in a row. Read the cache; only if it is older
            // than ten minutes ask for a refresh, and keep the cache when rate-limited.
            let args = [("gameId", "3"), ("serverId", serverId), ("roleId", roleId), ("type", "1"), ("sizeType", "1")]
            let hdr = ["token": jsStr(k["token"]), "did": jsStr(k["did"])]
            var w = try await kuroPost("/gamer/widget/game3/getData", hdr, args)
            // ntfy's clock, as every other age here (Relay.serverNowMs): 库街区's serverTime and the full-time stamp are a
            // server's, which a phone clock that is off misread (app-opt-round7-1108 R7-03, D-19).
            let now = Relay.shared.serverNowMs() / 1000
            let age: Double = w["serverTime"]?.strictNumber.map { now - $0 } ?? .infinity
            if age > 600 {
                do {
                    w = try await kuroPost("/gamer/widget/game3/refresh", hdr, args)
                } catch {
                    let msg = errorMessage(error)
                    logger.info("kuro refresh skipped, using cached getData: \(msg)")
                    if let ke = error as? KuroHTTPError, ke.isAuthExpired {
                        throw error
                    }
                }
            }
            let e = w["energyData"] ?? .object([:]), st = w["storeEnergyData"] ?? .object([:])
            let wk = w["weeklyData"] ?? .object([:]), lv = w["livenessData"] ?? .object([:])
            guard let cur = e["cur"]?.strictNumber, let total = e["total"]?.strictNumber else {
                throw AppError("库街区没给波片：" + (w.object?.keys.sorted().prefix(6).joined(separator: "、") ?? ""))
            }
            // The live count follows from the full-time stamp (1 波片 per 6 min), so a cached copy still shows the right number now.
            let full = e["refreshTimeStamp"]?.strictNumber ?? 0
            let live: Double = full > now ? Swift.max(cur, total - ((full - now) / 360).rounded(.up)) : (full > 0 ? total : cur)
            func int(_ v: JSONValue?) -> Int? { safeInt(v?.strictNumber) }
            let shown = Swift.min(total, live)
            var o = WuwaStamina(waveplates: safeInt(shown), max: safeInt(total),
                                reserve: int(st["cur"]), reserveMax: int(st["total"]),
                                weekly: int(wk["cur"]), weeklyMax: int(wk["total"]),
                                activity: int(lv["cur"]), activityMax: int(lv["total"]))
            if full > now && live < total { o.fullAt = stampFrom(full) }
            return o
        } catch {
            if allowRetry, let ke = error as? KuroHTTPError, ke.isAuthExpired,
               let fresh = await kuroFreshAfter401(k) {
                return await kuro(fresh, allowRetry: false)
            }
            return WuwaStamina(error: Live.why(error))
        }
    }

    // MARK: entry

    /// One read. `force` skips the one-minute reuse. Same shape as the machine snapshot's object.
    @discardableResult
    func refresh(force: Bool = false) async -> StaminaReading? {
        guard let t = tokens ?? loadTokens() else { return nil }
        if !force, data != nil, nowMs() - at < Self.minGapMs { return data }
        // a forced read during a running one: the running one may have started on the old tokens (a link taken just
        // as the app came to the front, while the 森空岛-only read was out: 波片 stayed 「没配库街区」, ark37 10-03)
        if busy { if force { again = true }; return data }
        busy = true
        readGen = gen
        let sk = t["sk"].flatMap { $0.truthy ? $0 : nil }
        let ku = t["kuro"].flatMap { $0.truthy ? $0 : nil }
        async let skPart: (GameStamina, GameStamina) = sk != nil ? skland(sk!)
            : (GameStamina(error: "没配森空岛"), GameStamina(error: "没配森空岛"))
        async let wwPart: WuwaStamina = ku != nil ? kuro(ku!) : WuwaStamina(error: "没配库街区")
        let (s, ww) = await (skPart, wwPart)
        guard readGen == gen else {   // 「清除密钥」 while it was out
            busy = false
            if again {   // new tokens pasted after the clear asked for a read meanwhile
                again = false
                return await refresh(force: true)
            }
            return nil
        }
        let c = Calendar.current.dateComponents([.hour, .minute], from: Date())
        let reading = StaminaReading(arknights: s.0, endfield: s.1, wuwa: ww, takenAt: "\(pad2(c.hour ?? 0)):\(pad2(c.minute ?? 0))")
        data = reading
        at = nowMs()
        takenMs = at
        cached = false
        // a read where every game failed (no network, a server error page) does not replace the last good one stored
        // for the next open (edge audit 7)
        let allFailed = s.0.error != nil && s.1.error != nil && ww.error != nil
        if allFailed {
            err = [s.0.error, s.1.error, ww.error].compactMap { $0 }.first ?? "没读到"
        } else {
            err = ""
        }
        if !allFailed, let d = try? JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(reading)) {
            let c: JSONValue = .object(["at": .double(at), "data": d])
            UserDefaults.standard.set(c.encodedString(), forKey: Self.cacheKey)
        }
        busy = false
        if again {
            again = false
            return await refresh(force: true)
        }
        return reading
    }

    /// Which accounts are configured, e.g. "森空岛、库街区".
    func status() -> String {
        guard let t = tokens ?? loadTokens() else { return "" }
        return [t["sk"]?.truthy == true ? "森空岛" : "", t["kuro"]?.truthy == true ? "库街区" : ""]
            .filter { !$0.isEmpty }.joined(separator: "、")
    }
}

// MARK: - Hashes

/// Native digests (CryptoKit on Apple; Android JDK MessageDigest / Mac via CryptoBridge.kt).
enum Hash {
#if os(Android)
    struct Hooks {
        let md5Hex: (String) -> String
        let sha256Hex: (String) -> String
        let hmacSHA256Hex: (String, String) -> String
    }

    nonisolated(unsafe) static var hooks: Hooks?
#endif

    static func hex(_ bytes: [UInt8]) -> String {
        let digits = Array("0123456789abcdef")
        var s = ""
        for b in bytes { s.append(digits[Int(b >> 4)]); s.append(digits[Int(b & 15)]) }
        return s
    }

#if !os(Android)
    static func md5Hex(_ message: [UInt8]) -> String {
        hex(Array(Insecure.MD5.hash(data: Data(message))))
    }

    static func sha256(_ message: [UInt8]) -> [UInt8] {
        Array(SHA256.hash(data: Data(message)))
    }

    static func hmacSHA256Hex(key: [UInt8], message: [UInt8]) -> String {
        let mac = HMAC<SHA256>.authenticationCode(for: Data(message), using: SymmetricKey(data: Data(key)))
        return hex(Array(mac))
    }
#else
    private static func fromHex(_ s: String) -> [UInt8] {
        let chars = Array(s.utf8)
        var out: [UInt8] = []
        out.reserveCapacity(chars.count / 2)
        var i = 0
        while i + 1 < chars.count {
            guard let hi = hexVal(chars[i]), let lo = hexVal(chars[i + 1]) else {
                preconditionFailure("CryptoBridge returned invalid hex")
            }
            out.append((hi << 4) | lo)
            i += 2
        }
        return out
    }

    private static func hexVal(_ c: UInt8) -> UInt8? {
        switch c {
        case 48...57: return c - 48
        case 97...102: return c - 87
        case 65...70: return c - 55
        default: return nil
        }
    }

    static func md5Hex(_ message: [UInt8]) -> String {
        guard let h = hooks else { preconditionFailure("CryptoBridge not registered") }
        return h.md5Hex(Data(message).base64EncodedString())
    }

    static func sha256(_ message: [UInt8]) -> [UInt8] {
        guard let h = hooks else { preconditionFailure("CryptoBridge not registered") }
        return fromHex(h.sha256Hex(Data(message).base64EncodedString()))
    }

    static func hmacSHA256Hex(key: [UInt8], message: [UInt8]) -> String {
        guard let h = hooks else { preconditionFailure("CryptoBridge not registered") }
        return h.hmacSHA256Hex(Data(key).base64EncodedString(), Data(message).base64EncodedString())
    }
#endif
}
