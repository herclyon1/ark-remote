// Ported from maa-automation/web/schema.js
//
// The field table and option lists: where each setting is read from in the snapshot (sec/key or
// master path) and where it is written (set_config script/path or set_master game/path), the
// Chinese value names, the 鸣潮 index tables, the yield notes, and the relay's own switches.
//
// Not ported: SET_ICONS (eight base64 PNG icons of the 声骸 sets, about 50 KB). They are images
// for the page; the page step adds them as asset files. `TacetChoice.names` keeps the set names
// they are keyed by.

import Foundation

/// Value → Chinese. Sources are in the repo: Fixed = 固定 from plan.py's schedule wording;
/// 剿灭 Close means "done this week" or "switched off by hand" (docs/CONFIG.md).
let valueZh: [String: [String: String]] = [
    "Info.StageMode": ["Fixed": "固定关卡"],
    "Info.Annihilation": ["Close": "关闭 / 本周已完成"],
    "Info.SeriesNumb": ["0": "0（不指定，用游戏里的设置）"],
]

/// One labelled option: what the page shows and the value written back.
struct Choice: Sendable, Equatable {
    let label: String
    let value: JSONValue
}

/// A 无音区 entry: the two 声骸 sets it drops (the page draws their icons) and the index OK-WW stores.
struct TacetChoice: Sendable, Equatable {
    let names: [String]
    let value: Int
}

/// 无音区 index = position in the F2 「素材获取 → 无音清剿」 list, checked set by set in game
/// (docs/WUWA-TACET-INDEX.md). Every tacet field drops exactly two sets.
/// Wuthering Waves 3.7 (2026-09-30) put 沉心域 / 烬心域 at the top and moved every older index down by 2;
/// copied row for row from relay/ark_relay/wuwa_tacet.py TACET (web schema.js TACET, 05499e9e).
let tacet: [TacetChoice] = [
    TacetChoice(names: ["衔梦照世之心", "茜染怀想之花"], value: 1),
    TacetChoice(names: ["衔梦照世之心", "镜影流电之瞬"], value: 2),
    TacetChoice(names: ["羽落空尘之歌", "冥途夜行之灯"], value: 3),
    TacetChoice(names: ["羽落空尘之歌", "清邪荡煞之心"], value: 4),
    TacetChoice(names: ["雪落无声之愿", "剪心辑梦之影"], value: 5),
    TacetChoice(names: ["听唤语义之愿", "长路启航之星"], value: 6),
    TacetChoice(names: ["长路启航之星", "斑驳粉饰之沫"], value: 7),
]

/// 讨伐强敌 list position → boss name; source relay/ark_relay/wuwa_boss.py, pinned by
/// relay/tests/test_boss_table_matches.py (the state packet has no room for it).
let bosses: [(index: Int, name: String)] = [
    (1, "天傀劫煞"),
    (2, "万囿牢·朽躯"),
    (3, "梦魇亚当·重锤"),
    (4, "无铭探索者"),
]

/// 凝素领域 index, all 20 of relay/ark_relay/core/wuwa_tables.py FORGERY: 1–5 梦州, 6–10 拉海洛, 11–15 黎那汐塔, 16–20 今州.
let forge: [Choice] = [
    Choice(label: "1 · 迅刀（陨翼云渊）", value: .int(1)),
    Choice(label: "2 · 音感仪（静灭云渊）", value: .int(2)),
    Choice(label: "3 · 长刃（裂斩云渊）", value: .int(3)),
    Choice(label: "4 · 臂铠（碎蚀云渊）", value: .int(4)),
    Choice(label: "5 · 佩枪（沉熄云渊）", value: .int(5)),
    Choice(label: "6 · 迅刀（荒蓁旧殿）", value: .int(6)),
    Choice(label: "7 · 音感仪（残照终课）", value: .int(7)),
    Choice(label: "8 · 长刃（灾逆旧殿）", value: .int(8)),
    Choice(label: "9 · 臂铠（虚诞终课）", value: .int(9)),
    Choice(label: "10 · 佩枪（余烬终课）", value: .int(10)),
    Choice(label: "11 · 迅刀（赦罪庭园）", value: .int(11)),
    Choice(label: "12 · 音感仪（浸礼海渊）", value: .int(12)),
    Choice(label: "13 · 长刃（赞颂庭园）", value: .int(13)),
    Choice(label: "14 · 臂铠（祝祭海渊）", value: .int(14)),
    Choice(label: "15 · 佩枪（告解海渊）", value: .int(15)),
    Choice(label: "16 · 迅刀（熔毁废都）", value: .int(16)),
    Choice(label: "17 · 音感仪（旋雾之森）", value: .int(17)),
    Choice(label: "18 · 长刃（侵蚀废都）", value: .int(18)),
    Choice(label: "19 · 臂铠（流月之森）", value: .int(19)),
    Choice(label: "20 · 佩枪（欲燃之森）", value: .int(20)),
]

/// Fixed option lists by path; the pending list names the change, so 无音区 gives the set names here.
let choices: [String: [Choice]] = [
    "DailyTask.json/Which Tacet Suppression to Farm":
        tacet.map { Choice(label: $0.names.joined(separator: " ＋ "), value: .int($0.value)) },
    "DailyTask.json/Which Forgery Challenge to Farm": forge,
]

/// What an option farms (user 09-25 15:19). Sources: docs/ENDFIELD-SANITY-YIELD.md 36-47,
/// AUTO-MAS constants.py. Labels that already carry a bracket are left alone.
let yields: [String: [String: String]] = [
    "ProtocolSpace/ProtocolSpaceTab": [
        "OperatorProgression": "作战记录、协议圆盘、折金票、协议棱柱",
        "WeaponProgression": "武器检查、强固模具",
        "CrisisDrills": "五种高阶素材",
    ],
    "ProtocolSpace/OperatorProgression": [
        "OperatorEXP": "作战记录 / 认知载体",
        "Promotions": "协议圆盘 / 协议圆盘组",
        "SkillUp": "协议棱柱 / 协议棱柱组",
    ],
    "ProtocolSpace/WeaponProgression": [
        "WeaponTune": "强固模具 / 重型强固模具",
    ],
]

/// schema.js yieldLabel(path, lb, v): the option label with its yield appended.
func yieldLabel(_ path: String, _ label: String, _ value: JSONValue) -> String {
    guard let y = yields[path]?[value.jsString] else { return label }
    return label.contains("（") ? label : "\(label)（\(y)）"
}

/// One setting row. `type`: text / number / bool / select / pills / icons, or nil when the
/// machine's option tree supplies it (`tree` sections).
struct SchemaField: Sendable {
    var key: String? = nil
    let path: String
    var type: String? = nil
    var label: String? = nil
    /// Overrides the script's own name in the confirm list.
    var name: String? = nil
    var choices: [Choice]? = nil
    var tacet: [TacetChoice]? = nil
    var ro: Bool = false
    let hint: String
}

/// One settings card. src "mas" → value at snap.config[sec][key], written with set_config(script, path);
/// src "master" → value at snap.master[game].values[path], written with set_master(game, path).
struct SchemaSection: Sendable {
    let title: String
    let owner: String
    let src: String
    var script: String? = nil
    var sec: String? = nil
    var game: String? = nil
    /// The machine sends this task's whole option tree (view.js treeFields); the fields below only add text.
    var tree: String? = nil
    let fields: [SchemaField]
}

private func schemaSection(from group: EWGroupSpec, owner: String) -> SchemaSection {
    SchemaSection(title: group.title, owner: owner, src: "master", game: owner, tree: group.tree, fields: group.fields.map { f in
        let typeName: String? = switch f.type {
        case .bool?: "bool"
        case .select?: "select"
        case .number?: "number"
        case .text?: "text"
        case .pills?: "pills"
        case .icons?: "icons"
        case .boxes?: "boxes"
        case nil: nil
        }
        return SchemaField(path: f.path, type: typeName, label: f.label, name: f.name, ro: f.readOnly, hint: f.hint ?? "")
    })
}

/// Which settings the page shows (2026-09-03 rules): nothing that does not take effect, nothing
/// that never needs changing. MaaEnd and OK-WW sections derive directly from EndfieldSchema / WuwaSchema (single source of truth).
let schema: [SchemaSection] = [
    SchemaSection(title: "明日方舟", owner: "MAA", src: "mas", script: "MAA", sec: "MAA", fields: [
        SchemaField(key: "关卡", path: "Info.Stage", type: "text",
                    hint: "游戏内的关卡号。例如 1-7（常规）、CE-6（龙门币）、AT-4（活动关）"),
        SchemaField(key: "理智药", path: "Info.MedicineNumb", type: "number",
                    hint: "一趟最多使用几瓶理智药。0＝不使用；999＝不限量"),
        SchemaField(key: "作战开关", path: "Task.IfFight", type: "bool",
                    hint: "关掉后不刷关卡，只做基建、公招等日常"),
        SchemaField(key: "活动关优先", path: "Task.IfActivityFirst", type: "bool",
                    hint: "开着＝有活动就刷活动关，活动结束后自动回到上面那个固定关。开着时下面的序号才生效"),
        SchemaField(key: "活动关序号", path: "Task.ActivityStageIndex", type: "number",
                    hint: "刷活动里的第几关，数的是活动关卡列表从上往下的位置，第一关填 1。只在上面那项开着时才有用"),
    ]),
    SchemaSection(title: "明日方舟 · 基建", owner: "MAA", src: "master", game: "MAA", fields: [
        SchemaField(path: "Infrast/UsesOfDrones", type: "select", label: "无人机用在哪",
                    hint: "贸易站＝加速龙门币或合成玉订单，制造站＝加速对应产物"),
    ]),
    // All seven bool switches of MAA's AwardTask since 2026-11-08 (relay mastercfg_maa.MAA_AWARD, same order).
    SchemaSection(title: "明日方舟 · 领取奖励", owner: "MAA", src: "master", game: "MAA", fields: [
        SchemaField(path: "Award/Award", type: "bool", label: "领取每日/每周任务奖励",
                    hint: "开着＝每趟把每日、每周任务完成后的奖励领了"),
        SchemaField(path: "Award/Mail", type: "bool", label: "领取所有邮件奖励",
                    hint: "开着＝每趟顺手把邮箱里的奖励全收了。关着邮件会一直躺着，到期作废"),
        SchemaField(path: "Award/FreeGacha", type: "bool", label: "每日免费单抽",
                    hint: "开着＝活动送每日免费单抽时，每天把那一抽抽掉"),
        SchemaField(path: "Award/Orundum", type: "bool", label: "领取幸运墙的每日合成玉",
                    hint: "开着＝每天去幸运墙领那份合成玉"),
        SchemaField(path: "Award/Mining", type: "bool", label: "领取限时开采许可的合成玉",
                    hint: "开着＝有限时开采许可时每天领它的合成玉"),
        SchemaField(path: "Award/SpecialAccess", type: "bool", label: "领取周年赠送月卡",
                    hint: "开着＝周年送的月卡每天的那份也领"),
        SchemaField(path: "Award/SignInEvent", type: "bool", label: "限时签到活动领取",
                    hint: "开着＝有限时签到活动时每天去签到领奖励"),
    ]),
] + EndfieldSchema.groups.map { schemaSection(from: $0, owner: "MaaEnd") }
  + [schemaSection(from: WuwaSchema.group, owner: "OK-WW")]

/// A relay switch (not in any config file): drawn like a setting row, with the same sent / acked receipt.
struct RelaySwitch: Sendable {
    let id: String
    let key: String
    let tab: String
    let label: String
    let hint: String
    let on: JSONValue
    let off: JSONValue
    var hintOn: (@Sendable (String) -> String)? = nil
}

/// 调试模式's rule as the relay applies it (modes.py set_debug); the end moment itself is shown once the machine reports it
/// (relay.调试模式, in the phone's time: StatusMapping). One line (design rule 8); the 150-minute exception of
/// modes.py is left to the end time the row shows once it is on.
// 「自动关掉」 did not say whether the switch or the machine goes off: the switch is named (HIG Toggles: say what it does)
let debugModeRule = "打开后每一趟跑完都不关机；到下次定时开机前 10 分钟，这个开关自己关上。"

/// 下次跑完不关机 as the relay applies it (modes.py skip_armed / set_skip_shutdown): a one-shot mark with no time,
/// spent when the next 早班/晚班 run finishes; the run after that shuts down. One line of what switching it on does
/// (design rule 8, HIG Toggles: "Describe what it does when turned on"); the web's longer wording is not kept.
let skipShutdownRule = "下一趟跑完不关机，再下一趟跑完照常关。"

/// 无音区结算截图: what switching it on does, one sentence (HIG Toggles: "Describe what it does when turned on, and people
/// can infer the opposite."; the old 「开着：」 put a colon after the footer's 「无音区结算截图：」).
let tacetShotsHint = "打完无音区的两张结算图跟在日报后面发。"

let relaySwitches: [RelaySwitch] = [
    RelaySwitch(id: "relay|skip_shutdown", key: "下次别关机", tab: "状态", label: "下次跑完不关机",
                hint: skipShutdownRule,
                on: .object(["action": .string("skip_shutdown")]),
                off: .object(["action": .string("skip_shutdown"), "off": .bool(true)])),
    RelaySwitch(id: "relay|debug_mode", key: "调试模式", tab: "状态", label: "调试模式",
                // relay modes.py set_debug (183-222): holds until 10 min before the next scheduled power-on (BOOT_TIMES
                // 08:40 / 21:20 Beijing) more than 150 min away; dead `minutes` field removed.
                hint: debugModeRule,
                on: .object(["action": .string("debug_mode"), "confirmed": .bool(true)]),
                off: .object(["action": .string("debug_mode"), "off": .bool(true), "confirmed": .bool(true)]),
                hintOn: { v in "开着，到 \(v)——这期间跑完不关机" }),
    RelaySwitch(id: "relay|tacet_shots", key: "无音区截图", tab: "OK-WW", label: "日报附无音区结算图",
                hint: tacetShotsHint,
                on: .object(["action": .string("tacet_shots"), "on": .bool(true)]),
                off: .object(["action": .string("tacet_shots"), "on": .bool(false)])),
]
