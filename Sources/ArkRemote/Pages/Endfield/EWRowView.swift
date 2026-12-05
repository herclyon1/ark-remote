// Row views shared by the 终末地 and 鸣潮 pages. Standard SwiftUI controls only (Skip maps them to Android's own);
// controls checked against skip.dev/docs/modules/skip-ui (Toggle / Picker .menu / TextField / NavigationLink / List).

import SwiftUI

/// The row's name with its hint underneath (the web page's label + .hint).
struct EWRowTitle: View {
    var label: String
    var hint: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
            if let hint, !hint.isEmpty {
                Text(hint)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// The select rows whose choices end in their products in brackets (ewYieldLabel): only 刷哪一类, whose
/// 「干员养成（作战记录、协议圆盘、折金票、协议棱柱）」 wrapped to 2 lines on iOS and 3 (cut) on Android (HIG review 1014).
let ewMenuSubtitlePaths: Set<String> = ["ProtocolSpace/ProtocolSpaceTab"]

/// 「干员养成（作战记录、协议圆盘）」 → (「干员养成」, 「作战记录、协议圆盘」) for a row in ewMenuSubtitlePaths; nil otherwise or
/// when the label has no trailing bracket.
func ewMenuParts(_ path: String, _ label: String) -> (title: String, subtitle: String)? {
    guard ewMenuSubtitlePaths.contains(path), label.hasSuffix("）"), let open = label.firstIndex(of: "（"),
          open != label.startIndex else { return nil }
    let title = String(label[..<open])
    let sub = String(label[label.index(after: open)..<label.index(before: label.endIndex)])
    return sub.isEmpty ? nil : (title, sub)
}

/// 「A ＋ B」 with a word joiner (U+2060) between the characters of each name, so a line can break only at the spaces
/// around 「＋」, never inside a set name (Unicode line breaking: WJ prohibits a break). Display only.
func ewUnbrokenNames(_ s: String) -> String {
    s.components(separatedBy: " ").map { w in w.map(String.init).joined(separator: "\u{2060}") }.joined(separator: " ")
}

/// One footer line's source: a row's name and its hint.
struct EWFootItem {
    var label: String
    var hint: String?
}

/// The card's footer (view.js:976-995, Settings › Accessibility › Motion): each row's hint moves from the row to a
/// paragraph under the card, one sentence a line. No 「行名：」 in front: it repeated every row name drawn right above,
/// and 方舟 / 鸣潮 dropped it (decision A2/W4; HIG Writing: "Check each word to be sure it needs to be there."), so each
/// hint names its own subject (EndfieldSchema). A line already said (the four route rows' 「勾上的路线才会去采。」, the
/// four reward rows') is not said again. `rows` = the card's row count (kept for the callers; the footer no longer depends on it).
func ewFoot(_ items: [EWFootItem], rows: Int) -> String {
    var lines: [String] = []
    for i in items {
        guard let h = i.hint?.trimmingCharacters(in: .whitespacesAndNewlines), !h.isEmpty, !lines.contains(h) else { continue }
        lines.append(h)
    }
    return lines.joined(separator: "\n")
}

/// ewFoot over drawn rows; warnings are not rows (view.js `.warn`), box rows are (view.js `.row` with no hint).
func ewFoot(_ shown: [EWRow], card: [EWRow]) -> String {
    ewFoot(shown.filter { $0.kind != .warning }.map { EWFootItem(label: $0.label, hint: $0.hint) },
           rows: card.filter { $0.kind != .warning }.count)
}

/// One config row. `values` is the page's working copy; `onChange` reports each edit (path, new value).
struct EWRowView: View {
    var row: EWRow
    @Binding var values: [String: EWValue]
    #if !os(Android)
    /// A day circle's label box, following Dynamic Type with the day's subheadline (HIG Typography; it was a fixed 22 pt,
    /// ark-native-lint 「fixed size」).
    @ScaledMetric(relativeTo: .subheadline) var daySide: CGFloat = 22
    #endif
    var readonly: [String: EWValue] = [:]
    var onChange: (String, EWValue) -> Void = { _, _ in }
    /// 「待保存」 / 「已寄出 …」 / 「没生效 …」 / 「已应用 …」 under the row (box sub-rows carry none; their header does).
    var tag: EWRowTag? = nil
    var onResend: (String) -> Void = { _ in }
    /// false: the hint is not drawn under the name; the page puts it in the card's footer instead (ewFoot).
    var showHint = true

    private var hint: String? { showHint ? row.hint : nil }

    private var value: EWValue { values[row.path] ?? readonly[row.path] ?? .null }

    private func set(_ v: EWValue) {
        values[row.path] = v
        onChange(row.path, v)
    }

    private func pick(_ v: EWValue) -> String {
        row.choices.first { $0.value == v.key }?.label ?? v.display
    }

    var body: some View {
        // One shape with or without a tag: a branch here would rebuild the TextField on the first keystroke (「待保存」 appears) and drop the keyboard.
        VStack(alignment: .leading, spacing: 4) {
            control
            if let tag, row.kind != .box {
                EWTagLine(tag: tag, onResend: onResend)
            }
        }
        // no row tint for 待保存 / 已寄出 (the web's accent / green 8 %): a row tinted for long reads as a selection that
        // never cleared (HIG Lists and tables: a list "highlights a row only briefly"); the line under the row says it
        .listRowBackground(rowBackground(nil))   // never nil on Android (SkipFixes.swift)
        #if os(Android)
        // A row picked on a sheet (icons / pills) kept its old height on Android after the sheet closed: the new value's
        // second line was cut and the 「待保存」 line under it not seen until the tab was drawn again (HIG review 1014;
        // ark37, a tab switch brought it back). A new identity when what the row shows changes measures it afresh. Only
        // these rows: a text row keeps its identity, or the first keystroke would rebuild its field and drop the keyboard.
        .id(sheetPicked ? "\(row.path)|\(value.display)|\(tag?.unsaved == true)|\(tag?.text ?? "")" : row.path)
        #endif
    }

    #if os(Android)
    private var sheetPicked: Bool { row.kind == .icons || row.kind == .pills }
    #endif

    private var selectBinding: Binding<String> {
        Binding(get: { value == .null ? "" : value.key }, set: { setChoice($0) })
    }

    @ViewBuilder private var choiceItems: some View {
        if value == .null {
            Text("未设").tag("")
        } else if !row.choices.contains(where: { $0.value == value.key }) {
            Text("未知：\(value.key)").tag(value.key)
        }
        ForEach(row.choices, id: \.value) { c in
            Text(c.label).tag(c.value)
        }
    }

    #if os(Android)
    /// Android, a row whose choices carry products (ewMenuParts): skip-ui draws a Picker's picked value with the very
    /// view its menu item uses (Picker.swift RenderSelectedValue / RenderPickerSelectionMenu), so the products wrapped
    /// into the row again (2-3 lines, the last cut). The system Menu keeps them apart: its label is the name alone,
    /// with the chevron the Picker draws, and each item the name over its products, the picked one ticked.
    private var productMenu: some View {
        HStack(spacing: 12) {
            EWRowTitle(label: row.label, hint: hint).frame(maxWidth: .infinity, alignment: .leading)
            Menu {
                ForEach(row.choices, id: \.value) { c in
                    let parts = ewMenuParts(row.path, c.label)
                    Button { setChoice(c.value) } label: {
                        if c.value == value.key {
                            Label { productItem(c, parts) } icon: { Image(systemName: "checkmark") }
                        } else {
                            productItem(c, parts)
                        }
                    }
                }
            } label: {
                HStack(spacing: 2) {
                    Text(verbatim: value == .null ? "未设" : (ewMenuParts(row.path, pick(value))?.title ?? pick(value)))
                    Image(systemName: "chevron.down").accessibilityHidden(true)
                }
            }
        }
    }

    @ViewBuilder private func productItem(_ c: EWChoice, _ parts: (title: String, subtitle: String)?) -> some View {
        if let parts {
            VStack(alignment: .leading) {
                Text(verbatim: parts.title)
                Text(verbatim: parts.subtitle).font(.footnote).foregroundStyle(.secondary)
            }
        } else {
            Text(c.label)
        }
    }
    #endif

    /// menuPicker (SkipFixes.swift): inside this row's VStack a bare Picker loses its title on Android.
    @ViewBuilder private var selectPicker: some View {
        #if !os(Android)
        if ewMenuSubtitlePaths.contains(row.path) {
            // the row shows the name alone (the Picker's currentValueLabel, iOS 18), the menu items the whole label with
            // the products: 「干员养成」 on one line in the row, 「干员养成（作战记录、协议圆盘、…）」 in the menu (HIG Menus:
            // "write a label that clearly and succinctly describes it"; decision E7: the products stay visible on the
            // choice page). A second Text in a Picker item does not become a subtitle: a VStack showed the name alone, two
            // bare Texts became two items (iOS 27 simulator, HIG review 1014).
            Picker(selection: selectBinding) {
                choiceItems
            } label: {
                EWRowTitle(label: row.label, hint: hint)
            } currentValueLabel: {
                Text(verbatim: value == .null ? "未设" : (ewMenuParts(row.path, pick(value))?.title ?? pick(value)))
            }
            .pickerStyle(.menu)
            .menuValueGrey()
        } else {
            menuPicker(selection: selectBinding) {
                choiceItems
            } title: {
                EWRowTitle(label: row.label, hint: hint)
            }
        }
        #else
        menuPicker(selection: selectBinding) {
            choiceItems
        } title: {
            EWRowTitle(label: row.label, hint: hint)
        }
        #endif
    }

    @ViewBuilder
    private var control: some View {
        switch row.kind {
        case .warning:
            warningLabel(row.label)
                .foregroundStyle(.orange)
        case .readOnly:
            HStack {
                EWRowTitle(label: row.label, hint: hint)
                Spacer()
                // view.js fmt(null); a machine list 「梦枢天罗,落渊南丘」 in Chinese punctuation (statusTidyHint)
                Text(pick(value).isEmpty ? "（空）" : statusTidyHint(pick(value))).foregroundStyle(.secondary)
            }
        case .toggle:
            Toggle(isOn: Binding(get: { value.isOn }, set: { set(.bool($0)) })) {
                EWRowTitle(label: row.label, hint: hint)
            }
        case .select:
            #if os(Android)
            if ewMenuSubtitlePaths.contains(row.path) {
                productMenu
            } else {
                selectPicker
            }
            #else
            selectPicker
            #endif
        case .icons:
            SheetLink {   // the 37b / 38 pick page as a sheet (SkipFixes.swift)
                EWChoiceList(title: row.label, choices: row.choices, multi: false, icons: true,
                             initial: value == .null ? [] : [value.key], commit: { setChoice($0.first ?? "") })
            } label: {
                HStack {
                    EWRowTitle(label: row.label, hint: hint)
                    Spacer()
                    Text(value == .null ? "（空）" : ewUnbrokenNames(pick(value))).foregroundStyle(.secondary)   // view.js:545 fmt(null)
                        // a value that wraps (Android: 「雪落无声之愿 ＋ 剪心辑梦之影」) breaks between the two names, not
                        // inside one, and keeps to the trailing edge as a value does, instead of leaving 「影」 alone at the
                        // left (HIG review 1014)
                        .multilineTextAlignment(.trailing)
                }
                .foregroundStyle(Color.primary)   // see sheetRowColour
            }
        case .pills:
            #if !os(Android)
            if ewIsWeekdays(row.choices) {
                weekdayCircles
            } else {
                pillsSheet
            }
            #else
            pillsSheet
            #endif
        case .boxesHeader:
            HStack {
                EWRowTitle(label: row.label, hint: hint)
                Spacer()
                Text("\(boxCount) 格").foregroundStyle(.secondary)
            }
        // The field rows: the system's label + value row (LabeledContent), the field taking the width the name leaves,
        // its text at the trailing edge, as a Form's TextField beside a label. Was an HStack with the field capped at a
        // fixed 100 / 160 pt (HIG Layout: "respecting system-defined safe areas, margins, and guides").
        case .box:
            boxField
        case .number:
            numberField
        case .text:
            textField
        }
    }

    #if !os(Android)
    /// 「哪几天跑」 as Clock › Add Alarm › Repeat on iOS 27 (looked at on his iPhone Duo, 10-25 17:37, owner 17:3x
    /// 「直接上我的真机上面去看对应的界面」): the row says the days (「每天」, 「工作日」, …) with no chevron, and the seven
    /// days sit under it as circles, one tap turning a day on or off (staged like any other row until 寄出).
    @ViewBuilder private var weekdayCircles: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                EWRowTitle(label: row.label, hint: hint)
                Spacer()
                Text(ewPillsValue(row.choices, value.items)).foregroundStyle(.secondary)
            }
            Divider()
            HStack(spacing: 0) {
                ForEach(row.choices, id: \.value) { c in
                    Spacer(minLength: 0)
                    dayCircle(c, on: value.items.contains(c.value))
                    Spacer(minLength: 0)
                }
            }
        }
    }

    /// One day: the bordered circle the system draws for a button (.buttonBorderShape(.circle)), filled when the day is on.
    @ViewBuilder private func dayCircle(_ c: EWChoice, on: Bool) -> some View {
        let label = Text(verbatim: String(c.label.suffix(1)))
            .font(.subheadline.weight(.semibold))
            .frame(width: daySide, height: daySide)
        if on {
            Button { toggleDay(c.value) } label: { label }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.circle)
                .accessibilityLabel(c.label)
                .accessibilityAddTraits(.isSelected)
        } else {
            // off: a neutral grey circle with the day in body colour, as Clock's Repeat days (his iPhone Duo,
            // 10-26 03:32); a secondary-colour tint read as disabled (HIG Color: don't use the secondary label
            // colour as a background colour; review 10-26 #1)
            Button { toggleDay(c.value) } label: { label }
                .buttonStyle(.bordered)
                .buttonBorderShape(.circle)
                .tint(.primary)
                .accessibilityLabel(c.label)
        }
    }

    private func toggleDay(_ v: String) {
        var on = Set(value.items)
        if on.contains(v) { on.remove(v) } else { on.insert(v) }
        set(.list(row.choices.map(\.value).filter { on.contains($0) }))   // in the week's order, as the sheet commits
    }
    #endif

    private var pillsSheet: some View {
        SheetLink {   // the 37b / 38 pick page as a sheet (SkipFixes.swift)
            EWChoiceList(title: row.label, choices: row.choices, multi: true,
                         initial: value.items, commit: { set(.list($0)) })
        } label: {
            HStack {
                EWRowTitle(label: row.label, hint: hint)
                Spacer()
                Text(ewPillsValue(row.choices, value.items)).foregroundStyle(.secondary)
            }
            // sheetRowColour: the name in the label colour and 「已选 N/M」 grey, as Calendar › Repeat's row. The
            // row is a Button (SheetLink), whose label takes the accent colour; `.primary` / `.secondary` are
            // hierarchical styles of that accent, so only a Color resets it (the name and value were drawn blue)
            .foregroundStyle(Color.primary)
        }
    }

    private var boxField: some View {
        LabeledContent {
            TextField(row.label, text: Binding(get: { value.boxValues[row.boxKey ?? ""] ?? "" }, set: { setBox($0) }))
                .multilineTextAlignment(.trailing)
                #if !os(macOS)
                .keyboardType(.numberPad)
                #endif
        } label: {
            Text(row.label)
        }
    }

    private var numberField: some View {
        LabeledContent {
            TextField(row.label, text: Binding(get: { value.display }, set: { setNumber($0) }))
                .multilineTextAlignment(.trailing)
                #if !os(macOS)
                .keyboardType(.numberPad)
                #endif
        } label: {
            EWRowTitle(label: row.label, hint: hint)
        }
    }

    private var textField: some View {
        LabeledContent {
            TextField(row.label, text: Binding(get: { value.display }, set: { set(.text($0)) }))
                .multilineTextAlignment(.trailing)
        } label: {
            EWRowTitle(label: row.label, hint: hint)
        }
    }

    /// Keeps a number a number (凝素领域 / 无音区 store an index, even if initial value was `.null`), everything else is text.
    /// "" is the 「未设」 placeholder: it is shown, never written (view.js:499 `hidden disabled`).
    private func setChoice(_ v: String) {
        if v.isEmpty { return }
        let isNum: Bool
        if row.numericChoice { isNum = true }
        else if case .number = value { isNum = true }
        else { isNum = false }
        if isNum, let n = Double(v), n.isFinite { set(.number(n)) } else { set(.text(v)) }
    }

    /// view.js:1097: an emptied number field is null; normalizes full-width digits (０-９) before parsing.
    private func setNumber(_ t: String) {
        let norm = normalizeNumberInput(t).trimmingCharacters(in: .whitespaces)
        if norm.isEmpty { set(.null) } else if let n = Double(norm), n.isFinite { set(.number(n)) } else { set(.text(norm)) }
    }

    /// The header row's count = the machine's inputs for this path; the page passes it through choices.
    private var boxCount: Int { row.choices.count }

    /// A box edit changes only that box (the relay writes only the named boxes).
    private func setBox(_ text: String) {
        guard let k = row.boxKey else { return }
        var d = value.boxValues
        d[k] = normalizeNumberInput(text)
        set(.boxes(d))
    }
}

/// The small lines under a row: 「未寄出」 in grey (not the accent colour of things that can be tapped: HIG Color), then the receipt —
/// grey, or red with 「再发一次」 (pending.js:51-58, index.html:691-695; ArknightsPage.tagged).
struct EWTagLine: View {
    var tag: EWRowTag
    var onResend: (String) -> Void

    var body: some View {
        VStack(alignment: .trailing, spacing: 2) {
            if tag.unsaved {
                // the one verb of the flow, 寄出 (the review's button is 「寄出 N 项」); 「待保存」 named a 保存 that never happens
                Text("未寄出").font(.footnote).foregroundStyle(.secondary)
            }
            if let text = tag.text {
                HStack(spacing: 6) {
                    Text(verbatim: text)
                        .font(.footnote)
                        .foregroundStyle(tag.bad ? Color.red : Color.secondary)   // the 10 h line has a button but stays grey (class "sent")
                    if let key = tag.resendKey {
                        Button("再发一次") { onResend(key) }
                            .font(.footnote)
                            .buttonStyle(.borderless)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

}

/// The checklist page behind an icons (single) or pills (multi) row: one row per choice, a checkmark on the chosen ones.
/// Taps change only this page; ✓ 完成 writes it back, Back drops it (view.js:1136-1158, openPicker 1228-1235).
struct EWChoiceList: View {
    var title: String
    var choices: [EWChoice]
    var multi: Bool
    /// icons rows: each echo set's icon before the label, 28 pt (view.js:1215 `.pico`, index.html:379 --ios-row2-icon).
    var icons = false
    var commit: ([String]) -> Void
    /// What the row showed when the page opened.
    let initial: [String]
    @State var draft: [String]
    @Environment(\.dismiss) var dismiss
    /// The echo-set icon, 28 pt at the default text size, growing with Dynamic Type (HIG Typography; was a fixed 28).
    @ScaledMetric(relativeTo: .body) var iconSize: CGFloat = 28

    init(title: String, choices: [EWChoice], multi: Bool, icons: Bool = false,
         initial: [String], commit: @escaping ([String]) -> Void) {
        self.title = title
        self.choices = choices
        self.multi = multi
        self.icons = icons
        self.commit = commit
        self.initial = initial
        _draft = State(initialValue: initial)
    }

    var body: some View {
        List {
            Section {
                ForEach(choices, id: \.value) { c in
                    Button {
                        toggle(c.value)
                    } label: {
                        HStack {
                            if icons {
                                ForEach(c.label.components(separatedBy: " ＋ "), id: \.self) { name in
                                    if let asset = WuwaSchema.setIcons[name] {
                                        decorativeImage(asset)   // c.label beside says the names
                                            .resizable()
                                            .frame(width: iconSize, height: iconSize)
                                            .clipShape(RoundedRectangle(cornerRadius: 6))
                                    }
                                }
                            }
                            // P4 (快捷指令 › Custom 选周几, 日历 › Repeat): the option in the label colour, only the
                            // checkmark in the accent colour; a bare Button label in a List took the accent colour
                            Text(c.label).foregroundStyle(Color.primary)   // a Color: `.primary` is the accent's own level
                            Spacer()
                            if draft.contains(c.value) {
                                Image(systemName: "checkmark").foregroundStyle(.tint).accessibilityHidden(true)
                            }
                        }
                    }
                    // the checkmark is said as the row's selected state, as a native selection list does
                    // (AccessibilityTraits.isSelected: "The accessibility element is currently selected.")
                    .accessibilityAddTraits(draft.contains(c.value) ? .isSelected : Self.noTraits)
                }
            } footer: {
                // why ✓ is grey (shell-api 191, was the toast 「至少要留一个」 view.js:1399): HIG Entering data "make the
                // button available only after people enter the data you require"
                if blocked { Text("至少要留一个") }
                // a weekday list says whose week it is: the machine's options are the game's weekdays (MaaEnd
                // 「执行周期(游戏时间)」)
                else if ewIsWeekdays(choices) { Text("按游戏里的星期算。") }
            }
        }
        .readableColumn()   // iPhone Duo inner display: one centred column (Pages/Shell/ReadableColumn.swift)
        .navigationTitle(title)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                doneButton
                    .accessibilityLabel("完成")   // icon-only: named as EWLive's ✓ (index.html:921 aria-label 完成)
                    // grey until something changed, as Shortcuts' 「Done」 (P4); and while nothing is ticked (blocked)
                    .disabled(blocked || !changed)
            }
        }
    }

    /// ✓ in the prominent confirm style of the save bar's ✓ (SaveBar.swift confirmButton; HIG Toolbars: "Use the
    /// .prominent style for key actions such as Done or Submit."), as Calendar's and Passwords' filled ✓ (P4, P12).
    /// Android: the plain checkmark, as the save bar's.
    @ViewBuilder private var doneButton: some View {
        #if os(Android)
        Button { done() } label: { Image(systemName: "checkmark") }
        #else
        Button(role: .confirm) { done() }
        #endif
    }

    /// The ticks differ from what the row showed when the page opened.
    private var changed: Bool { Set(draft) != Set(initial) }

    /// Nothing ticked on a multi-choice page: MaaEnd ends the task on an empty list, so ✓ cannot write it back.
    private var blocked: Bool { ewChoiceResult(draft: draft, initial: initial, listed: choices.map { $0.value }, multi: multi) == .blocked }

    /// No traits. On Android not `[]`: skip-fuse-ui's AccessibilityTraits (SkipSwiftUI/System/Accessibility.swift:899-901)
    /// defines `init() { self = [] }`, and `[]` is SetAlgebra's init(arrayLiteral:), which calls init() — so an empty
    /// literal recursed until the main thread's stack overflowed (SIGSEGV in libSkipFuseUI.so, audit/android-crash-150820.txt):
    /// every row not ticked crashed the page, 鸣潮 无音区 on opening and 终末地 执行周期 on unticking a day (test pass 1, 问题 12).
    /// `rawValue: 0` is the same empty set without the literal; iOS keeps SwiftUI's own `[]`.
    static var noTraits: AccessibilityTraits {
        #if os(Android)
        AccessibilityTraits(rawValue: 0)
        #else
        []
        #endif
    }

    private func toggle(_ v: String) {
        if !multi {
            draft = [v]
        } else if let i = draft.firstIndex(of: v) {
            draft.remove(at: i)
        } else {
            draft.append(v)
        }
    }

    /// ✓: ewChoiceResult below.
    private func done() {
        switch ewChoiceResult(draft: draft, initial: initial, listed: choices.map { $0.value }, multi: multi) {
        case .unchanged: dismiss()
        case .blocked: return   // ✓ is disabled then; the footer says why
        case .commit(let next):
            commit(next)
            dismiss()
        }
    }
}

/// What ✓ on the choice page does with the ticked values (view.js:1146-1149).
enum EWChoiceResult: Equatable {
    /// The same set as when the page opened: close, no edit.
    case unchanged
    /// Nothing ticked: ✓ is disabled (multi: 「至少要留一个」; single: nothing to write).
    case blocked
    /// Write these back, in the option table's order.
    case commit([String])
}

/// view.js:1146-1149: written back in the option table's order; none at all is refused (MaaEnd ends the task).
/// A value the option table does not list (any more) stays, after the listed ones: it has no row to untick, and
/// dropping it on ✓ deleted it from the machine. The same set in another order is no change (edge audit 33): the
/// machine's order differing from the table's made a bare ✓ a 「待保存」 edit.
func ewChoiceResult(draft: [String], initial: [String], listed: [String], multi: Bool) -> EWChoiceResult {
    let next = listed.filter { draft.contains($0) } + draft.filter { !listed.contains($0) }
    if multi && Set(next) == Set(initial) { return .unchanged }
    if next.isEmpty { return .blocked }
    return .commit(next)
}


/// The seven weekdays MaaEnd lists for a schedule (values …Monday … …Sunday, in that order).
func ewIsWeekdays(_ choices: [EWChoice]) -> Bool {
    let days = ["Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"]
    return choices.count == 7 && zip(choices, days).allSatisfy { $0.value.hasSuffix($1) }
}

/// A multi-pick row's value. A weekday list says the days as Clock's Repeat does (「每天」, 「工作日」, 「周末」, else the
/// days: 「周一、三、五」) instead of a count to work out; any other list keeps 「已选 N/M」.
func ewPillsValue(_ choices: [EWChoice], _ items: [String]) -> String {
    let on = choices.enumerated().filter { items.contains($0.element.value) }
    guard ewIsWeekdays(choices) else { return "已选 \(on.count)/\(choices.count)" }
    let idx = on.map(\.offset)
    if idx.count == 7 { return "每天" }
    if idx == [0, 1, 2, 3, 4] { return "工作日" }
    if idx == [5, 6] { return "周末" }
    if idx.isEmpty { return "不跑" }
    // 「周一」 then 「三」, 「五」: the 周 said once, as Clock's 「Mon Wed Fri」 lists the days without repeating a word
    return on.enumerated().map { i, c in
        i == 0 || !c.element.label.hasPrefix("周") ? c.element.label : String(c.element.label.dropFirst())
    }.joined(separator: "、")
}
