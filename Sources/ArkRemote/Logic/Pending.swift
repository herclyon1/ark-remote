// Ported from maa-automation/web/pending.js
//
// Changes sent to the machine that have no receipt yet. 2026-09-13, the user, on changing a setting while
// the machine was off: nothing showed it had worked, it felt like a silent failure. The 5-second notice
// vanished and render() wrote the machine's last reported (old) value back into the control, so the
// change looked like it bounced back. Every sent change is kept here (UserDefaults, survives restarts);
// the control shows the sent value with 「已寄出 HH:MM，等机器开机」 under its row; when the machine reports a
// state **newer than the send**, each item is checked: value matches = applied, struck off; mismatch =
// red 「机器上报的还是旧值，这项没生效」 with 「再发一次」.
//
// Third state (2026-09-18, the user wanted all three texts): a matched item shows 「已应用 HH:MM」 under
// its control for one day.
//
// Not ported: the DOM part of applyPending (writing values back into inputs, pick buttons, pills, boxes,
// appending the tag element, the #pendbar markup and its xmark icon). The page reads `shownValue(for:)`,
// `tag(for:editing:)` and `bar` instead and draws them.

import Foundation
import Observation
import SkipFuse   // @Observable types only drive the Android UI with SkipFuse imported

/// One sent change waiting for the machine's receipt (pending.js `pending[id]`).
/// src: "mas" (set_config script/path), "master" (set_master game/path), "relay" (the exact `body` sent) or "wb"
/// (鸣潮 周本 「打第几个」: the weekly_boss `body` as sent, view.js:2992-2997).
struct PendingEdit: Codable, Sendable, Equatable {
    var label: String
    var src: String
    /// set_config script or set_master game; empty for relay switches.
    var owner: String = ""
    var path: String = ""
    var from: JSONValue? = nil
    var to: JSONValue
    /// Seconds.
    var sentAt: Int
    var resentAt: Int? = nil
    /// The `at` of the state that still reported another value.
    var mismatchAt: Int? = nil
    /// That value was neither the one sent nor the one it replaced (`from`): changed after it, by another phone or the
    /// machine. Optional so a record stored before it still decodes.
    var elsewhere: Bool? = nil
    /// relay switches and 周本: the command body as sent, resent as is.
    var body: JSONValue? = nil
    /// Exact client command id stamped by Relay.send (matched against relay receipt `cmd_id` when present).
    var cmdId: String? = nil
}

/// A change whose receipt matched (pending.js `acked[id]`): shown as 「已应用 HH:MM」 for a day.
struct AckedEdit: Codable, Sendable, Equatable {
    var at: Int
    var label: String
}

/// The small line under a control (where Messages puts 「Delivered」).
enum PendingTag: Sendable, Equatable {
    /// 「已寄出 HH:MM · 机器开机后生效」, 「排队中 · 跑完执行」 (the relay holds it until the run ends, D207), or past 10 h
    /// 「没回执 · 已寄出 HH:MM」 (class "sent"; that one also gets 「再发一次」: `Pending.staleResendKey(for:)`).
    case sent(text: String)
    /// 「没生效 · 机器 HH:MM 报的还是「…」」 plus a 「再发一次」 button for `key` (class "sent bad").
    case mismatch(text: String, key: String)
    /// 「已应用 HH:MM」 (class "sent ok").
    case applied(text: String)
}

/// The #pendbar line: text, whether any item was refused (the red xmark), and the 「不等了，清掉」 button.
struct PendingBar: Sendable, Equatable {
    let text: String
    let hasMismatch: Bool
    /// What the button does: the phone stops showing the progress; the order is not taken back (it said 「不等了，清掉」,
    /// which read as undoing the change).
    static let clearLabel = "不再显示进度"
    static let clearNote = "改动已经寄出，照样会生效，只是这台手机不再显示进度。"
}

@MainActor @Observable final class Pending {
    static let shared = Pending()

    static let pendingKey = "ark-remote-pending"
    static let ackedKey = "ark-remote-acked"

    /// id -> sent change.
    var items: [String: PendingEdit] = [:]
    /// id -> applied change (one day).
    var acked: [String: AckedEdit] = [:]
    /// The value of every field on the machine at the last render: id -> value. The page's render sets it,
    /// then calls `reconcile()`.
    var liveVals: [String: JSONValue] = [:]

    @ObservationIgnored let relay: Relay
    /// Keys whose 「再发一次」 is out: a second tap meanwhile sent a 周本 / skip twice (edge audit 16).
    @ObservationIgnored private var resending: Set<String> = []

    init(relay: Relay = .shared) {
        self.relay = relay
        let d = UserDefaults.standard
        if let raw = d.string(forKey: Self.pendingKey), let data = raw.data(using: .utf8),
           let v = try? JSONDecoder().decode([String: PendingEdit].self, from: data) {
            items = v
        }
        if let raw = d.string(forKey: Self.ackedKey), let data = raw.data(using: .utf8),
           let v = try? JSONDecoder().decode([String: AckedEdit].self, from: data) {
            acked = v
        }
    }

    func savePending() {
        if let data = try? JSONEncoder().encode(items) {
            UserDefaults.standard.set(String(decoding: data, as: UTF8.self), forKey: Self.pendingKey)
        }
    }

    func saveAcked() {
        if let data = try? JSONEncoder().encode(acked) {
            UserDefaults.standard.set(String(decoding: data, as: UTF8.self), forKey: Self.ackedKey)
        }
    }

    /// Records a change that was just sent (the save flow in view.js writes `pending[id] = {...}`).
    func add(_ key: String, _ edit: PendingEdit) {
        items[key] = edit
        savePending()
    }

    /// pending.js sameVal(a, b): a multi-input object compares only the boxes that were sent;
    /// arrays compare as sorted string lists; anything else as JS `String(x ?? "")`.
    nonisolated static func sameVal(_ a: JSONValue?, _ b: JSONValue?) -> Bool {
        func str(_ x: JSONValue?) -> String {
            guard let x, !x.isNull else { return "" }
            return x.jsString
        }
        func list(_ x: JSONValue?) -> [String] {
            guard let x, !x.isNull else { return [] }
            if let arr = x.array { return arr.map { $0.jsString } }
            return [x.jsString]
        }
        if let bo = b?.object {
            let ao = a?.object ?? [:]
            return bo.allSatisfy { k, x in str(ao[k]) == str(x) }
        }
        if a?.array != nil || b?.array != nil {
            return list(a).sorted() == list(b).sorted()
        }
        return str(a) == str(b)
    }

    /// `new Date(ts * 1000).toTimeString().slice(0, 5)`.
    nonisolated static func hhmm(_ ts: Int) -> String { clockHHMM(ms: Double(ts) * 1000) }

    // MARK: applyPending (state only)

    /// The value the control should show: the sent value while the change waits, unless the user is
    /// editing the field again (`key in edits`). nil = show the machine's value.
    func shownValue(for key: String, editing: Bool = false) -> JSONValue? {
        guard !editing, let p = items[key] else { return nil }
        return p.to
    }

    /// The tag under a row, or nil. `editing` = the field has an unsaved edit (view.js `key in edits`).
    func tag(for key: String, editing: Bool = false) -> PendingTag? {
        if let p = items[key] {
            if let mm = p.mismatchAt {
                // no 「再发一次」 here: a tap put this older change back over the newer one (edge audit 13)
                if p.elsewhere == true {
                    return .sent(text: "机器 \(Self.hhmm(mm)) 报的是「\(valueLabel(p, liveVals[key]))」，别处改过")
                }
                return .mismatch(text: "没生效 · 机器 \(Self.hhmm(mm)) 报的还是「\(valueLabel(p, liveVals[key]))」", key: key)
            }
            let at = p.resentAt ?? p.sentAt
            // D207: the relay took it and runs it after the running game/shift; grey, no 「再发一次」 (staleResendKey).
            // Show the relay's per-game receipt text when present (e.g. 「明日方舟」还在跑，排队等它跑完执行).
            if let qText = queuedDisplayText(for: p) { return .sent(text: qText) }
            // sent while the machine was off past ntfy's 12 h: the machine will never read it (relay.信箱空窗); 「再发一次」
            // at once (staleResendKey) instead of 「已寄出 · 机器开机后生效」 until the 10 h mark
            if isLost(p) { return .sent(text: Self.lostText) }
            // pending.js:58-59: past 10 h the mailbox (12 h) may have dropped it; resent only by a tap, never automatically
            if Self.isStale(p) { return .sent(text: "没回执 · 已寄出 \(Self.hhmm(at))") }
            // the row says when; what happens next is the line under the title (bar), said once
            return .sent(text: "已寄出 \(Self.hhmm(at))")
        }
        if editing { return nil }
        guard let a = acked[key], nowSec() - a.at <= 24 * 3600 else { return nil }
        return .applied(text: "已应用 \(Self.hhmm(a.at))")
    }

    private static let procToScript: [String: String] = [
        "MAA": "MAA", "dnplayer": "MAA",
        "MaaEnd": "MaaEnd", "Endfield": "MaaEnd",
        "OK-WW": "OK-WW", "ok-ww": "OK-WW", "Client-Win64-Shipping": "OK-WW", "Wuthering Waves": "OK-WW",
    ]

    /// Authoritative currently-running scripts & queue, using the same COS heartbeat freshness priority as StatusMapping.
    func runningContext() -> (scripts: Set<String>, queue: String?) {
        let live = Live.shared
        let snapAt = relay.snapAt ?? 0
        let fresh = relay.snapAt.map { relay.serverNowMs() / 1000 - Double($0) < Live.freshMs / 1000 } ?? false
        if live.alive && live.hbRunAt >= snapAt && live.hbRunAt > 0 {
            if let run = live.hbRun, let sc = run["script"]?.string, !sc.isEmpty {
                let q = run["queue"]?.string.flatMap { $0.isEmpty ? nil : $0 }
                return ([Self.procToScript[sc] ?? sc], q)
            }
            return ([], nil)
        }
        guard (live.alive || fresh) && fresh else { return ([], nil) }
        var scripts = Set<String>()
        var queue: String? = nil
        if let cur = relay.snap?["run"]?["当前"] {
            if let sc = cur["script"]?.string, !sc.isEmpty { scripts.insert(Self.procToScript[sc] ?? sc) }
            if let q = cur["queue"]?.string, !q.isEmpty { queue = q }
        }
        for n in (relay.snap?["run"]?["在跑的"]?.array ?? []).compactMap({ $0.string }) {
            if let mapped = Self.procToScript[n] { scripts.insert(mapped) }
        }
        return (scripts, queue)
    }

    /// The game script a PendingEdit targets ("MAA" / "MaaEnd" / "OK-WW"), or nil for shift/machine switches.
    nonisolated static func targetScript(of p: PendingEdit) -> String? {
        switch p.src {
        case "master", "mas":
            let o = p.owner.trimmingCharacters(in: .whitespacesAndNewlines)
            if let mapped = statusOwnerOf[o] { return mapped }
            return o.isEmpty ? nil : o
        case "wb":
            return "OK-WW"
        default:
            return nil
        }
    }

    /// Actions the relay executes immediately even while a script is running (channel.py).
    private nonisolated static let immediateRelayActions: Set<String> = [
        "skip_shutdown", "debug_mode", "alarm_hold", "echo_farm_stop", "echo_farm_until", "monthcard", "tacet_shots",
    ]

    /// Whether `p` targets a game or shift currently running on the machine (non-running games apply immediately).
    func blockedByRunning(_ p: PendingEdit) -> Bool {
        let ctx = runningContext()
        guard !ctx.scripts.isEmpty else { return false }
        if let sc = Self.targetScript(of: p) {
            return ctx.scripts.contains(sc)
        }
        if p.src == "relay" {
            let action = p.body?["action"]?.string ?? ""
            if Self.immediateRelayActions.contains(action) { return false }
            if action == "skip_today" || action == "unskip_today" {
                guard let runningQ = ctx.queue, let targetQ = p.body?["queue"]?.string, !targetQ.isEmpty else { return true }
                return statusCanonicalQueue(targetQ) == statusCanonicalQueue(runningQ)
            }
        }
        return true
    }

    /// Per-item wait wording: edits to a non-running game apply immediately even while another game runs.
    func waitNote(for edits: [PendingEdit]) -> String {
        let fresh = relay.snapAt.map { relay.serverNowMs() / 1000 - Double($0) < Live.freshMs / 1000 } ?? false
        guard Live.shared.alive || fresh else { return "开机后生效" }
        let ctx = runningContext()
        guard !ctx.scripts.isEmpty else { return "几秒内生效" }
        let blocked = edits.filter { blockedByRunning($0) }
        if !edits.isEmpty && blocked.isEmpty { return "几秒内生效" }
        if !edits.isEmpty && blocked.count < edits.count { return "非在跑游戏几秒内生效，在跑游戏跑完再生效" }
        if ctx.scripts.count == 1, let sc = ctx.scripts.first {
            let name = StatusData.ownerName[sc] ?? sc
            return "「\(name)」跑完再生效"
        }
        return "跑完再生效"
    }

    /// What happens to the currently waiting changes now.
    var waitNote: String { waitNote(for: Array(items.values)) }

    /// pending.js:58: no receipt for more than 10 h since the last send (the resend when there is one).
    nonisolated static func isStale(_ p: PendingEdit) -> Bool {
        p.mismatchAt == nil && nowSec() - (p.resentAt ?? p.sentAt) > 10 * 3600
    }

    /// The key for the 「再发一次」 button under a 「没回执 · 已寄出 HH:MM」 line (pending.js:59 `data-again`), or nil.
    /// That line is a `.sent` tag (grey, class "sent", not "sent bad"), so the page asks for the button here.
    func staleResendKey(for key: String) -> String? {
        guard let p = items[key], Self.isStale(p) || isLost(p), !isQueued(p) else { return nil }
        return key
    }

    // MARK: the mailbox window a long power-off could not read (relay.信箱空窗)

    /// 「机器关机超过 12 小时，这条没收到」 under a change, or the one-shot order, sent inside such a window.
    static let lostText = "机器关机超过 12 小时，这条没收到"

    /// relay.信箱空窗 of the state (maa-automation relay/ark_relay/phone.py, relay-phone-1007 0223741d): each boot that came
    /// more than 12 h after the mailbox was last read records [从, 到] (unix s, ntfy's / the machine's clock), the span whose
    /// messages ntfy had dropped before the boot read ("cache-duration: defines the duration for which messages are stored
    /// in the cache (default is 12h).", https://docs.ntfy.sh/config/). An older relay sends none: nothing is lost then.
    var blindWindows: [(from: Double, to: Double)] {
        (relay.snap?["relay"]?["信箱空窗"]?.array ?? []).compactMap { w in
            guard let f = w["从"]?.strictNumber, let t = w["到"]?.strictNumber else { return nil }
            return (f, t)
        }
    }

    /// Whether a send at `sentAt` (this phone's clock, seconds) fell in a window the machine could not read. The windows
    /// are on ntfy's / the machine's clock, so the send is moved to ntfy's (clockSkewMs, as in reconcile).
    func lostInMailbox(sentAt: Int) -> Bool {
        Self.inBlind(Double(sentAt) + relay.clockSkewMs / 1000, windows: blindWindows)
    }

    /// The change's last (re)send fell in such a window.
    func isLost(_ p: PendingEdit) -> Bool {
        p.mismatchAt == nil && lostInMailbox(sentAt: p.resentAt ?? p.sentAt)
    }

    nonisolated static func inBlind(_ t: Double, windows: [(from: Double, to: Double)]) -> Bool {
        windows.contains { t >= $0.from && t <= $0.to }
    }

    /// Drops 「已应用」 marks older than a day (applyPending does it while painting).
    func pruneAcked() {
        let stale = acked.filter { nowSec() - $0.value.at > 24 * 3600 }.map { $0.key }
        guard !stale.isEmpty else { return }
        for k in stale { acked[k] = nil }
        saveAcked()
    }

    /// The #pendbar line; nil hides the bar.
    var bar: PendingBar? {
        let n = items.count
        guard n > 0 else { return nil }
        // Only genuine machine rejections turn the bar red; `elsewhere == true` was changed elsewhere (shown grey, no resend).
        let bad = items.values.filter { $0.mismatchAt != nil && $0.elsewhere != true }.count
        let elsewhere = items.values.filter { $0.mismatchAt != nil && $0.elsewhere == true }.count
        let lost = items.values.filter { isLost($0) }.count
        let active = items.values.filter { $0.mismatchAt == nil && !isLost($0) }
        let queuedTexts = active.compactMap { queuedDisplayText(for: $0) }
        let text: String
        if bad > 0 {
            text = "\(bad) 项改动机器没接受（见红字）" + (n - bad > 0 ? "，另 \(n - bad) 项还在等回执" : "")
        } else if lost > 0 {
            text = "\(lost) 项改动机器没收到（关机超过 12 小时），要的话点「再发一次」"
                + (n - lost > 0 ? "，另 \(n - lost) 项还在等回执" : "")
        } else if elsewhere > 0 {
            text = "\(elsewhere) 项改动已在别处修改" + (n - elsewhere > 0 ? "，另 \(n - elsewhere) 项还在等回执" : "")
        } else if queuedTexts.count == n {
            let unique = Set(queuedTexts)
            if unique.count == 1, let only = unique.first {
                text = only == Self.queuedText ? "\(n) 项改动\(Self.queuedText)"
                    : (n == 1 ? only : "\(n) 项改动 · \(only)")
            } else {
                text = "\(n) 项改动\(Self.queuedText)"
            }
        } else if !queuedTexts.isEmpty {
            let rest = active.filter { !isQueued($0) }
            text = "\(queuedTexts.count) 项排队中，另 \(rest.count) 项已寄出 · \(waitNote(for: rest))"
        } else {
            text = "\(n) 项改动已寄给机器 · \(waitNote(for: active))"
        }
        return PendingBar(text: text, hasMismatch: bad > 0)
    }

    /// 「不等了，清掉」.
    func clearAll() {
        items = [:]
        savePending()
    }

    // MARK: reconcile / resend

    /// The machine reported a state newer than the send: check each item against it.
    func reconcile() {
        pruneAcked()   // nothing else called it: acked only grew, and every save wrote all of it (edge audit 27)
        guard let at = relay.snapAt, at != 0 else { return }
        var changed = false
        for (key, p) in items {
            // sentAt is this phone's clock, `at` the machine's: compare on ntfy's (Relay.clockSkewMs, edge audit 3).
            // A state of the send's own second counts (`<`, not `<=`): sentAt is taken before the POST (R7-01) and a
            // machine that answers within that second stamps the same second, which `<=` skipped - the race R7-01 is
            // about, only moved one second (app-opt-round7-1108). Such a state can only clear the change when it shows
            // the value sent, and say 「没生效」 only with a receipt of this send (machineActed).
            if Double(at) < Double(p.resentAt ?? p.sentAt) + relay.clockSkewMs / 1000 { continue }
            guard let live = liveVals[key] else { continue }   // this state does not carry the field; wait for the next
            if Self.sameVal(live, p.to) {
                items[key] = nil
                changed = true
                acked[key] = AckedEdit(at: at, label: p.label)
                saveAcked()
                // pending.js:101 「「X」已生效」: the status line under the tab titles (Pages/Shell/Feedback.swift); the row
                // itself says 「已应用 HH:MM」
                Feedback.status("「\(p.label)」已生效")
            } else if p.mismatchAt != at && machineActed(on: p) {
                items[key]?.mismatchAt = at
                items[key]?.elsewhere = p.from.map { !Self.sameVal(live, $0) }
                changed = true
            }
        }
        if changed { savePending() }
    }

    /// Whether this state can say a change did not take: the machine has a receipt of the change's action sent at or after
    /// its (re)send (relay.最近指令, modes.py add_receipt). A newer state alone is no proof (审查 B5): the boot state goes out
    /// before the backlog runs (boot_stages.py:688, then 689-694 one state after it), so every change made while the machine
    /// was off read 「没生效」 for that first state — and stayed red when the second did not get out; a state pushed while
    /// the order still waits (an order sent during a run) is the same. The receipt is written before the state after the
    /// order (boot_stages.py:615, then :621). `sent` is the envelope's ts, taken just before the POST on ntfy's clock
    /// (Net.send), while sentAt is taken after it on the phone's, so the minute compared is that of sentAt moved to ntfy's
    /// clock (clockSkewMs) − 60 s. A receipt without
    /// `sent` (an older relay) counts by `at`, which is never before its send. A match only ever clears an item, so a
    /// matching value is taken as applied without a receipt, as before.
    ///
    /// A queued receipt (D207: modes.py add_receipt `queued`, boot_stages.py:643, written when the order arrives during a
    /// run) is no such proof: the order has not run yet, and its value would read 「没生效」 against the state until the
    /// final receipt — same action and `sent`, no `queued` — comes.
    func machineActed(on p: PendingEdit) -> Bool {
        receipts(for: p).contains { $0["queued"]?.truthy != true }
    }

    /// Fallback label when a queued receipt carries no per-game text.
    static let queuedText = "排队中 · 跑完执行"

    /// The active queued receipt for `p` (queued == true with no matching final receipt yet), or nil.
    func queuedReceipt(for p: PendingEdit) -> JSONValue? {
        let rs = receipts(for: p)
        return rs.last { q in
            guard q["queued"]?.truthy == true else { return false }
            return !rs.contains { $0["queued"]?.truthy != true && Self.sameSend($0, q) }
        }
    }

    /// D207: the relay queued this change behind the running game/shift — a queued receipt with no final receipt yet.
    func isQueued(_ p: PendingEdit) -> Bool {
        queuedReceipt(for: p) != nil
    }

    /// Per-item queued display text: prefers the relay receipt's specific per-game wording (e.g. 「明日方舟」还在跑，排队等它跑完执行)
    /// and falls back to `Self.queuedText` for generic/legacy receipts.
    func queuedDisplayText(for p: PendingEdit) -> String? {
        guard let q = queuedReceipt(for: p) else { return nil }
        let msg = (q["text"]?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if msg.isEmpty || msg == "排队中" || msg == "排队中，这一趟跑完执行" {
            return Self.queuedText
        }
        return msg.contains("排队") ? msg : "排队中 · \(msg)"
    }

    /// Two receipts answer the same press: exact `cmd_id` when both carry it, else the same send second and target
    /// (modes.py add_receipt "ts" / "target", R6-04), else the same 「MM-dd HH:mm」 `sent`.
    static func sameSend(_ a: JSONValue, _ b: JSONValue) -> Bool {
        if let ca = a["cmd_id"]?.string, !ca.isEmpty, let cb = b["cmd_id"]?.string, !cb.isEmpty {
            return ca == cb
        }
        if let ta = a["ts"]?.strictNumber, let tb = b["ts"]?.strictNumber {
            return ta == tb && (a["target"]?.string ?? "") == (b["target"]?.string ?? "")
        }
        return (a["sent"]?.jsString ?? "") == (b["sent"]?.jsString ?? "")
    }

    /// What the relay writes as a receipt's "target" for this change (phone_channel.receipt_target): set_master
    /// game:path and set_config script:path, a skip's queue; "" for anything else.
    static func target(of p: PendingEdit) -> String {
        switch p.src {
        case "master", "mas": return "\(p.owner):\(p.path)"
        case "relay":
            let action = p.body?["action"]?.string ?? ""
            return action == "skip_today" || action == "unskip_today" ? (p.body?["queue"]?.string ?? "") : ""
        default: return ""
        }
    }

    /// The machine's receipts (relay.最近指令) of `p`'s action sent at or after its (re)send; see machineActed.
    private func receipts(for p: PendingEdit) -> [JSONValue] {
        let action: String
        switch p.src {
        case "relay": action = p.body?["action"]?.string ?? ""
        case "wb": action = "weekly_boss"
        case "master": action = "set_master"
        default: action = "set_config"
        }
        // sentAt is this phone's clock, `sent` / `ts` ntfy's (Net.send) and `at` the machine's: compare on ntfy's (edge audit 3)
        let since = Double(p.resentAt ?? p.sentAt) + relay.clockSkewMs / 1000
        let from = formatMachineDate(Date(timeIntervalSince1970: since - 60), format: "MM-dd HH:mm")
        let want = Self.target(of: p)
        let rcs = relay.snap?["relay"]?["最近指令"]?.array ?? []
        return rcs.filter { r in
            // Primary exact match: client cmd_id echoed by relay (bfee4503).
            if let cid = p.cmdId, !cid.isEmpty, let rcid = r["cmd_id"]?.string, !rcid.isEmpty {
                return rcid == cid
            }
            guard r["action"]?.jsString == action else { return false }
            // Another setting of the same action (a save of several set_master at once): not this change's receipt.
            // A receipt without "target" (a relay before R6-04) still counts by action.
            if !want.isEmpty, let t = r["target"]?.string, !t.isEmpty, t != want { return false }
            // To the second when the relay wrote "ts" (sentAt and the envelope's ts are both taken before the POST,
            // R7-01; 2 s for the whole seconds each side keeps); the minute string, 60 s back, only without it.
            if let ts = r["ts"]?.strictNumber { return ts >= since - 2 }
            let s = r["sent"]?.jsString ?? ""
            let stamp = s.isEmpty ? (r["at"]?.jsString ?? "") : s
            if let d = machineDate(stamp: stamp) {
                return d.timeIntervalSince1970 >= since - 60
            }
            return stamp >= from
        }
    }

    /// 「再发一次」.
    func resend(_ key: String) async {
        guard let p = items[key], !resending.contains(key) else { return }
        // a skip carries its Beijing day and the relay refuses another day's (commands.py _skip_today): resent the next
        // day it could only be refused again, after 「又发了一次」 (edge audit 17)
        if p.body?["action"]?.string == "skip_today", let day = p.body?["day"]?.string, !day.isEmpty,
           day != statusBeijingToday() {
            items[key] = nil
            savePending()
            Feedback.alert("不再发", "这是 \(day) 那天的跳过，那天已经过了，机器不会再收。要跳过今天，重新关一次开关再保存。")
            return
        }
        resending.insert(key)
        defer { resending.remove(key) }
        let body: JSONValue
        if p.src == "relay" || p.src == "wb" {
            body = p.body ?? .null
        } else if p.src == "master" {
            body = .object(["action": .string("set_master"), "confirmed": .bool(true), "game": .string(p.owner),
                            "path": .string(p.path), "value": p.to])
        } else {
            body = .object(["action": .string("set_config"), "confirmed": .bool(true), "script": .string(p.owner),
                            "path": .string(p.path), "value": p.to])
        }
        do {
            let resentAt = nowSec()   // before the POST, as Edits.send does (app-opt-round7-1108 R7-01)
            let receipt = try await relay.send(body)
            items[key]?.resentAt = resentAt
            items[key]?.cmdId = receipt.cmdId
            if p.src == "relay" { items[key]?.body = body }
            items[key]?.mismatchAt = nil
            items[key]?.elsewhere = nil
            savePending()
            Feedback.status(receipt.statusText("又发了一次"))   // pending.js:117; the row's own line says 「已寄出 HH:MM」 again
        } catch {
            // pending.js:118: a reason is a sentence: alert, not the one-line HUD
            Feedback.alert("发不出去", Live.why(error))
        }
    }

    /// A skip_today carries the Beijing day it means, and the relay refuses one for another day (commands.py:944-950): the
    /// day was taken when the switch was flipped, so one flipped at 23:59 and saved at 00:01, or 「再发一次」 the next day, came
    /// back 「指令在收件箱里过期了」 (审查 B10). It is taken when the order goes out instead.
    nonisolated static func skipDayNow(_ body: JSONValue) -> JSONValue {
        guard case .object(var o) = body, o["action"]?.string == "skip_today" else { return body }
        o["day"] = .string(statusBeijingToday())
        return .object(o)
    }

    // No automatic resend (web 188a5339, 09-30, pending.js:121-124): the old resendStale re-sent every change without
    // a receipt after 10 h on each heartbeat / state, with nobody tapping; a skip / unskip / weekly-boss order is not
    // harmless twice, and a config value sent again can undo a newer change made elsewhere. Such a change now shows
    // 「没回执 · 已寄出 HH:MM」 with 「再发一次」 (tag / staleResendKey) and goes again only when tapped (resend).

    // MARK: value names (view.js valLabel / fmt)

    /// view.js fmt(v).
    nonisolated static func fmt(_ v: JSONValue?) -> String {
        guard let v, !v.isNull else { return "（空）" }
        if case .bool(let b) = v { return b ? "开" : "关" }
        return v.jsString
    }

    /// view.js valLabel(e, v): internal value → what a person reads, in the same order the dropdown is named:
    /// the machine's option list → valueZh → as is (2026-09-01: the confirm box showed a raw UUID).
    func valueLabel(_ e: PendingEdit, _ v: JSONValue?) -> String {
        // a queue row's switch is 「今天跑 / 今天不跑」, not on / off: the words its row uses (HIG Writing: "Use consistent
        // terminology")
        if e.src == "relay", let a = e.body?["action"]?.string, a == "skip_today" || a == "unskip_today" {
            return (v?.truthy ?? false) ? "今天跑" : "今天不跑"
        }
        if e.src == "relay" { return (v?.truthy ?? false) ? "开" : "关" }
        if e.src == "wb" {   // String(v ?? "")
            guard let v, !v.isNull else { return "" }
            return v.jsString
        }
        let snap = relay.snap
        let live: [(String, JSONValue)]
        if let fixed = choices[e.path] {
            live = fixed.map { ($0.label, $0.value) }
        } else {
            let opts = e.src == "master"
                ? snap?["master"]?[e.owner]?["options"]?[e.path]
                : snap?["options"]?[e.owner]?[e.path]
            live = (opts?.array ?? []).compactMap { pair in
                guard let lb = pair[0], let val = pair[1] else { return nil }
                return (lb.string ?? lb.jsString, val)
            }
        }
        func one(_ x: JSONValue) -> String {
            if !x.isNull, let hit = live.first(where: { !$0.1.isNull && $0.1.jsString == x.jsString }) {
                return yieldLabel(e.path, hit.0, x)
            }
            return valueZh[e.path]?[x.jsString] ?? Self.fmt(x)
        }
        if let o = v?.object {   // multi-input: 格名 值, only the boxes in the edit
            let bx = snap?["master"]?[e.owner]?["inputs"]?[e.path]?.array ?? []
            let parts = o.keys.sorted().map { k -> String in
                let x = o[k] ?? .null
                let name = bx.first(where: { $0[1]?.string == k })?[0]?.string ?? k
                return "\(name) \((x.isNull || x.string == "") ? "（空）" : x.jsString)"
            }
            return parts.isEmpty ? "（没改）" : parts.joined(separator: "、")
        }
        if let arr = v?.array {
            return arr.isEmpty ? "（一个都没选）" : arr.map(one).joined(separator: "、")
        }
        return one(v ?? .null)
    }
}
