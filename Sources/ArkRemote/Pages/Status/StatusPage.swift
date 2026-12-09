import SwiftUI

/// The 状态 tab: same blocks, rows and wording as the web page (maa-automation/web/view.js render(), 状态 part), in order:
/// device card, notices (现在在跑 / 刷声骸), action tiles, stamina, 停止一切 note, shift segmented control, 班次,
/// 刷声骸, 机器 switches, 月卡, 机器最近的回执. Standard controls only; Skip maps them to Android ones.
struct StatusPage: View {
    var data: StatusData
    var actions = StatusActions()
    /// The page's data as of now, for the 「查看全部」 page: skip-ui keeps the first navigationDestination closure a stack
    /// collects (Navigation.swift:869-872, NavigationDestination.equals is always true), so one capturing `data` showed
    /// the receipts of the App's first draw, even pushed afresh (test pass 1, 问题 9). nil: `data` (previews).
    var live: (() -> StatusData)? = nil

    @State var bossIndex = 1
    /// The 刷声骸 end on the phone's clock (the page uses one clock, the phone's); sent converted to the machine's. Starts at
    /// the moment the old machine-clock default 08:30 named.
    @State var echoUntil = phoneHHMM(fromMachine: "08:30")
    /// 按主词条收工 and its choices (2026-11-20): off is the old farm by time. 30 is the owner's own number (Gemini B chat 9108).
    @State var echoByStat = false
    @State var echoStat = "治疗效果加成"
    @State var echoSet = ""
    /// 要几个 as typed (a number field, not a Stepper: skip-ui's Android Stepper has no press-and-hold repeat, so 30 to
    /// 100 would be 70 taps on his Redmi; MonthCardRows' day field is the same kind of row).
    @State var echoCountText = "30"
    @State var echoNewUntil = ""
    /// The question of the command button just pressed, shown as a confirmationDialog drawn from that button (`StatusAsking`;
    /// reference P10 / N9: Calendar's discard confirmation; HIG Action sheets "Use an action sheet — not an alert — to
    /// offer choices related to an intentional action").
    @State var confirm: StatusAsk? = nil
    /// Whether the 「此刻在干」 subtask checklist inside 「现在在跑」 is expanded (collapsed by default to keep the card crisp).
    @State var runStepsOpen = false
    /// Android only: bumped every 30 s so 「X 分钟前」 and the 月卡 day count follow the clock (iOS: TimelineView in body).
    @State var tick = 0
    /// Sizes that follow Dynamic Type (HIG Typography; ScaledMetric): the resource icon of a stamina tile, and the
    /// Android-only machine dot (no computer symbol in skip-ui's Material table, Components/Image.swift).
    @ScaledMetric(relativeTo: .title2) var resIcon: CGFloat = 30
    @ScaledMetric(relativeTo: .body) var dotSide: CGFloat = 10
    @ScaledMetric(relativeTo: .caption) var runPointerH: CGFloat = 14
    @ScaledMetric(relativeTo: .caption) var runPointerW: CGFloat = 20
    @ScaledMetric(relativeTo: .caption) var runBarH: CGFloat = 9
    @ScaledMetric(relativeTo: .caption) var runThumbOuter: CGFloat = 16
    @ScaledMetric(relativeTo: .caption) var runThumbInner: CGFloat = 10
    @ScaledMetric(relativeTo: .caption) var segDot: CGFloat = 8
    @ScaledMetric(relativeTo: .caption) var stepIcon: CGFloat = 13
    /// A tappable line's least height (HIG Accessibility › Mobility: 44x44 pt), scaling with the text.
    @ScaledMetric(relativeTo: .body) var minTap: CGFloat = 44
    /// A reselect of the 状态 tab at its root (ContentView.reselect, D39): scroll to the top. Read in body, so the change
    /// redraws this page (Pages/Shell/TabReselect.swift).
    private var reselect: Int { TabReselect.shared.status }

    var body: some View {
        #if os(Android)
        // skip-ui's TimelineView is commented out (Animation/Timeline.swift:3) and skip-fuse-ui has none
        page.task {
            while !Task.isCancelled {
                let wait = ((live?().activeRun ?? data.activeRun) != nil) ? 2.0 : 30.0
                try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
                tick &+= 1
            }
        }
        #else
        // 「X 分钟前」 and the 月卡 day count are redrawn by the system's schedule; 2 s while a script progress bar is live
        TimelineView(.periodic(from: .now, by: data.activeRun != nil ? 2 : 30)) { _ in page }
        #endif
    }

    /// The machine at a glance: its card, the notices, the commands and the stamina tiles.
    @ViewBuilder private var overviewSections: some View {
        deviceCard
        notices
        // view.js:362: the 月卡 0–5 days reminder card, after the notices and before the tiles (Pages/Status/MonthCard*.swift)
        MonthCardReminder(today: MonthCardStore.today())
        actionTiles
        staminaSection
        estopSection
    }

    /// What runs when: the shift picker, every shift, 刷声骸, the machine's switches, 月卡 and the receipts.
    @ViewBuilder private var scheduleSections: some View {
        shiftPickerSection
        // every shift in one list right after the actions, as Clock's alarms (HIG Layout: "Group related items"): the
        // shifts were split into 这一趟 and 明日安排 with 刷声骸, 机器 and 月卡 between them
        shifts
        echoFarmSection
        machineSection
        MonthCardRows(today: MonthCardStore.today())
        receiptsSection
    }

    /// The emergency-stop note, while one is open.
    @ViewBuilder private var estopSection: some View {
        // top-level conditional sections go through listSection (Pages/Shell/SkipFixes.swift): a bare `if` leaves
        // an empty grey section on Android
        listSection("status-estop", ifLet: data.estopNote) { note in
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Text(note.title).foregroundStyle(.red)   // index.html:766 .estopnote .row label{color:var(--bad)}
                    Text(note.receipt).font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
    }

    /// The shift picker: which shift the game tabs edit and 现在跑一趟 runs.
    @ViewBuilder private var shiftPickerSection: some View {
        listSection("status-shift", if: !data.queues.isEmpty) {
            Section {
                Picker("班次", selection: Binding(get: { data.currentQueue }, set: { actions.selectQueue($0) })) {
                    ForEach(data.queues) { q in
                        Text(q.name).tag(q.name)
                    }
                }
                .pickerStyle(.segmented)
                #if !os(Android)
                .listRowInsets(EdgeInsets())   // skip-ui: listRowInsets unavailable (skip-fuse-ui List.swift:381)
                #endif
                // on the page ground, not in a card, as Health's D / W / M control (ios27-健康Steps详情), on both
                // platforms (skip-fuse-ui List.swift:336 has listRowBackground)
                .listRowBackground(Color.clear)
            } footer: {
                // the control has no title and, since the 班次 list below shows every shift, nothing on this page
                // changes when it is flipped: it picks the shift the game tabs edit and 现在跑一趟 runs (decision G1
                // keeps the control). HIG Segmented controls: "affect an object, state, or view"; say which.
                Text("选哪一班，方舟、终末地、鸣潮页改的就是这一班的安排，「现在跑一趟」也跑这一班。")
            }
        }
    }

    /// iPhone Duo's inner display held wider than tall: the overview and the schedule side by side, divided at the hinge
    /// when the device folds (Pages/Shell/DuoColumns.swift). Its reference, Health's Summary, fills the unfolded display
    /// with two columns that divide at the fold. Portrait, the outer display and Split View keep the one list.
    @ViewBuilder private var arranged: some View {
        #if !os(Android)
        DuoColumns {
            overviewSections
        } second: {
            scheduleSections
        }
        #else
        // the sections listed one by one, as before: skip-ui's List finds its sections by type (MonthCardRows.swift)
        List {
            deviceCard
            notices
            MonthCardReminder(today: MonthCardStore.today())
            actionTiles
            staminaSection
            estopSection
            shiftPickerSection
            shifts
            echoFarmSection
            machineSection
            MonthCardRows(today: MonthCardStore.today())
            receiptsSection
        }
        #endif
    }

    private var page: some View {
        let _ = tick
        return arranged
        // D39 on Android (the count only moves there, ContentView.reselect): a new List, whose new scroll state starts at
        // the real top. skip-ui's ScrollViewProxy reaches rows only (LazySupport.swift:250-288; a section header is a
        // count, :283), and the List's top inset and the first section's top (its rounded corners) are lazy items of
        // their own before the first row (List.swift:537-541, :438-470), so scrollTo(the device card) left them above
        // the screen: the card's top edge cut under 「游戏机遥控」 (0.4.4 final pass, replay step 40). skip-ui's own
        // scroll to item 0 (List.swift:233-237) runs only from a tap on the top bar (Navigation.swift:411-413).
        // .id resets the remembered list state through key() (AdditionalViewModifiers.swift:1730-1750). No animation.
        .id(reselect)
        .onChange(of: data.echoFarm?.from) { _, _ in echoNewUntil = "" }
        // 「查看全部」 and the 月卡 rows push by value (StatusRoute), so ContentView's path can pop them on a reselect (D39).
        // On the List, not a Section or row: skip-ui's List finds its sections by type (MonthCardRows.swift), and SwiftUI
        // wants navigationDestination outside lazy containers.
        .navigationDestination(for: StatusRoute.self) { route in
            switch route {
            case .receipts:
                StatusReceiptsPage(data: live ?? { [data] in data })
            case .monthCard(let g):
                MonthCardPage(game: g)
            }
        }
        // Android: a tap outside the time fields or back with the keyboard up checks them, as the web input's blur
        // (view.js:1235); without this the check waited for a tab switch
        .clearsFocusOnOutsideTap()
        // iOS: the number pad of 要几个 has no return key; a Done bar puts it away (EndfieldPage, MonthCardRows)
        .keyboardDone()
        // the title (the tab's name) is set by StatusTab's EWSaveBar
    }

    /// The small line under a switch row (pending.js:50-73; index.html:769-773): grey, red for 没生效, 「再发一次」 in link colour.
    @ViewBuilder private func tagLine(_ id: String) -> some View {
        switch data.switchTags[id] {
        case .unsaved(let t)?, .applied(let t)?:
            Text(t).font(.footnote).foregroundStyle(.secondary)
        case .sent(let t, let again)?:
            HStack(spacing: 6) {
                Text(t).font(.footnote).foregroundStyle(.secondary)
                if again { ResendButton { actions.resend(id) } }
            }
        case .bad(let t)?:
            HStack(spacing: 6) {
                Text(t).font(.footnote).foregroundStyle(.red)
                ResendButton { actions.resend(id) }
            }
        case nil:
            EmptyView()
        }
    }

    // MARK: device card

    /// The machine, as Find My's device card (reference P7 / N7: 原生-P7-查找-卡片-原尺寸.png): the device's symbol, its
    /// name in bold with the state, the last report under it in grey. The symbol is lit while the machine is on, as
    /// Home lights an accessory tile that is on (reference 首页机器行: 原生-苹果iOS27手册-家庭-Home标签.png).
    private var deviceCard: some View {
        Section {
            Label {
                // the name alone on the first line, the state and how fresh it is on the grey line under it, as Find My's
                // card puts 「This Mac」 and the time under the name (P7; HIG Writing: "Choose simple, plain language")
                VStack(alignment: .leading, spacing: 2) {
                    Text(data.deviceName).font(.headline)
                    Text(data.deviceHead.isEmpty ? data.deviceStatus : "\(data.deviceHead) · \(data.deviceStatus)")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            } icon: {
                deviceIcon
            }
        }
    }

    @ViewBuilder private var deviceIcon: some View {
        #if os(Android)
        // desktopcomputer is not in skip-ui's Material table (Components/Image.swift composeSymbolName)
        Circle().fill(data.dotOn ? Color.green : Color.secondary).frame(width: dotSide, height: dotSide)
            .accessibilityHidden(true)
        #else
        Image(systemName: "desktopcomputer").foregroundStyle(data.dotOn ? Color.green : Color.secondary)
            .accessibilityHidden(true)   // the text beside says 开机中 / 关机
        #endif
    }

    // MARK: notices

    /// Distinct native colour per game script so MAA / MaaEnd / OK-WW are unmistakable on the live progress bar.
    static func scriptColor(_ script: String) -> Color {
        switch script {
        case "MAA": return Color.blue
        case "MaaEnd": return Color.orange
        case "OK-WW": return Color.purple
        default: return Color.accentColor
        }
    }

    @ViewBuilder private func activeRunCard(_ run: StatusActiveRun) -> some View {
        let now = Date()
        let color = Self.scriptColor(run.script)
        let segs = run.effectiveSegments
        let weights = run.segmentWeights(at: now)
        let activeIdx = run.activeSegmentIndex
        let activeFrac = run.activeSegmentFraction(at: now)
        let activePct = run.activeSegmentPercent(at: now)
        let shiftPct = run.shiftPercent(at: now)
        let qLine = run.queueLine
        let canExpand = !run.steps.isEmpty || segs.count > 1
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label {
                    Text("\(run.name) · \(run.script)").font(.headline)
                } icon: {
                    Image(systemName: "play.fill").foregroundStyle(color)
                }
                Spacer()
                // text colour, not the game's: orange text is 2.2:1 on a light row (HIG Accessibility: bold text 3:1)
                Text("\(shiftPct)%").font(.headline).tabularDigits()
            }
            if !qLine.isEmpty {
                Text(qLine)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            // True multi-color proportional timeline bar: done games retain their real actualSec width in solid color,
            // running game splits solid/tinted at the live vector thumb + triangle pointer, pending games show tinted slices.
            GeometryReader { geo in
                let totalW = max(1, geo.size.width)
                let segGap: CGFloat = segs.count > 1 ? 3 : 0
                let usableW = max(1, totalW - segGap * CGFloat(max(0, segs.count - 1)))
                let sumWeight = max(1.0, weights.reduce(0, +))
                let rawWidths: [CGFloat] = weights.map { max(12, usableW * CGFloat($0 / sumWeight)) }
                let rawSum = max(1, rawWidths.reduce(0, +))
                let normWidths: [CGFloat] = rawWidths.map { $0 * usableW / rawSum }
                let activeStartX: CGFloat = (0..<activeIdx).reduce(0) { acc, i in
                    acc + (i < normWidths.count ? normWidths[i] : 0) + segGap
                }
                let activeW: CGFloat = activeIdx < normWidths.count ? normWidths[activeIdx] : usableW
                let rawTipX = activeStartX + activeW * CGFloat(activeFrac)
                let tipX = max(runThumbOuter / 2, min(totalW - runThumbOuter / 2, rawTipX))
                VStack(alignment: .leading, spacing: 1) {
                    Image(systemName: "arrowtriangle.down.fill")
                        .resizable()
                        .scaledToFit()
                        .foregroundStyle(color)
                        .frame(width: runPointerW, height: runPointerH)
                        .offset(x: max(0, min(totalW - runPointerW, tipX - runPointerW / 2)))
                        .accessibilityHidden(true)
                    ZStack(alignment: .leading) {
                        HStack(spacing: segGap) {
                            ForEach(segs) { seg in
                                let segColor = Self.scriptColor(seg.script)
                                let w = seg.order < normWidths.count ? normWidths[seg.order] : usableW
                                ZStack(alignment: .leading) {
                                    Capsule()
                                        .fill(seg.status == .done ? segColor : segColor.opacity(0.22))
                                        .frame(width: w, height: runBarH)
                                    if seg.status == .running {
                                        let fillW = max(min(w, runBarH), min(w, w * CGFloat(activeFrac)))
                                        Capsule()
                                            .fill(segColor)
                                            .frame(width: fillW, height: runBarH)
                                    }
                                }
                                .frame(width: w, height: runBarH, alignment: .leading)
                            }
                        }
                        ZStack {
                            Circle()
                                .fill(Color.white)
                                .frame(width: runThumbOuter, height: runThumbOuter)
                                // a soft edge, as the system slider's thumb: the white ring vanished on a light row
                                .shadow(color: Color.black.opacity(0.3), radius: 1.5, x: 0, y: 0.5)
                            Circle()
                                .fill(color)
                                .frame(width: runThumbInner, height: runThumbInner)
                        }
                        .offset(x: max(0, tipX - runThumbOuter / 2))
                    }
                    .frame(width: totalW, height: runThumbOuter, alignment: .leading)
                }
            }
            .frame(height: runPointerH + runThumbOuter + 2)
            // Segment color legend directly under the bar (strictly matching AUTO-MAS queue order).
            if segs.count > 1 {
                HStack(spacing: 12) {
                    ForEach(segs) { seg in
                        let segColor = Self.scriptColor(seg.script)
                        HStack(spacing: 4) {
                            segMark(seg.status, segColor)
                            if seg.status == .done {
                                Text("\(seg.shortName) \(seg.doneMinutesLabel)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            } else if seg.status == .running {
                                Text("\(seg.shortName) \(activePct)%")
                                    .font(.caption)
                                    .fontWeight(.semibold)
                                    .tabularDigits()
                            } else {
                                Text(seg.shortName)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    Spacer(minLength: 0)
                }
            }
            // Collapsible 「此刻在干」 action row + full subtask checklist & per-game breakdown.
            if canExpand {
                Button {
                    runStepsOpen.toggle()
                } label: {
                    HStack(alignment: .center, spacing: 6) {
                        Text(run.stepLine(at: now))
                            .font(.subheadline)
                            .foregroundStyle(.primary)
                            .multilineTextAlignment(.leading)
                        Spacer(minLength: 4)
                        HStack(spacing: 3) {
                            Text(runStepsOpen ? "收起" : "展开")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Image(systemName: runStepsOpen ? "chevron.up" : "chevron.down")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .accessibilityHidden(true)   // 「展开」/「收起」 beside says it
                        }
                    }
                    // the whole line at a control's height takes the tap, not only its ~20 pt words (HIG: 44x44 pt)
                    .frame(maxWidth: .infinity, minHeight: minTap, alignment: .leading)
                    #if !os(Android)
                    .contentShape(Rectangle())
                    #endif
                }
                .buttonStyle(.plain)
            } else {
                Text(run.stepLine(at: now))
                    .font(.subheadline)
                    .foregroundStyle(.primary)
            }
            if runStepsOpen && canExpand {
                Divider()
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(run.steps) { st in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Group {
                                if st.status == .done {
                                    Image(systemName: "checkmark.circle.fill")
                                        .font(.caption)
                                        .foregroundStyle(color)
                                } else if st.status == .running {
                                    Image(systemName: "play.fill")
                                        .font(.caption2)
                                        .foregroundStyle(color)
                                } else {
                                    ring(Color.secondary).frame(width: segDot, height: segDot)
                                }
                            }
                            .frame(width: stepIcon, alignment: .center)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(st.detail.isEmpty ? st.title : "\(st.title) · \(st.detail)")
                                    .font(.footnote)
                                    .fontWeight(st.status == .running ? .semibold : .regular)
                                    .foregroundStyle(st.status == .pending ? .secondary : .primary)
                            }
                            Spacer(minLength: 4)
                            if st.status == .running {
                                Text("进行中")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            } else if st.status == .done && !st.clockText.isEmpty {
                                Text(st.clockText)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    if segs.count > 1 {
                        if !run.steps.isEmpty { Divider() }
                        ForEach(segs) { seg in
                            let segColor = Self.scriptColor(seg.script)
                            let estMins = max(1, Int((Double(seg.estSec) / 60.0).rounded()))
                            let elMins = max(1, Int((Double(run.elapsedSec(at: now)) / 60.0).rounded()))
                            HStack(spacing: 8) {
                                segMark(seg.status, segColor)
                                Text(seg.name)
                                    .font(.footnote)
                                    .fontWeight(seg.status == .running ? .semibold : .regular)
                                    .foregroundStyle(seg.status == .pending ? .secondary : .primary)
                                Spacer()
                                if seg.status == .done {
                                    Text("已跑完 · 耗时 \(seg.doneMinutesLabel)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                } else if seg.status == .running {
                                    Text(elMins > estMins ? "运行中 · 已跑 \(elMins) 分（原预计 \(estMins) 分）" : "运行中 · 已跑 \(elMins) 分 / 预计 \(estMins) 分")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                } else {
                                    Text("待跑 · 预计 \(estMins) 分")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }
            HStack {
                Text(run.shiftRemainingText(at: now)).font(.footnote).foregroundStyle(.secondary)
                Spacer()
                Text(run.shiftEtaText(at: now)).font(.footnote)
            }
            Text("改「\(run.name)」会等它跑完生效，改其他游戏立即生效").font(.footnote).foregroundStyle(.secondary)
        }
    }

    /// ✓ done, ● running, ○ waiting: a shape apiece, not a paler shade that all but vanished in dark mode (HIG
    /// Accessibility: "Convey information with more than color alone").
    @ViewBuilder private func segMark(_ status: StatusRunSegmentState, _ c: Color) -> some View {
        switch status {
        case .done:
            Image(systemName: "checkmark.circle.fill").font(.caption2).foregroundStyle(c).accessibilityHidden(true)
        case .running:
            Circle().fill(c).frame(width: segDot, height: segDot)
        case .pending:
            ring(c).frame(width: segDot, height: segDot)
        }
    }

    /// An open circle. The concrete type picks one of skip-fuse-ui's two same-signature strokeBorder overloads.
    private func ring(_ c: Color) -> StrokeBorderShapeView<Circle, Color, EmptyView> { Circle().strokeBorder(c, lineWidth: 1.5) }

    @ViewBuilder private var notices: some View {
        listSection("status-busy", if: data.online && (data.activeRun != nil || !data.busy.isEmpty)) {
            Section("现在在跑") {
                if let run = data.activeRun {
                    activeRunCard(run)
                } else {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(data.busy.joined(separator: "、"))
                        Text("改正在跑的游戏会等它跑完生效，改其他游戏立即生效").font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
        }
        listSection("status-alarm-hold", ifLet: data.alarmHoldReason) { reason in
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Text("故障留机锁已开启").font(.subheadline)
                    Text(reason).font(.footnote).foregroundStyle(.secondary)
                }
                Button("解除故障留机锁") { confirm = actions.clearAlarmHold() }
                    .modifier(StatusAsking(ask: $confirm, anchor: "alarm_hold", confirm: actions.confirm))
            }
        }
        listSection("status-queued-cmds", if: !data.queuedCommands.isEmpty) {
            Section {
                ForEach(data.queuedCommands) { item in
                    HStack(alignment: .firstTextBaseline) {
                        Text(item.summary)
                        Spacer()
                        Text(item.atText).font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: true, vertical: false)
                    }
                }
            } header: {
                Text("待执行指令")
            } footer: {
                Text(data.online ? "机器正在处理或等待当前游戏跑完后依次执行。" : "机器关机期间收到的指令，下次开机自动按顺序执行。")
            }
        }
        listSection("status-manual-shutdown", ifLet: data.manualShutdownQueue) { q in
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Text("已约定：补跑「\(q)」完后自动关机").font(.subheadline)
                    Text("如临时不想关机，在下方打开「下次跑完不关机」即可取消").font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        listSection("status-echofarm", ifLet: data.echoFarm) { ef in
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Text("正在刷「\(ef.name)」")
                    if ef.byStat {
                        echoFarmCount(ef)
                    } else {
                        echoFarmProgress(ef)
                    }
                    // the phone's clock only, as every time on the page (审查 B4); by stat 到 is the latest stop, not the end
                    Text((ef.byStat ? "没捡够最晚也在 \(ef.untilLocal) 停" : "刷到 \(ef.untilLocal) 为止")
                         + (ef.fromLocal.isEmpty ? "" : "，\(ef.fromLocal) 开始"))
                        .font(.footnote).foregroundStyle(.secondary)
                }
                // a farm by main stat stops on its count: the time is only the latest it runs
                Button(ef.byStat ? "改最晚时刻" : "改收工时刻") { confirm = actions.changeEchoFarmUntil(newUntil(ef)) }
                    .disabled(statusTimeHHMM(newUntil(ef)) == nil)
                    .modifier(StatusAsking(ask: $confirm, anchor: "echo_farm_until", confirm: actions.confirm))
                Button("提前收工", role: .destructive) { confirm = actions.stopEchoFarm() }
                    .modifier(StatusAsking(ask: $confirm, anchor: "echo_farm_stop", confirm: actions.confirm))
            } header: {
                Text("刷声骸")
            } footer: {
                // HIG Entering data: the button is grey until the entry is valid, and this line says why
                if statusTimeHHMM(newUntil(ef)) == nil { Text("时刻填成 08:30 这种") }
            }
        }
    }

    /// While farming: the time left and how far along, as Clock's running timer shows its time left over a ring (his
    /// iPhone Duo, 10-26 03:34; HIG Progress indicators "When possible, use a determinate progress indicator."; review
    /// 10-26 #3). iOS: the system's timer progress view and timer text run by themselves; nothing here redraws them.
    /// Android (2026-11-20, his only phone is the Redmi): skip-ui has neither, which kept this iOS-only; a plain
    /// determinate bar and 「还剩 X 小时 Y 分」, redrawn by the page's 30 s tick.
    @ViewBuilder private func echoFarmProgress(_ ef: StatusEchoFarm) -> some View {
        #if os(Android)
        let _ = tick
        if let end = ef.untilDate, end > Date() {
            if let start = ef.fromDate, start < end {
                ProgressView(value: min(1.0, max(0.0, Date().timeIntervalSince(start) / end.timeIntervalSince(start))))
            }
            Text(statusSpan("还剩", safeInt(end.timeIntervalSinceNow / 60) ?? 0))
                .font(.footnote).foregroundStyle(.secondary)
        }
        #else
        if let end = ef.untilDate, end > Date() {
            if let start = ef.fromDate, start < end {
                ProgressView(timerInterval: start...end) {
                    EmptyView()
                } currentValueLabel: {
                    (Text("还剩 ") + Text(end, style: .timer)).monospacedDigit()
                }
            } else {
                (Text("还剩 ") + Text(end, style: .timer)).monospacedDigit()
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        #endif
    }

    /// Farming by main stat (relay, 2026-11-20): a bar of 已出 / 目标数 - the only thing that ends it - and under it what
    /// this farm picked up, the unread and the relay's estimate, said to be one (statusEchoCountNote). The counts are the
    /// relay's last look (every few minutes), not live.
    @ViewBuilder private func echoFarmCount(_ ef: StatusEchoFarm) -> some View {
        ProgressView(value: Double(min(max(ef.got, 0), ef.targetCount)), total: Double(ef.targetCount))
        Text("「\(ef.targetName)」已出 \(ef.got) / \(ef.targetCount) 个")
        Text(statusEchoCountNote(ef)).font(.footnote).foregroundStyle(.secondary)
    }

    /// The 收工 time 改收工时刻 sends, on the phone's clock: the one picked below, else the machine's current 到 on that clock.
    private func newUntil(_ ef: StatusEchoFarm) -> String { echoNewUntil.isEmpty ? phoneHHMM(fromMachine: ef.until) : echoNewUntil }

    // MARK: action tiles

    private var actionTiles: some View {
        Section {
            Button { confirm = actions.runNow() } label: {
                tileLabel("现在跑一趟", data.currentQueue.isEmpty ? "" :
                          (data.nextAt.isEmpty ? data.currentQueue : "\(data.currentQueue) · 下一趟 \(data.nextAt)"),
                          tint: .blue) {
                    // the three actions in one symbol family, a filled circle each (HIG Icons: "consistent size, level of
                    // detail, stroke thickness (or weight)"; review 10-26 #5: play.fill / arrow.clockwise / stop.fill)
                    #if os(Android)
                    Image(systemName: "play.fill")
                    #else
                    Image(systemName: "play.circle.fill")
                    #endif
                }
            }
            .modifier(StatusAsking(ask: $confirm, anchor: "run_now", confirm: actions.confirm))
            // iOS: no 刷新 row; pulling the list down refreshes. His only words on it (09-02 10:29): 「手动刷新作为兜底选项
            // 而不是经常行为」. Its reference, Find My › a device, has no refresh action, and Mail refreshes by pulling only;
            // his 10-26 07:2x: what he never said follows the closest Apple page.
            #if os(Android)
            Button { actions.refresh() } label: {
                // the icon stays put while a refresh runs: the pull to refresh shows the one progress indicator (HIG
                // Progress indicators: "Display a progress indicator in a consistent location."); in the tint of the
                // row's text, as the other two rows
                // no second line: how fresh the state is is said once, on the device card above (「17 秒前更新」)
                tileLabel("刷新", "", tint: .blue) {
                    symbol("arrow.clockwise.circle.fill", android: "Icons.Outlined.Refresh")
                }
            }
            #endif
            Button(role: .destructive) { confirm = actions.stopAll() } label: {
                tileLabel("停止一切", "脚本和游戏", tint: .red) {
                    // no Material stop icon in skip-ui's table (Components/Image.swift): its close glyph
                    symbol("stop.circle.fill", android: "Icons.Filled.Close")
                }
            }
            .modifier(StatusAsking(ask: $confirm, anchor: "estop", confirm: actions.confirm))
        }
    }

    /// The row's icon and words as the system's Label, so the three icons share one column and the words and the
    /// separators line up (HIG Layout: "Align elements to make them easier to scan."; the icons were 12, 20 and 13 pt
    /// wide in an HStack, the words starting at 67, 72 and 69.5 pt).
    private func tileLabel<Icon: View>(_ title: String, _ sub: String, tint: Color,
                                       @ViewBuilder icon: () -> Icon) -> some View {
        Label {
            // a list row that acts is drawn in the tint (red for the destructive role), its detail in grey, as Find My's
            // device actions (reference P7) and Settings' 「Sign Out」
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if !sub.isEmpty { Text(sub).font(.footnote).foregroundStyle(Color.secondary) }
            }
        } icon: {
            // the title beside names the action: the icon is decorative (HIG VoiceOver: "Exclude purely decorative images")
            icon().foregroundStyle(tint).accessibilityHidden(true)
        }
    }

    // MARK: stamina

    /// view.js numTiles(): three tiles 2 + 1 (the last one spans the row), each with the resource's own icon (view.js:266
    /// RES → Module.xcassets res-ak / res-ef / res-ww). Each tile is a system GroupBox read as Health's Summary card
    /// (reference P1 / N1: ios27-健康Summary-满数据-1.png): the name in its category colour, the value large and bold in
    /// the primary colour, the cap and the time it fills small and grey. Before the first reading the tiles show
    /// redacted placeholders (HIG Loading: "consider showing placeholder text, graphics, or animations as content
    /// loads") and 「正在读取…」 under them (view.js:293-297).
    @ViewBuilder private var staminaSection: some View {
        listSection("status-stamina", ifLet: data.stamina) { (tiles: [StatusStamina]) in
            // placeholder values of a typical length, drawn redacted
            let shown = tiles.isEmpty
                ? [StatusStamina(label: "明日方舟 理智", value: 100, cap: 135, sub: "今天 00:00 回满"),
                   StatusStamina(label: "终末地 理智", value: 100, cap: 240, sub: "今天 00:00 回满"),
                   StatusStamina(label: "鸣潮 波片", value: 100, cap: 240, sub: "今天 00:00 回满")]
                : tiles
            Section {
                Group {
                    #if !os(Android)
                    // two columns, as Health's Summary keeps its Pinned cards: a card left alone stays half width, and on
                    // iPhone Duo an even number of columns divides cleanly at the hinge (HIG Designing for iPhone Duo: "In a
                    // grid-style layout, prefer an even number of columns so content divides cleanly")
                    Grid(horizontalSpacing: 10, verticalSpacing: 10) {
                        GridRow {
                            staminaTile(shown[0], placeholder: tiles.isEmpty)
                            if shown.count > 1 { staminaTile(shown[1], placeholder: tiles.isEmpty) }
                        }
                        if shown.count > 2 {
                            GridRow {
                                staminaTile(shown[2], placeholder: tiles.isEmpty)
                                Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                            }
                        }
                    }
                    #else
                    VStack(spacing: 10) {
                        HStack(spacing: 10) {
                            staminaTile(shown[0], placeholder: tiles.isEmpty)
                            if shown.count > 1 { staminaTile(shown[1], placeholder: tiles.isEmpty) }
                        }
                        if shown.count > 2 { staminaTile(shown[2], placeholder: tiles.isEmpty) }
                    }
                    #endif
                }
                #if !os(Android)
                // Health's Summary: each card on the grouped page ground, not inside a row (a GroupBox in a row has the
                // row's own colour in dark mode); skip-ui: listRowInsets unavailable, its GroupBox draws its own ground
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
                #endif
            } footer: {
                if tiles.isEmpty { Text("正在读取…") }
                else if !data.staminaSource.isEmpty { Text(staminaFooter) }
            }
        }
    }

    /// When the numbers were read. iOS says only when, not how to refresh (HIG Progress indicators: "don't use it to
    /// explain how to perform a refresh. Instead, provide information of value about the content being refreshed.";
    /// review 10-26 #6).
    private var staminaFooter: String {
        #if os(Android)
        return "\(data.staminaSource) 读取，下拉刷新会重新读"
        #else
        return "\(data.staminaSource) 读取"
        #endif
    }

    /// A shift's time: prominent on iOS (regular weight), headline on Android.
    private static var shiftTimeFont: Font {
        #if os(Android)
        return .headline
        #else
        return .title
        #endif
    }

    private static let staminaIcon = ["明日方舟 理智": "res-ak", "终末地 理智": "res-ef", "鸣潮 波片": "res-ww"]

    private func staminaTile(_ t: StatusStamina, placeholder: Bool) -> some View {
        let icon = Self.staminaIcon[t.label] ?? "res-ak"
        return GroupBox {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .top) {
                    decorativeImage(icon).resizable().scaledToFit().frame(width: resIcon, height: resIcon)   // t.label names it
                    Spacer()
                    if t.error == nil {
                        HStack(alignment: .firstTextBaseline, spacing: 1) {
                            Text(t.value.map(String.init) ?? "–").font(.title2).bold().tabularDigits()
                            if let cap = t.cap { Text("/\(cap)").font(.footnote).foregroundStyle(.secondary) }
                        }
                        .redacted(reason: placeholder ? .placeholder : [])
                    }
                }
                // body colour on both: the tile is not tappable, and blue is the colour of the tappable rows above (HIG
                // Color "using the same or similar color to stylize noninteractive text is confusing"; review 10-26 #2);
                // Find My's detail tiles title in black too, the game told apart by its icon and name. Android drew the
                // game's colour: orange 2.0:1 and teal 2.3:1 on the tile (HIG Accessibility: bold text 3:1)
                Text(t.label).font(.subheadline).bold()
                if let err = t.error {
                    Text(err).font(.footnote).foregroundStyle(.red)
                } else if !t.sub.isEmpty {
                    Text(t.sub).font(.footnote).foregroundStyle(.secondary)
                        .redacted(reason: placeholder ? .placeholder : [])
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        #if os(iOS)
        // the colour of a grouped list's cards, so a tile reads as one of Health's Summary cards in light and dark
        .backgroundStyle(Color(uiColor: .secondarySystemGroupedBackground))
        #endif
    }

    // MARK: 班次

    @ViewBuilder private func planRows(_ blocks: [StatusPlanBlock]) -> some View {
        ForEach(blocks) { b in
            if let q = b.queueName {
                // Shift schedule row: time in bold, under it the shift and today's toggle state.
                Toggle(isOn: Binding(get: { b.runsToday }, set: { actions.setRunsToday(q, $0) })) {
                    VStack(alignment: .leading, spacing: 2) {
                        // a skipped shift's row has its time from the shift's 时刻; only an older relay leaves it out
                        if b.shownTime.isEmpty {
                            Text(q)
                        } else {
                            Text(b.shownTime).font(Self.shiftTimeFont).tabularDigits()
                        }
                        Text([b.shownTime.isEmpty ? "" : q, b.switchLine].filter { !$0.isEmpty }.joined(separator: " · "))
                            .font(.footnote).foregroundStyle(.secondary)
                        let more = [b.machineNote, b.after].filter { !$0.isEmpty }.joined(separator: " · ")
                        if !more.isEmpty { Text(more).font(.footnote).foregroundStyle(.secondary) }
                        tagLine(StatusSwitchID.queue(q))
                    }
                }
                // today's run is over: skip_today is for today only (the relay refuses another day), so the switch could
                // change nothing; Clock's switch always acts on the ring its row names
                .disabled(b.passedToday || b.unscheduled)
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    Text(b.shownTime).font(Self.shiftTimeFont).tabularDigits()
                    let sub = [b.machineNote, b.after].filter { !$0.isEmpty }.joined(separator: " · ")
                    if !sub.isEmpty { Text(sub).font(.footnote).foregroundStyle(.secondary) }
                }
            }
            // ids carry the block: the same game sits in several blocks, and skip-ui keys a List's rows by ForEach id, so
            // two equal ids crash its LazyColumn ("Key … was already used")
            ForEach(b.games.map { StatusPlanGameRow(block: b.id, game: $0) }) { r in
                VStack(alignment: .leading, spacing: 2) {
                    Text(r.game.name)
                    // every game row says what it runs, as its siblings do; a game the machine gave no line for says so
                    Text(r.game.hints.isEmpty ? "没读到这一项明天跑什么" : r.game.hints.joined(separator: "，"))
                        .font(.footnote).foregroundStyle(.secondary)
                    if !r.game.warning.isEmpty {
                        // beside the game it is about, in the page's one warning style (机器 section's warningLabel)
                        warningLabel(r.game.warning).font(.footnote)
                    }
                }
            }
        }
    }

    @ViewBuilder private var shifts: some View {
        Section {
            if data.plan.isEmpty {
                let scripts = data.queues.first(where: { $0.name == data.currentQueue })?.scripts ?? []
                VStack(alignment: .leading, spacing: 2) {
                    Text(data.currentQueue.isEmpty ? "班次" : data.currentQueue)
                    Text(scripts.isEmpty ? "机器还没上报排班" : scripts.map { StatusData.ownerName[$0] ?? $0 }.joined(separator: " → "))
                        .font(.footnote).foregroundStyle(.secondary)
                }
            } else {
                planRows(data.plan)
            }
        } header: {
            Text("班次")
        } footer: {
            // the game lines are the plan for tomorrow (plan.py next_plan) while the switches act on today: said once
            let lines = (data.plan.contains { !$0.games.isEmpty } ? ["各班下面列的是明天要跑的内容。"] : []) + data.planFoot
            if !lines.isEmpty { Text(lines.joined(separator: "\n")) }
        }
    }

    // MARK: 刷 4C 声骸

    private var echoFarmSection: some View {
        Section {
            if let ef = data.echoFarm {
                // echofarm.py retime (363-384) resolves the time like a start: one already past is tomorrow's (审查 A2: the
                // old 「已经过了的时刻＝立刻收工」 sent a farm on for another day); stopping now is 「提前收工」. view.js:398 #efnew
                // starts at the current 到; picked with the system time picker, not typed (user 20:12, via 验收)
                // the picker beside the title, labels hidden: as its label, the two-line hint pushed iOS's time capsule
                // under it, at the left (test pass 7)
                HStack(spacing: 12) {
                    rowTitle(ef.byStat ? "改成最晚刷到几点" : "改成刷到几点", "已过算明天；马上停按「提前收工」")
                    DatePicker(ef.byStat ? "改成最晚刷到几点" : "改成刷到几点",
                               selection: hhmmBinding($echoNewUntil, else: phoneHHMM(fromMachine: ef.until)),
                               displayedComponents: .hourAndMinute)
                        .labelsHidden()
                }
            } else {
                // the name left and the value right on one line, as Calendar's 「Repeat」 row (P10): the value is the option's
                // name alone, as Calendar's menu shows 「Never」; the list keeps the game's order (footer)
                // 讨伐强敌, then the weekly bosses, with a separator between the two groups (HIG Menus: "To help people
                // visually distinguish such groups, use a separator."). Not a Section: skip-ui's Picker keeps only tagged
                // children (Picker.swift processPickerContent), so a Section's rows would vanish on Android, while the
                // untagged Divider is skipped there; the 「周本」 in each weekly name tells the groups apart on Android.
                Picker(selection: $bossIndex) {
                    ForEach(data.bosses.filter { !$0.weekly }) { b in Text(b.name).tag(b.id) }
                    Divider()
                    ForEach(data.bosses.filter { $0.weekly }) { b in Text(b.name).tag(b.id) }
                } label: {
                    Text("打哪个")
                }
                .pickerStyle(.menu)
                .menuValueGrey()
                // by main stat (relay, 2026-11-20): stop once this farm has picked up so many of one stat (and set) - the
                // owner's 「收工要确认真的刷到」; the time below becomes the latest it runs
                Toggle(isOn: $echoByStat) {
                    rowTitle("按主词条收工", "捡满想要的才停")
                }
                if echoByStat {
                    Picker(selection: $echoStat) {
                        ForEach(statusEchoStats, id: \.self) { st in Text(st).tag(st) }
                    } label: {
                        Text("主词条")
                    }
                    .pickerStyle(.menu)
                    .menuValueGrey()
                    Picker(selection: $echoSet) {
                        Text("不限套装").tag("")
                        ForEach(statusEchoSets, id: \.self) { st in Text(st).tag(st) }
                    } label: {
                        Text("套装")
                    }
                    .pickerStyle(.menu)
                    .menuValueGrey()
                    // Health's Add Data row, as the month card's: the title takes its natural width on the left and the
                    // number field takes the rest on the right. Not `rowTitle` with maxWidth .infinity: on iOS that
                    // combined with .layoutPriority(1) would starve the field, and on Android skip-ui's HStackRow (v2)
                    // splits two flexible children 50/50 and squeezes the two-line title; layoutImplementationVersion(0)
                    // uses Compose Row where the unweighted title is measured first and TextField's fillWidth gets weight(1).
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("要几个")
                            Text("这一趟捡满这么多才停").font(.footnote).foregroundStyle(.secondary)
                        }
                        #if !os(Android)
                        .layoutPriority(1)
                        #endif
                        echoCountField
                    }
                    #if os(Android)
                    .layoutImplementationVersion(0)
                    #endif
                }
                // view.js:174-176 echoFarmBlock: title + explanation left, the time right of them; picked, not typed. The
                // hint is the one fact the name does not give, in one short clause (HIG Lists and tables: "Keep item text
                // succinct"; 到点收工 is the row name itself)
                HStack(spacing: 12) {
                    rowTitle(echoByStat ? "最晚刷到几点" : "刷到几点", "已过算明天")
                    DatePicker(echoByStat ? "最晚刷到几点" : "刷到几点",
                               selection: hhmmBinding($echoUntil, else: phoneHHMM(fromMachine: "08:30")),
                               displayedComponents: .hourAndMinute)
                        .labelsHidden()
                }
                Button("开始刷") { confirm = actions.startEchoFarm(bossIndex, echoUntil, echoTarget) }
                .disabled(StatusCommands.echoFarmProblem(boss: bossIndex, until: echoUntil, target: echoTarget) != nil)
                .modifier(StatusAsking(ask: $confirm, anchor: "echo_farm", confirm: actions.confirm))
            }
        } header: {
            // 4C is the players' word for a 4-cost echo: said in plain words
            Text("刷声骸（4 费）")
        } footer: {
            // 打哪个's explanation; HIG Entering data: 开始刷 is grey until a boss and a time are there, and a line says why
            if data.echoFarm == nil {
                let why = StatusCommands.echoFarmProblem(boss: bossIndex, until: echoUntil, target: echoTarget)
                Text((["先列「讨伐强敌」，再列周本，都按游戏里列表的顺序排。刷的期间不花波片、不领周本奖励。"]
                        + (echoByStat ? ["按主词条收工：只数这一趟捡到的，不算背包里原有的；捡起时的提示读不出的不算数。"] : [])
                        + (why.map { [$0] } ?? []))
                        .joined(separator: "\n"))
            }
        }
    }

    /// What 开始刷 sends with 按主词条收工 on (nil off); a 要几个 that is not a number in range goes as 0, which
    /// echoFarmProblem names under the section while 开始刷 stays grey.
    private var echoTarget: StatusEchoTarget? {
        echoByStat ? StatusEchoTarget(stat: echoStat, set: echoSet, count: statusEchoCount(echoCountText) ?? 0) : nil
    }

    /// 要几个: digits, right-aligned, the number pad (MonthCardRows.dayField's kind); the prompt gives the range.
    @ViewBuilder private var echoCountField: some View {
        // No fixed width (HIG Layout) and no maxWidth .infinity wrapper: SwiftUI TextField fills the remaining space
        // beside the .layoutPriority(1) title, and skip-ui's Android TextField (TextField.swift fillWidth) gets
        // weight(1) inside the layoutImplementationVersion(0) Compose Row after the unweighted title is measured.
        let field = TextField("要几个", text: $echoCountText, prompt: Text("1–\(statusEchoMaxCount)"))
            .multilineTextAlignment(.trailing)
            .autocorrectionDisabled()
        #if os(macOS)
        field
        #else
        field.keyboardType(.numberPad)
        #endif
    }

    /// A row's title with its grey explanation under it (web `<label>title<span class="hint">…</span></label>`), taking
    /// the room left of the row's control.
    private func rowTitle(_ title: String, _ hint: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
            Text(hint).font(.footnote).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// A phone time 「HH:MM」 as the Date a time picker shows, and back. The same calendar both ways, on today's date in the
    /// phone's zone, so the picker shows exactly the stored 「HH:MM」; StatusCommands converts it to the machine's clock.
    private func hhmmBinding(_ text: Binding<String>, else fallback: String) -> Binding<Date> {
        Binding(
            get: {
                let hm = (statusTimeHHMM(text.wrappedValue) ?? statusTimeHHMM(fallback) ?? "08:30").split(separator: ":")
                let cal = Calendar.current
                return cal.date(bySettingHour: Int(hm[0]) ?? 8, minute: Int(hm[1]) ?? 30, second: 0,
                                of: cal.startOfDay(for: Date())) ?? Date()
            },
            set: { d in
                let c = Calendar.current.dateComponents([.hour, .minute], from: d)
                text.wrappedValue = "\(pad2(c.hour ?? 0)):\(pad2(c.minute ?? 0))"
            }
        )
    }

    // MARK: 机器 (schema.js RELAY_SWITCHES, tab 状态)

    private var machineSection: some View {
        Section {
            Toggle(isOn: Binding(get: { data.skipShutdown }, set: { actions.setSkipShutdown($0) })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("下次跑完不关机")
                    Text(skipShutdownRule).font(.footnote).foregroundStyle(.secondary)
                    tagLine(StatusSwitchID.skipShutdown)
                }
            }
            Toggle(isOn: Binding(get: { data.debugModeUntil != nil }, set: { actions.setDebugMode($0) })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("调试模式")
                    Text(data.debugModeUntil.flatMap { $0.isEmpty ? nil : "开着，到 \($0)——这期间跑完不关机" } ?? debugModeRule)
                        .font(.footnote).foregroundStyle(.secondary)
                    tagLine(StatusSwitchID.debugMode)
                }
            }
        } header: {
            Text("机器")
        } footer: {
            // view.js:322-325 cfgNote, placed right after the 机器 section (view.js:402): a bare footnote line in --warn
            // (systemOrange, index.html:102/477), no card; AUTO-MAS unreadable, and whether a last good config stands in
            if data.configUnreadable {
                // set_config fails at once when AUTO-MAS does not answer (commands.py:338-341), it is not held (审查 B16)
                warningLabel(data.configIsStale ? "读不到 AUTO-MAS 的配置（它没在运行？）——下面显示的是上次读到的；它没在运行时改的会失败，看回执"
                                                : "读不到 AUTO-MAS 的配置（它没在运行？）")
                    .font(.footnote)
            }
        }
    }

    // MARK: receipts

    @ViewBuilder private var receiptsSection: some View {
        listSection("status-receipts", if: !data.receipts.isEmpty) {
            Section {
                // view.js:458 nowRow sits above the newest three
                if let actual = data.todayActual { todayActualRow(actual) }
                ForEach(data.receipts.prefix(3)) { r in receiptRow(r, at: receiptShortAt(r.shownAt)) }
                if data.receipts.count > 3 {
                    // by value (StatusRoute.receipts; the page is built in body's navigationDestination), so a reselect can pop it
                    NavigationLink(value: StatusRoute.receipts) {
                        HStack {
                            Text("查看全部")
                            Spacer()
                            Text("\(data.receipts.count) 条").foregroundStyle(.secondary)
                        }
                    }
                }
            } header: {
                // the header alone, one text as Health's 「Steps」. No 「最近一趟 X」 / 「失败 N 趟」 (view.js:449): how the
                // machine's runs went is the daily report's, not the App's (his 10-07 17:56, design rule 7, regression #26)
                Text("机器最近的回执")
                    .frame(maxWidth: .infinity, alignment: .leading)   // Android centred a bare header in the slot
            }
        }
    }
}

/// A game row of one plan block (planRows); see the ForEach there for why the id includes the block.
private struct StatusPlanGameRow: Identifiable {
    var block: String
    var game: StatusPlanGame
    var id: String { block + "/" + game.id }
}

/// The confirmation of one command button, drawn from that button: SwiftUI's confirmationDialog attached to the button
/// that asks, as its documentation's example does ("In regular size classes in iOS, the system renders confirmation
/// dialogs as a popover"); reference P10 / N9 (P10-日历-放弃确认.png). One `confirm` state per page, keyed by the
/// request's action (StatusAsk.anchor), so only the pressed button's dialog shows (7b6a3f1).
struct StatusAsking: ViewModifier {
    @Binding var ask: StatusAsk?
    var anchor: String
    var confirm: (StatusAsk) -> Void

    /// The last question shown, so the title stays while the dialog animates away after `ask` went nil.
    @State var last: StatusAsk? = nil

    func body(content: Content) -> some View {
        let mine = ask?.anchor == anchor ? ask : nil
        content
            .onChange(of: mine) { _, v in if let v { last = v } }
            .confirmationDialog((mine ?? last)?.title ?? "",
                                isPresented: Binding(get: { ask?.anchor == anchor },
                                                     set: { if !$0, ask?.anchor == anchor { ask = nil } }),
                                titleVisibility: .visible, presenting: mine ?? last) { a in
                Button(a.ok, role: a.destructive ? .destructive : nil) { confirm(a) }
                if let alt = a.altOk, a.altBody != nil {
                    Button(alt) { confirm(a.withAlt()) }
                }
                Button("取消", role: .cancel) {}
            } message: { a in
                Text(a.message)
            }
    }
}

/// A receipt shows its whole text, wrapping onto as many lines as it needs (user, 10-02 20:49: a cut-off receipt, with
/// or without an ellipsis, hides the information). The web row is one line with an ellipsis (view.js:449-451,
/// index.html:392); the App does not follow it here. The icon and the time keep their width (time never wraps, as
/// :379 `.ro.short` nowrap); only the text gives way. The time is 「HH:MM 发出 · <at> 执行」 when the send time differs
/// (view.js rcWhen); a skip receipt that no longer holds is grey with the reason under it (view.js:451-452, index.html:377
/// `.row.stale > label{color:var(--dim)}`, `.sf.stale` dim icon).
func receiptRow(_ r: StatusReceipt, at: String) -> some View {
    // a long time (「18:04 发出 · 10-05 18:05 执行」) goes under the text: kept on the right beside a two-line text it
    // overran the text and the card on Android (test pass 4, receipt-row-overlap.png)
    let when = r.when(at)
    let below = when.contains(" 发出 · ")   // StatusModels.swift:78, the two-time form
    // the icon and the time on the first text line (HIG Lists; Health's day list keeps the time level with the words):
    // centred against a text of 2-4 lines they floated beside its middle
    return HStack(alignment: .firstTextBaseline) {
        receiptIcon(r).fixedSize(horizontal: true, vertical: false)
        VStack(alignment: .leading, spacing: 2) {
            Text(r.text).foregroundStyle(r.note == nil ? Color.primary : Color.secondary)
            if let note = r.note { Text(note).font(.footnote).foregroundStyle(.secondary) }
            if below { Text(when).font(.footnote).foregroundStyle(.secondary) }
        }
        Spacer()
        if !below {
            Text(when).foregroundStyle(.secondary).lineLimit(1).fixedSize(horizontal: true, vertical: false)
        }
    }
}

/// view.js nowRow: 「今天实际」 with each shift's 跳过 / 照常 today as the row's grey value (`.ro.short`).
func todayActualRow(_ actual: String) -> some View {
    HStack {
        Text("今天实际")
        Spacer()
        Text(actual).foregroundStyle(.secondary).lineLimit(1).fixedSize(horizontal: true, vertical: false)
    }
}

/// Only a command the machine did not carry out is marked (the red ✗; his 10-10 16:58: the phone must say plainly when a
/// change failed). A receipt that went through has no icon, as Health's day list marks nothing on a normal row (P8;
/// design rule 5: stress only what went wrong).
/// The slot is kept on every row (the symbol hidden), as Mail keeps its unread-dot column, so every row's text starts at
/// the same left edge.
@ViewBuilder private func receiptIcon(_ r: StatusReceipt) -> some View {
    if r.ok || r.note != nil {
        symbol("xmark.circle.fill", android: "Icons.Filled.Close").hidden().accessibilityHidden(true)
    } else {
        // no Material cancel icon in skip-ui's table (Components/Image.swift): its close glyph, in red
        symbol("xmark.circle.fill", android: "Icons.Filled.Close").foregroundStyle(Color.red).accessibilityLabel("失败")
    }
}

/// The pages the 状态 tab pushes, as values on the tab's NavigationPath (ContentView), so a reselect of the tab can pop
/// them (D39). On Android an enum with a payload is a sealed class: the destination lookup keyed by StatusRoute.self finds
/// a case's subclass through its superclasses (skip-ui Navigation.swift:1163-1175).
enum StatusRoute: Hashable {
    /// 「查看全部」 → StatusReceiptsPage.
    case receipts
    /// A 月卡 row → MonthCardPage(game:).
    case monthCard(String)
}

/// 「查看全部」: reads the data in its own body (StatusPage.live), so it follows the machine's newest state on Android too.
struct StatusReceiptsPage: View {
    var data: () -> StatusData

    var body: some View {
        let d = data()
        StatusReceiptsList(receipts: d.receipts, todayActual: d.todayActual, today: d.receiptsToday)
    }
}

/// Every receipt grouped by day (回执只带 月-日, so the header is 「9月17日」).
struct StatusReceiptsList: View {
    var receipts: [StatusReceipt]
    /// view.js:463 the 今天实际 row heads today's group (`g.d === today ? nowRow : ""`).
    var todayActual: String? = nil
    var today = ""

    private var days: [String] {
        var seen: [String] = []
        for r in receipts { let d = String(r.shownAt.prefix(5)); if !seen.contains(d) { seen.append(d) } }
        return seen
    }

    /// 「今天」 / 「昨天」 for the last two days, else 「9月17日」.
    private func dayName(_ d: String) -> String {
        switch receiptDayWord(d) {
        case ""?: return "今天"
        case let w?: return w
        case nil: break
        }
        let p = d.split(separator: "-")
        guard p.count == 2, let m = Int(p[0]), let day = Int(p[1]) else { return d }
        return "\(m)月\(day)日"
    }

    var body: some View {
        List {
            ForEach(days, id: \.self) { d in
                Section(dayName(d)) {
                    if d == today, let actual = todayActual { todayActualRow(actual) }
                    ForEach(receipts.filter { $0.shownAt.hasPrefix(d) }) { r in receiptRow(r, at: String(r.shownAt.dropFirst(6))) }
                }
            }
        }
        .readableColumn()   // iPhone Duo inner display: one centred column (Pages/Shell/ReadableColumn.swift)
        .navigationTitle("回执")   // view.js:1162 openPage("回执", …)
        #if os(iOS)
        // small and centred, as Health's pushed day list (P8); iOS only (MonthCardPage says why)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .refreshable { await Live.shared.ping() }
    }
}

/// A receipt day 「MM-DD」 on the phone's clock: "" for today, 「昨天」 for yesterday, nil for an earlier day.
func receiptDayWord(_ md: String, now: Date = Date()) -> String? {
    let cal = Calendar.current
    func mmdd(_ d: Date) -> String {
        let c = cal.dateComponents([.month, .day], from: d)
        return "\(pad2(c.month ?? 0))-\(pad2(c.day ?? 0))"
    }
    if md == mmdd(now) { return "" }
    if let y = cal.date(byAdding: .day, value: -1, to: now), md == mmdd(y) { return "昨天" }
    return nil
}

/// A receipt's 「MM-DD HH:MM」 as the 状态 page shows it: 「12:57」 today, 「昨天 20:23」 yesterday, else as it is. The
/// short form leaves the text more of the row (Health's day list: one line of words, the time beside it).
func receiptShortAt(_ at: String, now: Date = Date()) -> String {
    guard at.count > 6 else { return at }
    let time = String(at.dropFirst(6))
    switch receiptDayWord(String(at.prefix(5)), now: now) {
    case ""?: return time
    case let w?: return "\(w) \(time)"
    case nil: return at
    }
}

extension Text {
    /// Digits of equal width, so a changing number or time does not shift (the Health Summary value and the Clock alarm
    /// time). Android: skip-fuse-ui marks Text.monospacedDigit() unavailable (Text/Text.swift:347-350); Roboto's
    /// digits are tabular by default, so the Text is used as it is.
    func tabularDigits() -> Text {
        #if os(Android)
        self
        #else
        monospacedDigit()
        #endif
    }
}
