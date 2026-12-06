import SwiftUI

/// The 状态 tab: StatusPage fed from Relay / Live / StaminaStore / Pending; buttons send what the web page's
/// buttons send (maa-automation/web/view.js wire(): #runnow, #refresh, #estop, #echofarm, #echofarmuntil,
/// #echofarmstop); [data-relay] switch flips wait in 「待保存」 like the web page's edits. The mapping and the confirm /
/// send code live in Pages/Status/.
struct StatusTab: View {
    @AppStorage("ark-remote-cfg-queue") var storedQueue = ""
    @AppStorage("ark-remote-estop") var estopAt = 0
    @State var ask: StatusAsk? = nil
    /// Switch flips not yet sent: the one pool of every tab (view.js `edits`, Logic/Edits.swift); ✓ in the toolbar sends them
    /// with the other tabs' changes after one review.
    private var edits: Binding<[String: EWEdit]> {
        Binding(get: { EWEdits.shared.items }, set: { EWEdits.shared.items = $0 })
    }

    /// The 状态 data from the singletons and the stored settings as they are now (StatusPage.live): read by a pushed page
    /// as it draws, never captured.
    static func liveData() -> StatusData {
        let d = UserDefaults.standard
        var data = StatusData.from(relay: Relay.shared, live: Live.shared, stamina: StaminaStore.shared, pending: Pending.shared,
                                   currentQueue: d.string(forKey: "ark-remote-cfg-queue") ?? "",
                                   estopAt: d.integer(forKey: "ark-remote-estop"))
        StatusCommands.applyEdits(EWEdits.shared.items, to: &data)
        return data
    }

    var body: some View {
        let relay = Relay.shared
        var data = StatusData.from(relay: relay, live: Live.shared, stamina: StaminaStore.shared, pending: Pending.shared,
                                   currentQueue: storedQueue, estopAt: estopAt)
        let _ = StatusCommands.applyEdits(edits.wrappedValue, to: &data)
        StatusPage(data: data, actions: StatusCommands.actions(data, ask: $ask, storedQueue: $storedQueue, edits: edits),
                   live: Self.liveData)
            .refreshable {
                Task { @MainActor in await Live.shared.ping() }
            }
            .task {
                // first open (view.js boot :2928-2946): say what the cached state is, then ask the mailbox; a failure is said
                // in words (no network ≠ machine off), and a mailbox full of states none of which match the PIN says so
                if relay.statusText.isEmpty {
                    relay.setStatus(relay.snapAt.map { "状态 \(ago($0))" } ?? "正在读取…", "")
                }
                do {
                    // 先并行读 COS 最新状态（含最新森空岛 cred 与在跑状态）和信箱状态，避免冷启动用旧 cred 打出 401
                    _ = await relay.readCosState()
                    if let s = try await relay.latestState() {
                        relay.adopt(s)
                        Pending.shared.reconcile()
                    }
                    if relay.snap == nil, let note = relay.pinMismatchNote() {
                        relay.setStatus(note, "off")
                    }
                } catch {
                    // leaving the tab cancels this .task: that is no network failure (edge audit 8)
                    if Live.isCancel(error) { return }
                    let net = Live.isNetwork(error)
                    if net { Live.shared.netOk = false }
                    relay.setStatus("读不到信箱 · " + Live.why(error) + (net ? "，先看看你这边有没有网" : ""), "")
                }
                _ = await StaminaStore.shared.refresh()
            }
            .alert(ask?.title ?? "", isPresented: Binding(get: { ask != nil }, set: { if !$0 { ask = nil } })) {
                if let a = ask {
                    // view.js ask(…, { single: true }): 「正在跑别的」 / 「发不出去」, one button, nothing sent.
                    // Action confirmations run through StatusPage's confirmationDialog (StatusAsking → StatusCommands.actions).
                    Button(a.ok, role: .cancel) {}
                }
            } message: {
                Text(ask?.message ?? "")
            }
            .modifier(EWSaveBar(title: "状态"))   // the tab's own name (HIG Toolbars: "Don't title windows with your app name."); ✕ / ✓ over every tab's changes (view.js:1551-1555)
    }
}
