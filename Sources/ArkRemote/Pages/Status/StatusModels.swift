import Foundation

// Placeholder data for the 状态 tab. Field names follow the web page (maa-automation/web/view.js render(),
// planRows(), numTiles()) and schema.js; the real snapshot is wired in by the logic layer later.

/// One shift (班次) from snapshot.queues: 名 / 定时 / 脚本.
struct StatusQueue: Hashable, Identifiable {
    var name: String          // 名
    var scheduled: Bool       // 定时 (false → 「未启用定时」)
    var scripts: [String]     // 脚本: MAA / MaaEnd / OK-WW
    /// 时刻: the shift's timed starts on the machine's clock ("HH:MM", plan.py queue_rows), kept while a skip turns the
    /// timer off; [] from a relay that does not send them yet.
    var times: [String] = []
    var id: String { name }
}

/// A game line under a plan time row: ▸ name, followed by its hint lines.
struct StatusPlanGame: Hashable, Identifiable {
    var name: String
    var hints: [String]
    /// A notice about this game for that day (the plan's 「⚠️ <game> …」 maintenance line), shown under the game's row.
    var warning: String = ""
    var id: String { name }
}

/// One 🕘 block of snapshot.plan. When it maps to a shift, the row carries the 今天跳过 switch.
struct StatusPlanBlock: Hashable, Identifiable {
    var time: String          // e.g. "04:00"
    var tokyo: String         // 东京 time, may be empty
    var queueName: String?    // the shift this block belongs to, nil when none matches
    var runsToday: Bool       // switch on = 今天跑, off = 今天不跑
    var games: [StatusPlanGame]
    /// The block's 「⏻ 跑完自动关机」 line (plan.py:674-675), without the mark; "" when the shift does not shut down.
    var after: String = ""
    /// Today's run of this time is over on the machine's clock: the switch (skip_today, today only) can change nothing.
    var passedToday = false
    /// The next run on the phone's clock with its day (「明天 10:00」), "" without a time.
    var nextRun: String = ""
    /// Permanently unscheduled in AUTO-MAS (not a temporary today-only skip).
    var unscheduled = false
    var id: String { (queueName ?? "") + time }
    /// The time a row leads with: the plan's 东京 time when it gives one (the page's times are the phone's clock, 审查 B4;
    /// the tile's 「下一趟」 uses the same), else the machine's.
    var shownTime: String { tokyo.isEmpty ? time : tokyo }
    /// 「游戏机上是 09:00」 under it when the lead is the 东京 time, else "": the page's times are the phone's clock, and
    /// this one line says the machine's own (Clock's World Clock names whose time it shows).
    var machineNote: String { tokyo.isEmpty || time.isEmpty || tokyo == time ? "" : "游戏机上是 \(time)" }
    /// What the switch does, said on the row itself (HIG Toggles: "Clearly identify the setting the toggle affects").
    var switchLine: String {
        if unscheduled { return "未启用定时" }
        if !runsToday {
            if passedToday { return nextRun.isEmpty ? "今天已跳过" : "今天已跳过 · \(nextRun) 照常" }
            return "今天不跑，明天照常"
        }
        if passedToday { return nextRun.isEmpty ? "今天这班已过" : "今天这班已过 · \(nextRun) 照常" }
        return "今天跑"
    }
}

/// One stamina tile (明日方舟 理智 / 终末地 理智 / 鸣潮 波片).
struct StatusStamina: Hashable, Identifiable {
    var label: String         // 「明日方舟 理智」
    var value: Int?           // 理智 / 波片
    var cap: Int?             // 上限
    var sub: String           // 「今天 19:24 回满」, 「已满」, 鸣潮: 回满 · 备用 · 周本
    var error: String?        // 错误
    var id: String { label }
}

/// One machine receipt from relay.最近指令.
struct StatusReceipt: Hashable, Identifiable {
    var ok: Bool
    var text: String
    var at: String            // "MM-DD HH:MM", when the machine acted on it
    var sent: String = ""     // "MM-DD HH:MM", the envelope's own time (modes.add_receipt sent=); older receipts have none
    var action: String = ""   // the command's action (skip_today / unskip_today / estop …)
    var target: String = ""   // structured target (queue name / setting target) from relay bfee4503; empty on older relays
    /// D207: the relay holds the order until the running script ends (modes.py add_receipt `queued`); the final receipt
    /// follows with the same action and `sent`. Not yet an answer to what the order did.
    var queued = false
    /// `at` / `sent` on the phone's clock, for display only (Logic/MachineTime.swift, 审查 B4); "" = not converted, show raw.
    /// The raw Beijing strings stay for the skip notes, the estop match and the Beijing day.
    var atLocal: String = ""
    var sentLocal: String = ""
    /// view.js rcNote: a skip receipt that no longer holds, drawn grey with this under it
    /// (「已被 HH:MM 的「跳过早班」取代」 / 「机器现在：早班今天照常」).
    var note: String? = nil
    /// how many earlier rows (newest first) carry the same at + text: receipts stamp only the minute (modes.py:584 %m-%d %H:%M),
    /// so one command run twice in a minute gives two equal rows, and skip-ui keys a List's rows by ForEach id, so two equal
    /// ids crash its LazyColumn ("Key … was already used"; StatusPage planRows has the same trap). Set in StatusData.from.
    var dup = 0
    var id: String { dup == 0 ? at + text : at + text + "#\(dup)" }

    /// view.js rcWhen(r, at): 「HH:MM 发出 · <at> 执行」 when the phone's send time differs from the run's; the send's date
    /// shows only when it is another day. `at` is the time as the row shows it (full on the 状态 page, HH:MM in 回执).
    /// Both on the phone's clock (atLocal / sentLocal), as the `at` passed in.
    func when(_ at: String) -> String {
        if sent.isEmpty || sent == self.at { return at }
        let a = atLocal.isEmpty ? self.at : atLocal, sl = sentLocal.isEmpty ? sent : sentLocal
        let s = String(sl.prefix(5)) == String(a.prefix(5)) ? String(sl.dropFirst(6)) : sl
        return "\(s) 发出 · \(at) 执行"
    }
    /// atLocal, else the raw `at`.
    var shownAt: String { atLocal.isEmpty ? at : atLocal }
}

/// State of one game segment along a shift's unified multi-color timeline bar.
enum StatusRunSegmentState: String, Hashable {
    case done
    case running
    case pending
}

/// One ordered game slice on the shift's unified multi-color progress bar (strictly in AUTO-MAS queue order).
struct StatusRunSegment: Hashable, Identifiable {
    var order: Int
    var script: String        // "MAA" | "OK-WW" | "MaaEnd"
    var name: String          // "明日方舟" | "鸣潮" | "终末地"
    var status: StatusRunSegmentState
    var estSec: Int           // estimated duration in seconds (>= 60)
    var actualSec: Int = 0    // real finished duration in seconds for .done segments
    var elapsedSec: Int = 0   // elapsed duration sampled for .running/.done
    var id: String { "\(order)-\(script)" }

    var shortName: String {
        switch script {
        case "MAA": return "方舟"
        case "OK-WW": return "鸣潮"
        case "MaaEnd": return "终末地"
        default: return name
        }
    }

    /// Timeline duration weight in seconds: done keeps its true actualSec; running stretches if over est; pending uses est.
    func weightSec(liveElapsed: Int) -> Double {
        switch status {
        case .done: return Double(max(60, actualSec > 0 ? actualSec : estSec))
        case .running: return Double(max(60, max(estSec, liveElapsed)))
        case .pending: return Double(max(60, estSec))
        }
    }

    var doneMinutesLabel: String {
        let sec = actualSec > 0 ? actualSec : estSec
        let mins = max(1, Int((Double(sec) / 60.0).rounded()))
        return "\(mins)分"
    }
}

/// State of one subtask inside the collapsible 「此刻在干」 checklist.
enum StatusRunStepState: String, Hashable {
    case done
    case running
    case pending
}

/// One subtask row under 「此刻在干」 (parsed from live game logs with unified plain-Chinese wording).
struct StatusRunStep: Hashable, Identifiable {
    var order: Int
    var title: String
    var status: StatusRunStepState
    var detail: String = ""
    var at: Int = 0
    var id: String { "\(order)-\(title)-\(detail)" }

    var clockText: String {
        guard at > 0 else { return "" }
        return formatLocalDate(Date(timeIntervalSince1970: TimeInterval(at)), format: "HH:mm")
    }
}

/// Live progress of the script currently running on the machine (from fast COS hb.json `run` or snapshot `run.当前`).
struct StatusActiveRun: Hashable {
    var script: String        // "MAA" | "MaaEnd" | "OK-WW"
    var name: String          // "明日方舟" | "终末地" | "鸣潮"
    var startedAt: Int        // unix seconds
    var estSec: Int           // estimated total duration in seconds (>= 120)
    var reportedAt: Int       // unix seconds when sampled
    var procs: [String] = []
    /// Live queue & step detail parsed from AUTO-MAS / game logs (relay snapshot.live_run_progress).
    var queue: String = ""
    var qIdx: Int = 0
    var qTotal: Int = 0
    var qNext: [String] = []
    var step: String = ""
    var stepIdx: Int = 0
    var stepTotal: Int = 0
    var stepAt: Int = 0
    /// Ordered game segments for the shift's unified multi-color timeline bar.
    var segments: [StatusRunSegment] = []
    /// Ordered subtask checklist for the collapsible 「此刻在干」 panel.
    var steps: [StatusRunStep] = []

    var effectiveSegments: [StatusRunSegment] {
        if !segments.isEmpty { return segments }
        return [StatusRunSegment(order: 0, script: script, name: name, status: .running, estSec: max(120, estSec))]
    }

    var activeSegmentIndex: Int {
        let segs = effectiveSegments
        return segs.firstIndex(where: { $0.status == .running })
            ?? segs.firstIndex(where: { $0.script == script })
            ?? 0
    }

    func elapsedSec(at now: Date = Date()) -> Int {
        max(0, Int(now.timeIntervalSince1970) - startedAt)
    }

    func progress(at now: Date = Date()) -> Double {
        let total = Double(max(120, estSec))
        return min(0.99, max(0.0, Double(elapsedSec(at: now)) / total))
    }

    func percent(at now: Date = Date()) -> Int {
        min(99, max(0, Int((progress(at: now) * 100.0).rounded())))
    }

    func activeSegmentFraction(at now: Date = Date()) -> Double {
        let segs = effectiveSegments
        let active = segs[activeSegmentIndex]
        let el = elapsedSec(at: now)
        let denom = Double(max(60, max(active.estSec, el)))
        var frac = min(0.99, max(0.0, Double(el) / denom))
        // Do not claim 99% while later subtasks in 「此刻在干」 are still pending (e.g. Monday weekly tasks).
        if !steps.isEmpty, steps.contains(where: { $0.status == .pending }) {
            let doneCount = steps.filter { $0.status == .done }.count
            let stepCap = min(0.95, Double(doneCount + 1) / Double(steps.count))
            frac = min(frac, stepCap)
        }
        return frac
    }

    func activeSegmentPercent(at now: Date = Date()) -> Int {
        min(99, max(0, Int((activeSegmentFraction(at: now) * 100.0).rounded())))
    }

    func segmentWeights(at now: Date = Date()) -> [Double] {
        let el = elapsedSec(at: now)
        return effectiveSegments.map { $0.weightSec(liveElapsed: $0.status == .running ? el : 0) }
    }

    func shiftProgress(at now: Date = Date()) -> Double {
        let segs = effectiveSegments
        if segs.count <= 1 { return progress(at: now) }
        let weights = segmentWeights(at: now)
        let total = max(1.0, weights.reduce(0, +))
        var doneW = 0.0
        for (idx, seg) in segs.enumerated() {
            if seg.status == .done {
                doneW += weights[idx]
            } else if seg.status == .running {
                doneW += weights[idx] * activeSegmentFraction(at: now)
            }
        }
        return min(0.99, max(0.0, doneW / total))
    }

    func shiftPercent(at now: Date = Date()) -> Int {
        min(99, max(0, Int((shiftProgress(at: now) * 100.0).rounded())))
    }

    func remainingSec(at now: Date = Date()) -> Int {
        max(0, max(120, estSec) - elapsedSec(at: now))
    }

    func shiftRemainingSec(at now: Date = Date()) -> Int {
        let segs = effectiveSegments
        if segs.count <= 1 { return remainingSec(at: now) }
        let active = segs[activeSegmentIndex]
        var activeLeft = max(0, max(60, active.estSec) - elapsedSec(at: now))
        if activeLeft == 0 {
            let pendingSteps = steps.filter { $0.status == .pending }.count
            if pendingSteps > 0 { activeLeft = pendingSteps * 180 }
        }
        let pendingSum = segs.filter { $0.status == .pending }.reduce(0) { $0 + max(60, $1.estSec) }
        return activeLeft + pendingSum
    }

    func etaClock() -> String {
        formatLocalDate(Date(timeIntervalSince1970: TimeInterval(startedAt + max(120, estSec))), format: "HH:mm")
    }

    func shiftEtaClock(at now: Date = Date()) -> String {
        let segs = effectiveSegments
        if segs.count <= 1 { return etaClock() }
        return formatLocalDate(Date(timeIntervalSince1970: TimeInterval(Int(now.timeIntervalSince1970) + shiftRemainingSec(at: now))), format: "HH:mm")
    }

    func remainingText(at now: Date = Date()) -> String {
        let left = remainingSec(at: now)
        if left <= 0 { return "已超预计，仍在运行" }
        let mins = Int((Double(left) / 60.0).rounded(.up))
        return mins <= 1 ? "预计还剩不到 1 分钟" : "预计" + statusSpan("还剩", mins)
    }

    func shiftRemainingText(at now: Date = Date()) -> String {
        let segs = effectiveSegments
        if segs.count <= 1 { return remainingText(at: now) }
        let left = shiftRemainingSec(at: now)
        if left <= 0 { return "已超预计，仍在运行" }
        let mins = Int((Double(left) / 60.0).rounded(.up))
        return mins <= 1 ? "整班预计还剩不到 1 分钟" : "整班预计" + statusSpan("还剩", mins)
    }

    func etaText(at now: Date = Date()) -> String {
        let clock = etaClock()
        return remainingSec(at: now) <= 0 ? "原预计 \(clock)" : "预计 \(clock) 完成"
    }

    func shiftEtaText(at now: Date = Date()) -> String {
        let segs = effectiveSegments
        if segs.count <= 1 { return etaText(at: now) }
        let clock = shiftEtaClock(at: now)
        return shiftRemainingSec(at: now) <= 0 ? "原预计 \(clock)" : "整班预计 \(clock) 完成"
    }

    /// Plain-Chinese summary of what the PC is executing right now (e.g. "此刻在干：刷体力 · DS-2（1~10 次）（2/7）").
    func stepLine(at now: Date = Date()) -> String {
        if step.isEmpty { return "此刻在干：正在运行，等待最新日志…" }
        var out = "此刻在干：\(step)"
        if stepIdx > 0 && stepTotal > 0 {
            out += "（\(min(stepIdx, stepTotal))/\(stepTotal)）"
        } else if stepIdx > 0 {
            out += "（第 \(stepIdx) 步）"
        }
        if stepAt > 0 {
            let age = max(0, Int(now.timeIntervalSince1970) - stepAt)
            if age >= 60 {
                out += " · \(age / 60) 分钟前"
            }
        }
        return out
    }

    /// Queue-level summary when running inside a shift (e.g. "早班 · 第 2/3 个脚本").
    var queueLine: String {
        var parts: [String] = []
        if !queue.isEmpty { parts.append(queue) }
        if qIdx > 0 && qTotal > 0 { parts.append("第 \(qIdx)/\(qTotal) 个脚本") }
        if effectiveSegments.count <= 1 && !qNext.isEmpty { parts.append("接下来：\(qNext.joined(separator: " → "))") }
        return parts.joined(separator: " · ")
    }
}

/// 刷声骸 state from relay.刷声骸.
struct StatusEchoFarm: Hashable {
    var name: String          // 名字
    var from: String          // 从 (HH:MM), may be empty
    var until: String         // 到 (HH:MM), machine time: the 改收工 field starts from it and sends machine time
    /// 从 / 到 on the phone's clock (「明天 08:30」 when not today), for the notice (审查 B4).
    var fromLocal: String = ""
    var untilLocal: String = ""
    /// 从 / 到 as moments, for the time left and how far along (review 10-26 #3); nil when unreadable.
    var fromDate: Date? = nil
    var untilDate: Date? = nil
    /// Farming by main stat (relay echofarm.py, 2026-11-20): 目标词条 / 目标套装 ('' = any set) / 目标数, and what the
    /// relay last counted off the pickup toasts: 已出 (the target's), 总捡 (all), 未读出 (could have been the target).
    /// 到 is then the latest stop, not the end. 0 目标数 = the old way, by time.
    var targetStat: String = ""
    var targetSet: String = ""
    var targetCount: Int = 0
    var got: Int = 0
    var picked: Int = 0
    var unread: Int = 0
    /// 参考剩余分钟: the relay's estimate at this farm's pace - shown, never what ends the farm; nil before any pickup.
    var etaMinutes: Int? = nil
    var byStat: Bool { targetCount > 0 }
    /// 「茜染怀想之花·治疗效果加成」, or the stat alone.
    var targetName: String { targetSet.isEmpty ? targetStat : "\(targetSet)·\(targetStat)" }
}

/// 「2 小时 5 分」 / 「45 分钟」 / 「不到 1 分钟」 for a span of minutes (the farm's time left and the relay's estimate).
func statusMinutesText(_ minutes: Int) -> String {
    if minutes < 1 { return "不到 1 分钟" }
    if minutes < 60 { return "\(minutes) 分钟" }
    let h = minutes / 60, m = minutes % 60
    return m == 0 ? "\(h) 小时" : "\(h) 小时 \(m) 分"
}

/// 「还剩 45 分钟」 / 「还剩不到 1 分钟」: a space between the words and a number only, never between two Chinese words.
func statusSpan(_ lead: String, _ minutes: Int) -> String {
    minutes < 1 ? lead + statusMinutesText(minutes) : "\(lead) \(statusMinutesText(minutes))"
}

/// 要几个 as typed: ASCII or full-width digits, 1...statusEchoMaxCount; nil for anything else (the month card's day field
/// reads the same way, MonthCardRows.leftValue).
func statusEchoCount(_ text: String) -> Int? {
    var s = ""
    for u in text.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars {
        if u.value >= 0xFF10 && u.value <= 0xFF19, let a = Unicode.Scalar(u.value - 0xFEE0) {
            s.unicodeScalars.append(a)
        } else {
            s.unicodeScalars.append(u)
        }
    }
    guard (1...3).contains(s.count), s.allSatisfy({ $0.isASCII && $0.isNumber }), let x = Int(s),
          (1...statusEchoMaxCount).contains(x) else { return nil }
    return x
}

/// Why a target would be refused, before it is sent (the relay refuses the same: echofarm.py start); nil when fine.
func statusEchoTargetProblem(_ t: StatusEchoTarget) -> String? {
    if !statusEchoStats.contains(t.stat) { return "先选主词条" }
    if !t.set.isEmpty && !statusEchoSets.contains(t.set) { return "套装要从列表里选" }
    if !(1...statusEchoMaxCount).contains(t.count) { return "要几个填 1 到 \(statusEchoMaxCount) 的整数" }
    return nil
}

/// The grey line under a farm by main stat's bar: what this farm picked up, the unread, and the relay's estimate - said
/// to be one, and that only the count ends it (the owner, 2026-11-20: a time from a probability is not 「完成」).
func statusEchoCountNote(_ ef: StatusEchoFarm) -> String {
    if ef.picked == 0 { return "还没捡到声骸，估不出要多久，捡满才停" }
    var s = "这一趟捡到 \(ef.picked) 个"
    if ef.unread > 0 { s += "，\(ef.unread) 个没读出（不算数）" }
    if ef.got >= ef.targetCount {
        s += "；已经够了，几分钟内收工"
    } else if let eta = ef.etaMinutes {
        s += "；参考：按这一趟的速度" + statusSpan("大约还要", eta) + "，捡满才停"
    } else {
        s += "；暂时估不出要多久，捡满才停"
    }
    return s
}

/// What a farm by main stat stops on (echo_farm's target_stat / target_set / target_count).
struct StatusEchoTarget: Hashable {
    var stat: String
    var set: String      // '' = any set
    var count: Int
}

/// The 4-cost main stats the relay reads off the toast (echofarm.py ECHO_STATS), in the game's words.
let statusEchoStats = ["治疗效果加成", "暴击", "暴击伤害", "攻击", "生命", "防御"]
/// The sonata sets the relay tells apart by the toast's badge (echofarm.py ECHO_SETS): WuwaSchema.setIcons' list reversed,
/// so the newest (the ones still farmed) come first.
let statusEchoSets = ["茜染怀想之花", "镜影流电之瞬", "衔梦照世之心", "冥途夜行之灯", "清邪荡煞之心", "羽落空尘之歌",
                      "剪心辑梦之影", "雪落无声之愿", "听唤语义之愿", "斑驳粉饰之沫", "长路启航之星"]
/// The relay's range for target_count (echofarm.py MAX_TARGET).
let statusEchoMaxCount = 500

/// A 4C boss: 序号 = position in the game's 讨伐强敌 list.
struct StatusBoss: Hashable, Identifiable {
    var index: Int
    var name: String
    /// A weekly boss (F2 › 战歌重奏): `index` counts that list, not 讨伐强敌 (echofarm.py start, weekly=).
    var weekly = false
    /// The 打哪个 menu's tag: weekly ones after weeklyBase, so 讨伐强敌's 1 and 周本's 1 are two choices.
    var id: Int { weekly ? Self.weeklyBase + index : index }
    static let weeklyBase = 100
    /// How many weekly bosses OK-WW can teleport to (weeklyboss.py WEEKLY_BOSSES, the relay's range for weekly=).
    static let weeklyCount = 9
}

/// The small line under a row (pending.js applyPending; index.html:769-773): grey, or red with 「再发一次」.
enum StatusTag: Hashable {
    case unsaved(String)                 // 未寄出
    case sent(String, again: Bool)       // 已寄出 … / 没回执 · 已寄出 HH:MM (+ 再发一次 past 10 h)
    case bad(String)                     // 没生效 · … + 再发一次, red
    case applied(String)                 // 已应用 HH:MM
    /// pending.js:63 `row.classList.add("posted")`: the row gets the light green ground (index.html:768).
    var posted: Bool { switch self { case .sent, .bad: return true; default: return false } }
}

/// One mailbox command newer than the last machine snapshot (4-20: shown while offline/queued so edits or orders
/// sent from Mac or another device never vanish before the machine boots and processes them).
struct StatusQueuedCommand: Hashable, Identifiable {
    var id: String
    var action: String
    var summary: String
    var atText: String
}

/// 「已停止 · 下一趟 HH:MM 照常」 with the machine's receipt as the footnote.
struct StatusEstopNote: Hashable {
    var title: String
    var receipt: String
}

struct StatusData {
    // Device card: 「游戏机 · 开机中」 / 「实时 · 配置 1 分钟前」.
    var deviceName = "游戏机"
    var deviceHead = ""
    var deviceStatus = "正在读取…"
    var online = false                        // heartbeat verdict (Live.alive): gates 现在在跑 (view.js:356-357)
    var dotOn = false                         // the card's dot: setStatus state "on" (index.html .devcard .dot.on green, else tertiary)
    /// The 「关机 · …」 verdict (Live.updateLive / pingInner set state "off" with that text): the machine is known to be off.
    /// Not `!online`: that is also true while 「正在确认是否在线…」 and when the phone has no network.
    var machineOff = false
    // Notices.
    var busy: [String] = []                   // run.在跑的 (only shown while online)
    var activeRun: StatusActiveRun? = nil     // fast COS hb.json `run` or snapshot `run.当前`
    var manualShutdownQueue: String? = nil    // relay.补跑完关机.queue when armed
    var alarmHoldReason: String? = nil        // relay.故障留机 / alarm_hold when active
    var queuedCommands: [StatusQueuedCommand] = [] // all mailbox cmds newer than snapAt waiting for boot/run
    var echoFarm: StatusEchoFarm?             // relay.刷声骸 when 到 is set
    var configUnreadable = false              // config._错误 → 读不到 AUTO-MAS 的配置
    var configIsStale = false                 // falling back to lastGoodConfig
    // Action tiles.
    var nextAt = ""                           // the chosen shift's next run with its day (「今天 22:30」 / 「明天 10:00」)
    var lastUpdate = "还没有数据"               // ago(snap.at)
    var snapAt: Int? = nil                    // snap.at, so the page can redraw 「X 分钟前」 by the local clock
    var refreshing = false                    // Live.busy: the 刷新 tile spins while a ping runs
    // Stamina tiles; nil = phone not configured, [] = configured but still reading.
    var stamina: [StatusStamina]? = nil
    var staminaSource = ""                    // 取自
    // 停止一切 note within 6 h.
    var estopNote: StatusEstopNote? = nil
    // Shifts.
    var queues: [StatusQueue] = []
    var currentQueue = ""
    var plan: [StatusPlanBlock] = []
    // 刷 4C 声骸.
    var bosses: [StatusBoss] = []             // schema.js BOSSES
    // 机器 switches (schema.js RELAY_SWITCHES, tab 状态).
    var skipShutdown = false                  // 下次跑完不关机 (relay key: 下次别关机)
    var debugModeUntil: String? = nil         // 调试模式, value = until HH:MM when on ("" = on, time unknown)
    // The line under a switch while a sent change waits (Pending tag), keyed by StatusSwitchID.
    var switchTags: [String: StatusTag] = [:]
    // Plan lines before the first 🕘 (view.js planRows foot) that belong to no game row, shown in the 班次 footnote.
    var planFoot: [String] = []
    // Receipts (newest first) and the group-header note.
    var receipts: [StatusReceipt] = []
    /// view.js nowRow 「今天实际」: 「早班 跑 · 晚班 不跑」 while a skip is in play today, else nil.
    var todayActual: String? = nil
    var receiptsToday = ""                    // today "MM-DD" on the phone's clock: the 回执 page puts 今天实际 in that day's group

    static let ownerName = ["MAA": "明日方舟", "MaaEnd": "终末地", "OK-WW": "鸣潮"]
}

/// What the page asks the logic layer to do. Every closure is optional so the page builds on its own.
/// The commands that act on the other machine return the question to ask (shown by StatusPage as a confirmationDialog
/// anchored to the button pressed), or nil when nothing is to be confirmed (a one-button notice went up instead, or the
/// entry is not valid yet). `confirm` sends a question the user said yes to.
struct StatusActions {
    var runNow: () -> StatusAsk? = { nil }
    var refresh: () -> Void = {}
    var stopAll: () -> StatusAsk? = { nil }
    var selectQueue: (String) -> Void = { _ in }
    var setRunsToday: (String, Bool) -> Void = { _, _ in }        // queue name, on
    var startEchoFarm: (Int, String, StatusEchoTarget?) -> StatusAsk? = { _, _, _ in nil }   // boss index, until HH:MM, by stat
    var changeEchoFarmUntil: (String) -> StatusAsk? = { _ in nil }
    var stopEchoFarm: () -> StatusAsk? = { nil }
    var confirm: (StatusAsk) -> Void = { _ in }
    var setSkipShutdown: (Bool) -> Void = { _ in }
    var setDebugMode: (Bool) -> Void = { _ in }
    var clearAlarmHold: () -> StatusAsk? = { nil }
    var resend: (String) -> Void = { _ in }                       // 「再发一次」 under a row, switch id
}
