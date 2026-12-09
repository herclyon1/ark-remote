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
            // the mailbox, the state on COS and the stamina are read on every open (Live.becameVisible), not here: a line
            // this tab wrote (「读不到信箱 · …」) stood over the heartbeat's verdict, and a return from the background read none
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
