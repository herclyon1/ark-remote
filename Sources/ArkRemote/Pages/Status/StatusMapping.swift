import Foundation

// Maps the machine's snapshot (Relay.shared.snap), the heartbeat verdict (Live), the stamina reading
// (StaminaStore) and the sent-but-unconfirmed changes (Pending) into StatusData, the way
// maa-automation/web/view.js render() builds the 状态 part (planRows(), numTiles(), relayRow()).

/// view.js OWNER_OF: game name in the plan text → script name in a shift's 脚本.
let statusOwnerOf = ["明日方舟": "MAA", "终末地": "MaaEnd", "鸣潮": "OK-WW"]

/// relay config.py GAME_PROCS / SCRIPT_PROCS (401-413) without .exe → what the user knows them as.
let statusProcName = [
    "Endfield": "终末地", "Client-Win64-Shipping": "鸣潮", "Wuthering Waves": "鸣潮启动器",
    "dnplayer": "雷电模拟器（明日方舟）", "MAA": "MAA（明日方舟）", "MaaEnd": "MaaEnd（终末地）", "ok-ww": "OK-WW（鸣潮）",
]

/// view.js timeHHMM(s): "8:30" / "08:30" → "08:30", anything else nil.
func statusTimeHHMM(_ s: String) -> String? {
    let p = s.trimmingCharacters(in: .whitespaces).split(separator: ":", omittingEmptySubsequences: false)
    guard p.count == 2, (1...2).contains(p[0].count), p[1].count == 2,
          let h = Int(p[0]), let m = Int(p[1]), (0...23).contains(h), (0...59).contains(m) else { return nil }
    return "\(pad2(h)):\(p[1])"
}

/// view.js beijingToday(): yyyy-MM-dd in Asia/Shanghai.
func statusBeijingToday() -> String {
    formatMachineDate(Date(), format: "yyyy-MM-dd")
}

/// view.js whenFull(stamp): "MM-DD HH:MM" → 「今天 19:24 回满」 / 「明天 01:38 回满」 / 「MM-DD HH:MM 回满」.
func statusWhenFull(_ stamp: String?) -> String {
    guard let stamp, !stamp.isEmpty else { return "" }
    let parts = stamp.split(separator: " ")
    guard parts.count == 2, parts[0].count == 5, parts[1].count == 5 else { return "回满 \(stamp)" }
    let cal = Calendar.current
    func md(_ d: Date) -> String {
        let c = cal.dateComponents([.month, .day], from: d)
        return "\(pad2(c.month ?? 0))-\(pad2(c.day ?? 0))"
    }
    let day = String(parts[0])
    let today = md(Date()), tomorrow = md(Date().addingTimeInterval(86400))
    let name = day == today ? "今天" : day == tomorrow ? "明天" : day
    return "\(name) \(parts[1]) 回满"
}

/// Fallback Chinese mapping for raw internal task IDs across all 3 games (guarding old heartbeats / offline snapshots).
private let statusRawStepAlias: [String: (String, String)] = [
    // MaaEnd (终末地)
    "GiftOperator": ("领奖励", "赠送干员礼物"),
    "GearAssembly": ("基建", "装备制造"),
    "VisitFriends": ("拜访好友", ""),
    "DijiangRewards": ("基建", "任务"),
    "CreditShopping": ("信用点购物", ""),
    "CreditShoppingN2": ("信用点购物", ""),
    "DeliveryJobs": ("转交委托", ""),
    "SellProduct": ("据点交易", ""),
    "OutpostTrading": ("据点交易", ""),
    "EnvironmentMonitoring": ("环境监测", ""),
    "AutoStockpile": ("自动囤货", ""),
    "AutoSell": ("售卖弹性物资", ""),
    "AutoStockStaple": ("购买稳定物资", ""),
    "ProtocolSpace": ("刷体力", "协议空间"),
    "TrialOfSwordmancy": ("选剑演武", ""),
    "DecomposeWeaponEssence": ("基质分解回收", ""),
    "EssenceFilter": ("基质筛选锁定", ""),
    "AutoEssence": ("刷体力", "基质"),
    "AutoCollect": ("采集", ""),
    "DailyRewards": ("领奖励", "日常奖励领取"),
    "UmbralMonument": ("周本", "影拓丰碑"),
    "WarEcho": ("周本", "战争回响"),
    "ArenaOfGames": ("百趣演武", ""),
    "AutoEcoFarm": ("生态农场", ""),
    "ResourceRecycleStation": ("资源回收站", ""),
    "ClaimSimulationRewards": ("领奖励", "领取模拟空间奖励"),
    "AutoDailyMission": ("领奖励", "自动日常任务"),
    "ExclusionZoneRebuilding": ("重建禁区", ""),
    "ReceiveProdManual": ("领奖励", "简制手册领取"),
    "StashBackpack": ("背包存取与补给", ""),
    "SanityExtractor": ("刷体力", "萃取理智"),
    "CloseGame": ("收尾退出", ""),
    "CloseGamePC": ("收尾退出", ""),
    // MAA (明日方舟)
    "StartUp": ("启动登录", ""),
    "Fight": ("刷体力", ""),
    "Infrast": ("基建", "换班"),
    "Recruit": ("公招", ""),
    "Mall": ("基建", "信用商店"),
    "Award": ("领奖励", ""),
    "Annihilation": ("周本", "剿灭"),
    "CloseDown": ("收尾退出", ""),
    "Closedown": ("收尾退出", ""),
    "Roguelike": ("肉鸽", ""),
    "ReclamationAlgorithm": ("生息演算", ""),
    "Depot": ("基建", "仓库识别"),
    "OperBox": ("基建", "干员识别"),
    // OK-WW (鸣潮)
    "ForgeryTask": ("刷体力", "凝素领域"),
    "TacetTask": ("刷体力", "无音区"),
    "NightmareNestTask": ("刷聚落", ""),
    "FarmEchoTask": ("周本", "战歌重奏"),
    "GardenTask": ("周常乐园", ""),
    "CultivationTask": ("刷体力", "养成副本"),
    "SimulationTask": ("刷体力", "模拟领域"),
]

private func statusStepCanonicalKey(title: String, detail: String) -> String {
    let baseDetail: String
    if let r = detail.range(of: "（") {
        baseDetail = String(detail[..<r.lowerBound]).trimmingCharacters(in: .whitespaces)
    } else {
        baseDetail = detail.trimmingCharacters(in: .whitespaces)
    }
    return "\(title.trimmingCharacters(in: .whitespaces))|\(baseDetail)"
}

private func statusStepStateRank(_ st: StatusRunStepState) -> Int {
    switch st {
    case .done: return 3
    case .running: return 2
    case .pending: return 1
    }
}

/// Normalizes and deduplicates raw subtask rows so raw English IDs and duplicate pending rows never appear in UI.
func statusNormalizeRunSteps(_ rawItems: [JSONValue]) -> [StatusRunStep] {
    var out: [StatusRunStep] = []
    var indexByKey: [String: Int] = [:]
    for item in rawItems {
        guard let rawTitle = item["title"]?.string, !rawTitle.isEmpty else { continue }
        let trimmed = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("__MXU_") { continue }
        let rawDetail = (item["detail"]?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let mapped = statusRawStepAlias[trimmed]
        let title = mapped?.0 ?? trimmed
        var detail = rawDetail.isEmpty ? (mapped?.1 ?? "") : rawDetail
        detail = detail.replacingOccurrences(of: "无音区（无音区·", with: "无音区（")
                       .replacingOccurrences(of: "凝素领域（凝素领域·", with: "凝素领域（")
        let st = StatusRunStepState(rawValue: item["status"]?.string ?? "") ?? .pending
        let t = max(0, safeInt(item["at"]?.strictNumber) ?? 0)
        let key = statusStepCanonicalKey(title: title, detail: detail)
        if let prevIdx = indexByKey[key] {
            var prev = out[prevIdx]
            if st == .running || (prev.status != .running && statusStepStateRank(st) > statusStepStateRank(prev.status)) {
                prev.status = st
            }
            if detail.count > prev.detail.count {
                prev.detail = detail
            }
            if t > prev.at {
                prev.at = t
            }
            out[prevIdx] = prev
        } else {
            indexByKey[key] = out.count
            out.append(StatusRunStep(order: out.count, title: title, status: st, detail: detail, at: t))
        }
    }
    return out
}

/// Parses `hb.json.run` or `snap.run.当前` into a `StatusActiveRun` when valid.
func statusActiveRun(from raw: JSONValue?) -> StatusActiveRun? {
    guard let raw, let script = raw["script"]?.string, !script.isEmpty else { return nil }
    let name = raw["name"]?.string.flatMap { $0.isEmpty ? nil : $0 } ?? (StatusData.ownerName[script] ?? script)
    guard let started = safeInt(raw["started"]?.strictNumber), started > 0 else { return nil }
    let est = max(120, safeInt(raw["est_sec"]?.strictNumber) ?? 600)
    let at = safeInt(raw["at"]?.strictNumber) ?? started
    let procs = (raw["procs"]?.array ?? []).compactMap { $0.string }.map { statusProcName[$0] ?? $0 }
    let queue = raw["queue"]?.string ?? ""
    let qIdx = safeInt(raw["q_idx"]?.strictNumber) ?? 0
    let qTotal = safeInt(raw["q_total"]?.strictNumber) ?? 0
    let qNext = (raw["q_next"]?.array ?? []).compactMap { $0.string }
    let step = raw["step"]?.string ?? ""
    let rawStepIdx = safeInt(raw["step_idx"]?.strictNumber) ?? 0
    let rawStepTotal = safeInt(raw["step_total"]?.strictNumber) ?? 0
    let stepAt = safeInt(raw["step_at"]?.strictNumber) ?? 0
    let segments: [StatusRunSegment] = (raw["segments"]?.array ?? []).enumerated().compactMap { idx, item in
        guard let sc = item["script"]?.string, !sc.isEmpty else { return nil }
        let nm = item["name"]?.string.flatMap { $0.isEmpty ? nil : $0 } ?? (StatusData.ownerName[sc] ?? sc)
        let st = StatusRunSegmentState(rawValue: item["status"]?.string ?? "") ?? .pending
        let sEst = max(60, safeInt(item["est_sec"]?.strictNumber) ?? 600)
        let sAct = max(0, safeInt(item["actual_sec"]?.strictNumber) ?? 0)
        let sEl = max(0, safeInt(item["elapsed_sec"]?.strictNumber) ?? 0)
        return StatusRunSegment(order: idx, script: sc, name: nm, status: st, estSec: sEst, actualSec: sAct, elapsedSec: sEl)
    }
    let steps = statusNormalizeRunSteps(raw["steps"]?.array ?? [])
    let stepIdx: Int
    let stepTotal: Int
    if !steps.isEmpty {
        let doneCount = steps.filter { $0.status == .done }.count
        let hasRunning = steps.contains(where: { $0.status == .running })
        stepIdx = doneCount + (hasRunning ? 1 : 0)
        stepTotal = steps.count
    } else {
        stepIdx = rawStepIdx
        stepTotal = rawStepTotal
    }
    return StatusActiveRun(script: script, name: name, startedAt: started, estSec: est, reportedAt: at, procs: procs,
                           queue: queue, qIdx: qIdx, qTotal: qTotal, qNext: qNext,
                           step: step, stepIdx: stepIdx, stepTotal: stepTotal, stepAt: stepAt,
                           segments: segments, steps: steps)
}

/// Canonicalizes legacy queue aliases to current queue names (relay config.py ALIASES).
func statusCanonicalQueue(_ raw: String) -> String {
    statusOptionalQueue(raw) ?? "早班"
}

/// Canonicalizes an optional queue name without fabricating 「早班」 when omitted (4-20).
func statusOptionalQueue(_ raw: String?) -> String? {
    let s = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    if s.isEmpty { return nil }
    if s == "新队列" { return "早班" }
    if s == "Evening-MAA" { return "晚班" }
    return s
}

/// Plain-Chinese summary for any queued mailbox command newer than the last machine snapshot (4-20).
func statusQueuedCommandSummary(_ body: JSONValue) -> String {
    let act = body["action"]?.string ?? ""
    let qOpt = statusOptionalQueue(body["queue"]?.string)
    let ownerRaw = body["owner"]?.string ?? body["script"]?.string ?? body["game"]?.string ?? ""
    let gameName = StatusData.ownerName[ownerRaw] ?? (ownerRaw.isEmpty ? "" : ownerRaw)
    switch act {
    case "skip_today":
        return qOpt.map { "跳过今天「\($0)」" } ?? "跳过今日班次（未指定班次）"
    case "unskip_today":
        return qOpt.map { "恢复今天「\($0)」" } ?? "恢复今日班次（未指定班次）"
    case "skip_shutdown":
        let off = body["off"]?.bool == true || body["on"]?.bool == false
        return off ? "恢复跑完自动关机" : "下次跑完不关机"
    case "debug_mode":
        let off = body["off"]?.bool == true || body["on"]?.bool == false
        return off ? "关闭调试模式" : "开启调试模式"
    case "alarm_hold":
        let off = body["off"]?.bool == true || body["on"]?.bool == false
        if off { return "解除故障留机锁" }
        let reason = body["reason"]?.string ?? ""
        return reason.isEmpty ? "开启故障留机锁" : "开启故障留机锁（\(reason)）"
    case "run_now":
        let shut = body["shutdown_after"]?.bool == true
        let base = qOpt.map { "补跑「\($0)」" } ?? "补跑一趟"
        return shut ? "\(base)（跑完自动关机）" : base
    case "set_stage":
        let st = body["stage"]?.string ?? body["value"]?.jsString ?? ""
        let target = qOpt.map { "「\($0)」" } ?? ""
        return st.isEmpty ? "修改\(target)明日方舟关卡" : "修改\(target)明日方舟关卡 → \(st)"
    case "set_medicine":
        let v = body["value"]?.jsString ?? ""
        return v.isEmpty ? "修改明日方舟理智药" : "修改明日方舟理智药 → \(v)"
    case "set_wait_time":
        let v = body["value"]?.jsString ?? ""
        return v.isEmpty ? "修改等待时间" : "修改等待时间 → \(v)"
    case "set_config":
        let field = body["path"]?.string ?? body["key"]?.string ?? ""
        let val = body["value"].flatMap { $0.isNull ? nil : $0.jsString } ?? ""
        let who = gameName.isEmpty ? (qOpt ?? "游戏") : gameName
        if !field.isEmpty && !val.isEmpty { return "修改「\(who)」\(field) → \(val)" }
        if !field.isEmpty { return "修改「\(who)」\(field)" }
        return "修改「\(who)」运行配置"
    case "set_master":
        let who = gameName.isEmpty ? "游戏" : gameName
        let count = body["changes"]?.object?.count ?? body["updates"]?.object?.count ?? 0
        if count > 0 { return "修改「\(who)」配置（\(count) 项）" }
        if let path = body["path"]?.string, !path.isEmpty { return "修改「\(who)」\(path)" }
        return "修改「\(who)」配置"
    case "echo_farm":
        let name = body["name"]?.string ?? ""
        let until = body["until"]?.string ?? ""
        let targetCount = statusJSONCount(body["target_count"]) ?? 0
        var s = name.isEmpty ? "开始刷声骸" : "开始刷声骸「\(name)」"
        if targetCount > 0 {
            let stat = body["target_stat"]?.string ?? ""
            s += stat.isEmpty ? "（目标 \(targetCount) 个）" : "（\(stat) × \(targetCount)）"
        } else if !until.isEmpty {
            s += "（到 \(phoneHHMM(fromMachine: until))）"
        }
        return s
    case "echo_farm_until":
        let until = body["until"]?.string ?? ""
        return until.isEmpty ? "修改刷声骸收工时刻" : "修改刷声骸收工时刻 → \(phoneHHMM(fromMachine: until))"
    case "echo_farm_stop":
        return "提前结束刷声骸"
    case "weekly_boss":
        if let idx = statusJSONCount(body["index"] ?? body["boss"] ?? body["value"]) {
            return "修改鸣潮周本 → 第 \(idx) 个"
        }
        return "修改鸣潮周本"
    case "tacet_shots":
        let on = body["on"]?.bool != false && body["off"]?.bool != true
        return on ? "开启日报附无音区结算图" : "关闭日报附无音区结算图"
    case "monthcard":
        let g = body["game"]?.string ?? ""
        return g.isEmpty ? "更新月卡记录" : "更新「\(g)」月卡记录"
    default:
        return act.isEmpty ? "待执行指令" : "待执行指令（\(act)）"
    }
}

/// The switch ids, as in view.js / schema.js.
enum StatusSwitchID {
    static let skipShutdown = "relay|skip_shutdown"
    static let debugMode = "relay|debug_mode"
    static func queue(_ name: String) -> String { "relay|queue:\(name)" }
}

extension StatusData {
    /// Builds the page data. `currentQueue` is the stored choice (view.js curQueue); `estopAt` the time of the
    /// last 停止一切 in seconds (localStorage ark-remote-estop).
    ///
    /// `record`: also do what view.js render() does besides drawing — fill Pending.liveVals for the switches and keep
    /// the last readable AUTO-MAS config. Only AppGlue passes true, once per adopted state. StatusTab.body must not:
    /// a write to the @Observable Pending during the view update (even of an equal value) re-ran the body, which
    /// wrote again — the 状态 tab redrew nonstop while idle (验收 10-02 19:3x: +258 frames in 10 s, 115 % CPU).
    @MainActor
    static func from(relay: Relay, live: Live, stamina: StaminaStore, pending: Pending,
                     currentQueue: String, estopAt: Int, record: Bool = false, now: Date = Date()) -> StatusData {
        var d = StatusData()
        let snap = relay.snap
        let relayObj = snap?["relay"]

        // config: AUTO-MAS not running → only _错误 in it
        let cfg = snap?["config"]?.object ?? [:]
        d.configUnreadable = snap != nil && (cfg["_错误"] != nil || cfg.isEmpty)
        // view.js:323-328: a good config is kept (LS + "-config"); unreadable → the page falls back to it and says so
        if d.configUnreadable {
            d.configIsStale = statusLastGoodConfig() != nil
        } else if record, let at = relay.snapAt, at != statusLastGoodAt {
            statusLastGoodAt = at
            ArknightsBridge.saveConfig(snap: snap)
        }

        // device card: setStatus text split at the first 「 · 」
        let st = relay.statusText.isEmpty ? "正在读取…" : relay.statusText
        if let r = st.range(of: " · ") {
            d.deviceHead = String(st[..<r.lowerBound])
            d.deviceStatus = String(st[r.upperBound...])
        } else {
            d.deviceStatus = st
        }
        d.online = live.alive
        d.dotOn = relay.presence == .online
        // Driven by strong-typed Relay.MachinePresence, never coupled to display wording prefix.
        d.machineOff = relay.presence == .machineOff
        d.refreshing = live.busy

        // notices
        // 审查 B7: run.在跑的 is the process table at the moment of the push (phone.py:1052-1053), so it holds only while the
        // machine is on and the state is fresh (Live.freshMs): a 2-hour-old list kept 「现在跑一趟」 refused as 「正在跑别的」
        // after the machine was off. Its names are exe names (config.py:401-413, .exe dropped by snapshot.py:181): shown as
        // the games and scripts they are.
        let fresh = relay.snapAt.map { relay.serverNowMs() - Double($0) * 1000 < Live.freshMs } ?? false   // ntfy's clock (edge audit 3)
        let snapAt = relay.snapAt ?? 0
        if live.alive {
            if live.hbRunAt >= snapAt && live.hbRunAt > 0 {
                // COS hb.json 比 state.json 更新或同步：秒级采信当前在跑脚本与进度，跑完即刻清空陈旧在跑列表
                d.activeRun = statusActiveRun(from: live.hbRun)
                if let run = d.activeRun {
                    d.busy = run.procs.isEmpty ? ["\(run.name)（\(run.script)）"] : run.procs
                }
            } else if fresh {
                d.activeRun = statusActiveRun(from: snap?["run"]?["当前"])
                for n in (snap?["run"]?["在跑的"]?.array ?? []).compactMap({ $0.string }) {
                    let name = statusProcName[n] ?? n
                    if !d.busy.contains(name) { d.busy.append(name) }
                }
                if d.busy.isEmpty, let run = d.activeRun {
                    d.busy = run.procs.isEmpty ? ["\(run.name)（\(run.script)）"] : run.procs
                }
            }
        }
        if let msq = relayObj?["补跑完关机"]?["queue"]?.string, !msq.isEmpty {
            d.manualShutdownQueue = msq
        }
        if let ef = relayObj?["刷声骸"], let until = ef["到"]?.string, !until.isEmpty {
            let from = ef["从"]?.string ?? ""
            d.echoFarm = StatusEchoFarm(name: ef["名字"]?.string ?? "?",
                                        from: String(from.dropFirst(11)),
                                        until: String(until.dropFirst(11)),
                                        fromLocal: from.isEmpty ? "" : localClock(fromMachineFull: from),
                                        untilLocal: localClock(fromMachineFull: until),
                                        fromDate: from.isEmpty ? nil : machineDate(full: from),
                                        untilDate: machineDate(full: until))
            // by main stat (relay phone.py 刷声骸, 2026-11-20): absent on a farm by time. A count is a JSON number only
            // (JSONValue.number would read true as 1 and "" as 0) and through safeInt (edge audit 18); without a target
            // stat it is shown as a farm by time rather than as 「「」已出 0 / 30 个」.
            if let n = statusJSONCount(ef["目标数"]), n >= 1, let stat = ef["目标词条"]?.string, !stat.isEmpty {
                d.echoFarm?.targetCount = n
                d.echoFarm?.targetStat = stat
                d.echoFarm?.targetSet = ef["目标套装"]?.string ?? ""
                d.echoFarm?.got = max(0, statusJSONCount(ef["已出"]) ?? 0)
                d.echoFarm?.picked = max(0, statusJSONCount(ef["总捡"]) ?? 0)
                d.echoFarm?.unread = max(0, statusJSONCount(ef["未读出"]) ?? 0)
                if let eta = statusJSONCount(ef["参考剩余分钟"]), eta >= 0 { d.echoFarm?.etaMinutes = eta }
            }
        }

        // shifts
        d.queues = (snap?["queues"]?.array ?? []).compactMap { q in
            guard let name = q["名"]?.string else { return nil }
            return StatusQueue(name: name, scheduled: q["定时"]?.bool != false,
                               scripts: (q["脚本"]?.array ?? []).compactMap { $0.string },
                               times: (q["时刻"]?.array ?? []).compactMap { $0.string.flatMap(statusTimeHHMM) })
        }
        d.currentQueue = d.queues.contains(where: { $0.name == currentQueue }) ? currentQueue : (d.queues.first?.name ?? currentQueue)
        // 老版本心跳缺 segments 时，按当前班次 queues 里的真实脚本顺序平滑补全多色分段
        if var run = d.activeRun, run.segments.isEmpty,
           let q = d.queues.first(where: { $0.name == run.queue }),
           q.scripts.contains(run.script) {
            let activeIdx = q.scripts.firstIndex(of: run.script) ?? 0
            let defaultEst: [String: Int] = ["MAA": 480, "OK-WW": 900, "MaaEnd": 1200]
            run.segments = q.scripts.enumerated().map { idx, sc in
                let st: StatusRunSegmentState = idx < activeIdx ? .done : (idx == activeIdx ? .running : .pending)
                let est = sc == run.script ? run.estSec : (defaultEst[sc] ?? 600)
                return StatusRunSegment(order: idx, script: sc, name: StatusData.ownerName[sc] ?? sc,
                                        status: st, estSec: est, actualSec: st == .done ? est : 0, elapsedSec: st == .done ? est : 0)
            }
            d.activeRun = run
        }

        // plan text: 🕘 time rows, ▸ game rows with hint lines under them
        let planText = snap?["plan"]?.string ?? ""
        // view.js:232-233: 「今天跳过队列」 is a list (中继 09-30); older snapshots carry one name in 「今天跳过」
        let skipList = relayObj?["今天跳过队列"]?.array
        let skipped = skipList.map { $0.map { $0.jsString } } ?? ((relayObj?["今天跳过"]?.jsString).map { $0.isEmpty ? [] : [$0] } ?? [])
        // 合并信箱里在最近一次快照之后、尚未被开机消费的全部指令（4-20：不再只认 3 种、不把缺班次一律猜成早班）
        let todayBeijing = statusBeijingToday()
        var extSkip: [String: (runsToday: Bool, ts: Int)] = [:]
        var extSkipShutdown: (on: Bool, ts: Int)? = nil
        var extDebugMode: (on: Bool, ts: Int)? = nil
        var extAlarmHold: (on: Bool, reason: String, ts: Int)? = nil
        let liveOnlyActions: Set<String> = ["refresh", "watch", "estop"]
        var queuedList: [StatusQueuedCommand] = []
        var qSeen: [String: Int] = [:]
        for qc in relay.queuedCmds where qc.ts > snapAt {
            let act = qc.body["action"]?.string ?? ""
            if act == "skip_today" {
                let day = qc.body["day"]?.string ?? ""
                if (day.isEmpty || day == todayBeijing), let qn = statusOptionalQueue(qc.body["queue"]?.string) {
                    extSkip[qn] = (false, qc.ts)
                }
            } else if act == "unskip_today" {
                if let qn = statusOptionalQueue(qc.body["queue"]?.string) {
                    extSkip[qn] = (true, qc.ts)
                }
            } else if act == "skip_shutdown" {
                let off = qc.body["off"]?.bool == true || qc.body["on"]?.bool == false
                extSkipShutdown = (!off, qc.ts)
            } else if act == "debug_mode" {
                let off = qc.body["off"]?.bool == true || qc.body["on"]?.bool == false
                extDebugMode = (!off, qc.ts)
            } else if act == "alarm_hold" {
                let off = qc.body["off"]?.bool == true || qc.body["on"]?.bool == false
                extAlarmHold = (!off, qc.body["reason"]?.string ?? "", qc.ts)
            }
            if !act.isEmpty && !liveOnlyActions.contains(act) {
                let summary = statusQueuedCommandSummary(qc.body)
                let baseKey = "\(qc.ts)|\(act)|\(summary)"
                let dup = qSeen[baseKey] ?? 0
                qSeen[baseKey] = dup + 1
                queuedList.append(StatusQueuedCommand(id: dup == 0 ? baseKey : "\(baseKey)#\(dup)",
                                                      action: act, summary: summary,
                                                      atText: Pending.hhmm(qc.ts)))
            }
        }
        d.queuedCommands = queuedList.reversed()
        // 4-18: read 故障留机 (alarm_hold) from snapshot or queued command
        if let rawHold = relayObj?["故障留机"] ?? relayObj?["alarm_hold"], rawHold.truthy {
            if let s = rawHold.string, !s.isEmpty {
                d.alarmHoldReason = s
            } else if let obj = rawHold.object {
                let reason = obj["reason"]?.string ?? obj["原因"]?.string ?? ""
                let until = obj["until"]?.string ?? obj["到"]?.string ?? ""
                let isOn = obj["on"]?.bool ?? obj["active"]?.bool ?? (!reason.isEmpty || !until.isEmpty)
                if isOn {
                    let parts = [reason, until.isEmpty ? "" : "至 \(localClock(fromMachineFull: until))"].filter { !$0.isEmpty }
                    d.alarmHoldReason = parts.isEmpty ? "机器已开启故障留机锁，暂时不会自动关机" : parts.joined(separator: " · ")
                }
            } else if rawHold.bool == true {
                d.alarmHoldReason = "机器已开启故障留机锁，暂时不会自动关机"
            }
        }
        if let ah = extAlarmHold {
            d.alarmHoldReason = ah.on ? (ah.reason.isEmpty ? "已下发故障留机锁（等待生效）" : "\(ah.reason)（等待生效）") : nil
        }
        let extWaitWord = live.alive ? "即将生效" : "开机生效"
        var blocks: [StatusPlanBlock] = []
        var foot: [String] = []
        if let rawBlocks = snap?["plan_blocks"]?.array, !rawBlocks.isEmpty {
            // Structured plan_blocks from relay (5805b9a7): direct queue name, times, games, after (no emoji scraping).
            for raw in planText.split(separator: "\n", omittingEmptySubsequences: false) {
                let l = raw.trimmingCharacters(in: .whitespaces)
                if l.hasPrefix("⚠️") { foot.append(l) }
            }
            for rb in rawBlocks {
                let qName = rb["queue"]?.string.flatMap { $0.isEmpty ? nil : $0 }
                let after = rb["after"]?.string ?? ""
                let games: [StatusPlanGame] = (rb["games"]?.array ?? []).map { rg in
                    let gname = rg["name"]?.jsString ?? ""
                    let hints = (rg["hints"]?.array ?? []).map { statusPlainPlanHint($0.jsString) }
                    return StatusPlanGame(name: gname, hints: hints)
                }
                let times = rb["times"]?.array ?? []
                if times.isEmpty {
                    blocks.append(StatusPlanBlock(time: "", tokyo: "", queueName: qName, runsToday: true, games: games, after: after))
                } else {
                    for rt in times {
                        let t = rt["time"]?.string ?? ""
                        let tkRaw = rt["tokyo"]?.string ?? ""
                        let tk = tkRaw.isEmpty && statusTimeHHMM(t) != nil ? phoneHHMM(fromMachine: t, now: now) : tkRaw
                        blocks.append(StatusPlanBlock(time: t, tokyo: tk, queueName: qName, runsToday: true, games: games, after: after))
                    }
                }
            }
        } else {
            for raw in planText.split(separator: "\n", omittingEmptySubsequences: false) {
                let l = raw.trimmingCharacters(in: .whitespaces)
                if l.isEmpty || l.hasPrefix("📅") { continue }
                if l.hasPrefix("🕘") {
                    let rest = l.replacingOccurrences(of: "🕘", with: "").trimmingCharacters(in: .whitespaces)
                    var time = rest, tokyo = ""
                    if let r = rest.range(of: "东京"), r.lowerBound > rest.startIndex,
                       rest[rest.index(before: r.lowerBound)].isWhitespace {
                        time = String(rest[..<r.lowerBound])
                        tokyo = String(rest[r.upperBound...])
                    }
                    let t = time.trimmingCharacters(in: .whitespaces), tk = tokyo.trimmingCharacters(in: .whitespaces)
                    blocks.append(StatusPlanBlock(time: t,
                                                  tokyo: tk.isEmpty && statusTimeHHMM(t) != nil ? phoneHHMM(fromMachine: t, now: now) : tk,
                                                  queueName: nil, runsToday: true, games: []))
                    continue
                }
                if l.hasPrefix("⏻") {
                    if let b = blocks.indices.last {
                        blocks[b].after = l.replacingOccurrences(of: "⏻", with: "").trimmingCharacters(in: .whitespaces)
                    }
                    continue
                }
                if l.hasPrefix("▸") {
                    guard !blocks.isEmpty else { continue }
                    blocks[blocks.count - 1].games.append(
                        StatusPlanGame(name: l.replacingOccurrences(of: "▸", with: "").trimmingCharacters(in: .whitespaces), hints: []))
                    continue
                }
                if let b = blocks.indices.last, let g = blocks[b].games.indices.last { blocks[b].games[g].hints.append(statusPlainPlanHint(l)) }
                else if blocks.isEmpty { foot.append(l) }
            }
        }
        for i in blocks.indices {
            let matchedQueue: StatusQueue?
            if let qn = blocks[i].queueName {
                matchedQueue = d.queues.first { $0.name == qn } ?? d.queues.first { $0.name == statusCanonicalQueue(qn) }
            } else {
                let owners = blocks[i].games.compactMap { statusOwnerOf[$0.name] }.sorted().joined(separator: "|")
                var hits = d.queues.filter { $0.scripts.sorted().joined(separator: "|") == owners }
                if hits.count > 1 { hits = hits.filter { $0.scheduled } }
                matchedQueue = hits.count == 1 ? hits.first : nil
            }
            if let q = matchedQueue {
                let id = StatusSwitchID.queue(q.name)
                let on = !skipped.contains(q.name)
                if record { pending.liveVals[id] = .bool(on) }
                blocks[i].queueName = q.name
                if let localShown = pending.shownValue(for: id)?.truthy {
                    blocks[i].runsToday = localShown
                } else if let ext = extSkip[q.name], ext.runsToday != on {
                    blocks[i].runsToday = ext.runsToday
                    if tag(pending, id) == nil {
                        d.switchTags[id] = .sent("别处 \(Pending.hhmm(ext.ts)) 已发 · \(extWaitWord)", again: false)
                    }
                } else {
                    blocks[i].runsToday = on
                }
                if let t = tag(pending, id) { d.switchTags[id] = t }
            }
        }
        // 审查 B2: a skip engaged turns the shift's timer off (modes.py:393-396, queues.py:59-60) and plan.next_plan lists
        // only timed shifts (plan.py:136), so the row went from the plan with its switch — the one way to undo the skip here
        // (unskip_today, modes.py:467-501). A shift skipped today with no row gets one, without a time (the plan no longer
        // gives it), so it can be switched back on.
        // The time comes from the shift's own 时刻 (queue_rows), as Clock keeps showing a switched-off alarm's time; only a
        // relay that does not send 时刻 leaves the row with the shift's name alone.
        for q in d.queues where skipped.contains(q.name) && !blocks.contains(where: { $0.queueName == q.name }) {
            let id = StatusSwitchID.queue(q.name)
            if record { pending.liveVals[id] = .bool(false) }
            let t = q.times.first ?? ""
            let gameSummary = q.scripts.map { StatusData.ownerName[$0] ?? $0 }.joined(separator: " → ")
            blocks.append(StatusPlanBlock(time: t, tokyo: t.isEmpty ? "" : phoneHHMM(fromMachine: t, now: now), queueName: q.name,
                                          runsToday: pending.shownValue(for: id)?.truthy ?? false, games: [], after: gameSummary))
            if let t = tag(pending, id) { d.switchTags[id] = t }
        }
        // 永久未启用定时的队列（不是今日临时跳过）在班次卡内注明「未启用定时」，不再塞进顶部早/晚班分段按钮
        for q in d.queues where !q.scheduled && !skipped.contains(q.name) && !blocks.contains(where: { $0.queueName == q.name }) {
            let t = q.times.first ?? ""
            let gameSummary = q.scripts.map { StatusData.ownerName[$0] ?? $0 }.joined(separator: " → ")
            blocks.append(StatusPlanBlock(time: t, tokyo: t.isEmpty ? "" : phoneHHMM(fromMachine: t, now: now), queueName: q.name,
                                          runsToday: false, games: [], after: gameSummary, unscheduled: true))
        }
        // Each timed row: whether today's run of it is over (the switch sends skip_today, which the relay takes for today only,
        // commands.py), and its next run with the day said. Compared on the machine's clock, where the time is set.
        let machineNow = machineHHMM(now)
        for i in blocks.indices where !blocks[i].time.isEmpty {
            let b = blocks[i]
            let passed = b.time <= machineNow
            if b.queueName != nil { blocks[i].passedToday = passed }
            let today = !passed && (b.queueName == nil || b.runsToday)
            if let at = machineMoment(b.time, days: today ? 0 : 1, now: now) { blocks[i].nextRun = phoneDayClock(at, now: now) }
        }
        // one list ordered by time (rows without a time last)
        blocks = blocks.enumerated().sorted { x, y in
            let a = x.element.time.isEmpty ? "99:99" : x.element.time, b = y.element.time.isEmpty ? "99:99" : y.element.time
            return a != b ? a < b : x.offset < y.offset
        }.map { $0.element }
        // 审查 B3: the tile reads 「<shift> · <next run>」 from that shift's own row, with the day (「明天 10:00」: a bare 10:00
        // read at 12:57 looked past)
        if d.nextAt.isEmpty, let mine = blocks.first(where: { $0.queueName == d.currentQueue && !$0.nextRun.isEmpty }) {
            d.nextAt = mine.nextRun
        }
        // A 「⚠️ <game> …」 line (plan.py maintenance_lines) goes under that game's row in each block that runs it; a line
        // about no listed game stays in the footer.
        for l in foot where l.hasPrefix("⚠️") {
            let rest = l.replacingOccurrences(of: "⚠️", with: "").trimmingCharacters(in: .whitespaces)
            guard let game = statusOwnerOf.keys.first(where: { rest.hasPrefix($0 + " ") }) else { continue }
            let text = String(rest.dropFirst(game.count)).trimmingCharacters(in: .whitespaces)
            var placed = false
            for b in blocks.indices {
                for g in blocks[b].games.indices where blocks[b].games[g].name == game {
                    blocks[b].games[g].warning = text
                    placed = true
                }
            }
            if placed { foot.removeAll { $0 == l } }
        }
        d.plan = blocks
        d.planFoot = foot

        // action tiles
        if let at = relay.snapAt { d.lastUpdate = ago(at); d.snapAt = at }

        // stamina (numTiles): nil = phone not configured; [] = configured, no reading yet
        if let r = stamina.data {
            let ak = r.arknights, ef = r.endfield, ww = r.wuwa
            func full(_ g: GameStamina) -> String {
                let w = statusWhenFull(g.fullAt)
                if !w.isEmpty { return w }
                if let c = g.current, let m = g.max, c >= m { return "已满" }
                return ""
            }
            let wwSub = ww.error != nil ? "" : [statusWhenFull(ww.fullAt),
                                                "备用 \(ww.reserve.map(String.init) ?? "–")",
                                                "周本 \(ww.weekly.map(String.init) ?? "–")/\(ww.weeklyMax.map(String.init) ?? "–")"]
                .filter { !$0.isEmpty }.joined(separator: " · ")
            d.stamina = [
                StatusStamina(label: "明日方舟 理智", value: ak.current, cap: ak.max, sub: full(ak), error: ak.error),
                StatusStamina(label: "终末地 理智", value: ef.current, cap: ef.max, sub: full(ef), error: ef.error),
                StatusStamina(label: "鸣潮 波片", value: ww.waveplates, cap: ww.max, sub: wwSub, error: ww.error),
            ]
            // with the day when it is not today's (审查 C2)
            d.staminaSource = stamina.takenMs > 0 ? localClockWithDay(Date(timeIntervalSince1970: stamina.takenMs / 1000)) : r.takenAt
        } else if stamina.tokens != nil {
            d.stamina = []
        }

        // receipts, newest first
        let rcs = relayObj?["最近指令"]?.array ?? []
        d.receipts = rcs.reversed().map { r in
            StatusReceipt(ok: r["ok"]?.truthy ?? false, text: r["text"]?.jsString ?? "", at: r["at"]?.jsString ?? "",
                          sent: r["sent"]?.jsString ?? "", action: r["action"]?.jsString ?? "",
                          target: r["target"]?.string ?? "",
                          queued: r["queued"]?.truthy == true,
                          atLocal: phoneStamp(fromMachine: r["at"]?.jsString ?? ""),
                          sentLocal: (r["sent"]?.jsString).map { phoneStamp(fromMachine: $0) } ?? "")
        }
        var idSeen: [String: Int] = [:]   // StatusReceipt.dup: equal minute + text must not give equal ForEach ids
        for i in d.receipts.indices {
            let k = d.receipts[i].at + d.receipts[i].text
            let n = idSeen[k] ?? 0
            d.receipts[i].dup = n
            idSeen[k] = n + 1
        }
        // view.js:418-438: a skip receipt is the machine's answer at that moment, not what holds now. Per day and queue only
        // the last successful skip / unskip stays; earlier ones go grey with what replaced them, and a today's one that the
        // snapshot's 「今天跳过队列」 contradicts goes grey with what holds now. The queue is the first 「…」 in the text.
        let todayMD = String(statusBeijingToday().dropFirst(5))
        var lastOk: [String: StatusReceipt] = [:]
        var skipToday = false
        for i in d.receipts.indices {
            let r = d.receipts[i]
            guard r.action == "skip_today" || r.action == "unskip_today",
                  let q = (!r.target.isEmpty ? r.target : statusFirstQuoted(r.text)) else { continue }
            let day = String(r.at.prefix(5)), key = day + "|" + q
            if day == todayMD { skipToday = true }
            // a queued skip (D207) has not run: it neither replaces the one before nor answers for today yet
            if !r.ok || r.queued { continue }
            if let later = lastOk[key] {
                d.receipts[i].note = "已被 \(String(later.shownAt.dropFirst(6))) 的「\(later.action == "skip_today" ? "跳过" : "取消跳过")\(q)」取代"
                continue
            }
            lastOk[key] = r
            if day == todayMD && (r.action == "skip_today") != skipped.contains(q) {
                d.receipts[i].note = "机器现在：\(q)今天\(skipped.contains(q) ? "不跑" : "跑")"
            }
        }
        // view.js:439-440 nowRow: what each shift does today, while a skip is in play (including queued external skip_today)
        var effectiveSkipped = Set(skipped)
        for (qn, ext) in extSkip {
            if ext.runsToday { effectiveSkipped.remove(qn) } else { effectiveSkipped.insert(qn) }
        }
        if (skipToday || !effectiveSkipped.isEmpty) && !d.queues.isEmpty {
            d.todayActual = d.queues.map { "\($0.name) \(effectiveSkipped.contains($0.name) ? "不跑" : "跑")" }.joined(separator: " · ")
        }
        // the 回执 page groups by the phone's day (shownAt), so today's group is the phone's today
        let md = Calendar.current.dateComponents([.month, .day], from: Date())
        d.receiptsToday = "\(pad2(md.month ?? 0))-\(pad2(md.day ?? 0))"

        // 停止一切 note for 6 hours
        if estopAt > 0, nowSec() - estopAt < 6 * 3600 {
            // view.js:379-383: this press's answer = an estop receipt stamped (Beijing "MM-DD HH:MM") at or after the press
            let pressedTs = TimeInterval(estopAt) + relay.clockSkewMs / 1000
            let pressed = formatMachineDate(Date(timeIntervalSince1970: pressedTs), format: "MM-dd HH:mm")
            let rc = rcs.reversed().first { r in
                guard r["action"]?.jsString == "estop" else { return false }
                if let ts = r["ts"]?.strictNumber { return ts >= pressedTs - 2 }
                let at = r["at"]?.jsString ?? ""
                if let d = machineDate(stamp: at) {
                    return d.timeIntervalSince1970 >= pressedTs - 60 && d.timeIntervalSince1970 <= pressedTs + 6 * 3600 + 300
                }
                return at >= pressed
            }
            // 「下一趟」 here is the next run whatever the shift: the first timed row still to come today on the machine's
            // clock, else tomorrow's first (审查 B3), on the phone's clock (B4)
            let timed = d.plan.filter { !$0.time.isEmpty && $0.runsToday }
            let next = (timed.first(where: { $0.time > machineNow }) ?? timed.first).map { $0.nextRun } ?? ""
            let head = rc == nil ? "已下令停止 · 等机器回执"
                : (rc?["ok"]?.truthy ?? false) ? "已停止 · 下一趟\(next.isEmpty ? "" : " " + next) 照常" : "没停干净 · 见下方回执"
            d.estopNote = StatusEstopNote(title: head,
                                          receipt: rc.map { "回执 \(phoneStamp(fromMachine: $0["at"]?.jsString ?? ""))：\($0["text"]?.jsString ?? "")" }
                                              ?? "等机器回执：停干净没有以回执为准")
        }

        // 机器 switches (relayRow): value = relay[key]; shown value = the sent one while it waits
        let skipLive = (relayObj?["下次跑完不关机"] ?? relayObj?["下次别关机"])?.truthy ?? false
        if record { pending.liveVals[StatusSwitchID.skipShutdown] = .bool(skipLive) }
        if let localShown = pending.shownValue(for: StatusSwitchID.skipShutdown)?.truthy {
            d.skipShutdown = localShown
        } else if let ext = extSkipShutdown, ext.on != skipLive {
            d.skipShutdown = ext.on
            if tag(pending, StatusSwitchID.skipShutdown) == nil {
                d.switchTags[StatusSwitchID.skipShutdown] = .sent("别处 \(Pending.hhmm(ext.ts)) 已发 · \(extWaitWord)", again: false)
            }
        } else {
            d.skipShutdown = skipLive
        }
        let dbg = relayObj?["调试模式"]
        let dbgLive = dbg?.truthy ?? false
        if record { pending.liveVals[StatusSwitchID.debugMode] = .bool(dbgLive) }
        let dbgShown: Bool
        if let localShown = pending.shownValue(for: StatusSwitchID.debugMode)?.truthy {
            dbgShown = localShown
        } else if let ext = extDebugMode, ext.on != dbgLive {
            dbgShown = ext.on
            if tag(pending, StatusSwitchID.debugMode) == nil {
                d.switchTags[StatusSwitchID.debugMode] = .sent("别处 \(Pending.hhmm(ext.ts)) 已发 · \(extWaitWord)", again: false)
            }
        } else {
            dbgShown = dbgLive
        }
        // "" = on, until not reported yet. The relay's "YYYY-MM-DD HH:MM" is Beijing (modes.py:217): shown on the phone's
        // clock with the day (「明天 09:30」), as the page's other times (审查 A1 / B4)
        d.debugModeUntil = dbgShown ? (dbgLive ? localClock(fromMachineFull: dbg?.jsString ?? "") : "") : nil
        for id in [StatusSwitchID.skipShutdown, StatusSwitchID.debugMode] {
            if let t = tag(pending, id) { d.switchTags[id] = t }
        }

        // 刷 4C 声骸 boss list: 讨伐强敌, then the weekly bosses by their F2 › 战歌重奏 position. The machine knows a weekly
        // boss's name only for the one its weekly step last fought (周常.周本.名字 at 第几个周本), as the 鸣潮 tab's stepper
        // (WuwaTab bossName); the others are their position alone, never a guessed name
        let wb = relayObj?["周常"]?["周本"] ?? relayObj?["周本"]
        let wbIndex = safeInt(wb?["第几个周本"]?.strictNumber) ?? 0
        let wbName = wb?["名字"]?.string ?? ""
        d.bosses = statusBosses + (1...StatusBoss.weeklyCount).map { n in
            StatusBoss(index: n, name: "周本第 \(n) 个" + (n == wbIndex && !wbName.isEmpty ? " · \(wbName)" : ""),
                       weekly: true)
        }

        // 今天.最近 / 今天.失败 (how the machine's runs went) are not read: that is the daily report's (his 10-07 17:56,
        // design rule 7, regression #26; replay step status.noresult)
        return d
    }

    /// pending.js:50-73: the small line under a row. Past 10 h without a receipt the line is 「没回执 · 已寄出 HH:MM」 with
    /// 「再发一次」 (pending.js:58-59: resent only by a tap, never automatically).
    @MainActor private static func tag(_ pending: Pending, _ id: String) -> StatusTag? {
        switch pending.tag(for: id) {
        case .sent(let text): return .sent(text, again: pending.staleResendKey(for: id) != nil)
        case .mismatch(let text, _): return .bad(text)
        case .applied(let text): return .applied(text)
        case nil: return nil
        }
    }
}

/// view.js `/「([^」]+)」/.exec(text)[1]`: the first non-empty 「…」 in the text, nil when there is none.
/// A whole number the relay sent as a JSON number (int, or a finite double in Int's range); nil for a string, a bool,
/// null or a missing key.
func statusJSONCount(_ v: JSONValue?) -> Int? {
    switch v {
    case .int(let i)?: return i
    case .double(let d)?: return safeInt(d)
    default: return nil
    }
}

func statusFirstQuoted(_ text: String) -> String? {
    var from = text.startIndex
    while let a = text.range(of: "「", range: from..<text.endIndex) {
        guard let b = text.range(of: "」", range: a.upperBound..<text.endIndex) else { return nil }
        if a.upperBound < b.lowerBound { return String(text[a.upperBound..<b.lowerBound]) }
        from = a.upperBound
    }
    return nil
}

@MainActor var statusLastGoodAt: Int? = nil
@MainActor func statusLastGoodConfig() -> JSONValue? {
    ArknightsBridge.lastGoodConfig()
}

/// schema.js BOSSES, from Logic/Schema.swift `bosses`.
let statusBosses: [StatusBoss] = bosses.map { StatusBoss(index: $0.index, name: $0.name) }

/// A plan line from the machine (plan.py) in Chinese typography: a half-width comma or bracket next to Chinese turns
/// full-width (「梦枢天罗,落渊南丘」 → 「梦枢天罗、落渊南丘」), and a space between two Chinese characters goes
/// (「剿灭 本周已打满」 → 「剿灭本周已打满」). Spaces next to Latin letters or digits stay (「理智 YW-4」). Nothing is cut;
/// the machine's decorative emoji go (ewDisplayLabel).
func statusTidyHint(_ raw: String) -> String {
    let line = ewDisplayLabel(raw)   // and without the machine's decorative emoji (「🎱基质刷取」)
    func cjk(_ c: Character?) -> Bool {
        guard let v = c?.unicodeScalars.first?.value else { return false }
        return (0x4E00...0x9FFF).contains(v) || (0x3000...0x303F).contains(v) || (0xFF00...0xFFEF).contains(v)
    }
    let cs = Array(line)
    var out = ""
    var i = 0
    while i < cs.count {
        let c = cs[i]
        let prev = out.last
        var j = i + 1
        while j < cs.count, cs[j] == " " { j += 1 }
        let next: Character? = j < cs.count ? cs[j] : nil
        switch c {
        case ",":
            if cjk(prev) || cjk(next) { out.append("、"); i = j; continue }
        case "(":
            // a full-width bracket carries its own space: 「YW-4 (固定)」 → 「YW-4（固定）」
            if cjk(prev) || cjk(next) {
                while out.last == " " { out.removeLast() }
                out.append("（")
                i = j
                continue
            }
        case ")":
            if cjk(prev) || cjk(next) {
                out.append("）")
                i = j
                continue
            }
        case " ":
            if cjk(prev) && cjk(next) { i = j; continue }
        default:
            break
        }
        out.append(c)
        i += 1
    }
    return out
}

/// Unifies 3-game stamina verbs in 班次 summary lines to 「刷体力」 while keeping the full farming type & location intact.
func statusPlainPlanHint(_ raw: String) -> String {
    var s = statusTidyHint(raw)
    if s == "理智任务全部关闭" { return "刷体力已关闭" }
    if s == "理智任务明天不跑" { return "明天不刷体力" }
    if s.hasPrefix("理智任务") {
        let rest = String(s.dropFirst("理智任务".count)).trimmingCharacters(in: .whitespaces)
        return rest.isEmpty ? "刷体力" : "刷体力 · \(rest)"
    }
    if s.hasPrefix("清波片") {
        let rest = String(s.dropFirst("清波片".count)).trimmingCharacters(in: .whitespaces)
        return rest.isEmpty ? "刷体力" : "刷体力 · \(rest)"
    }
    if s.hasPrefix("刷理智") {
        let rest = String(s.dropFirst("刷理智".count)).trimmingCharacters(in: .whitespaces)
        return rest.isEmpty ? "刷体力" : "刷体力 · \(rest)"
    }
    if s.hasPrefix("理智用于基质刷取（") && s.hasSuffix("）") {
        let loc = String(s.dropFirst("理智用于基质刷取（".count).dropLast())
        if !loc.isEmpty { return "刷体力 · 基质（\(loc)）" }
    }
    if s.hasPrefix("理智用于") {
        let rest = String(s.dropFirst("理智用于".count)).trimmingCharacters(in: .whitespaces)
        s = rest.isEmpty ? "刷体力" : "刷体力 · \(rest)"
    } else if s.hasPrefix("体力刷") {
        let rest = String(s.dropFirst("体力刷".count)).trimmingCharacters(in: .whitespaces)
        s = rest.isEmpty ? "刷体力" : "刷体力 · \(rest)"
    } else if s.hasPrefix("理智 ") {
        let rest = String(s.dropFirst("理智 ".count)).trimmingCharacters(in: .whitespaces)
        if !rest.hasPrefix("不够") && !rest.hasPrefix("药") {
            s = rest.isEmpty ? "刷体力" : "刷体力 · \(rest)"
        }
    }
    return s
}
