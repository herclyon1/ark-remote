import SwiftUI

/// The 终末地 tab: EndfieldPage fed from snap.master["MaaEnd"]; edits wait in 「待保存」 and go out as set_master
/// after one review (view.js #go, 2402-2440). The 库存 row is a NavigationLink inside EndfieldPage.
struct EndfieldTab: View {
    static let game = "MaaEnd"

    var body: some View {
        let relay = Relay.shared
        EndfieldPage(data: Self.pageData(), live: Self.pageData, onChange: { path, v in
            // read at the change, not captured from this body: the 更多设置 page's rows get this closure through a
            // navigationDestination, which skip-ui keeps from its first registration (Navigation.swift:869-872), so a
            // captured machine value was the App's first one there. Decoded once per snapshot (EWMaster.live, EWLastGood).
            let master = EWMaster.live(Self.game)
            let machine = ewEffectiveMaster(master, lastGood: EWLastGood.load(Self.game)).0
            let label = ewLabel(EndfieldSchema.groups, machine ?? master, path)
            // view.js:1254 base(): a change back to the sent-but-unconfirmed value drops the edit, not only one back to the machine's
            let base = ewBase(game: Self.game, path: path, machine: machine?.values[path])
            let (k, e) = EWSave.masterEdit(game: Self.game, path: path, label: label, to: v, machine: base)
            ewPutEdit(k, e)   // a row changed again keeps its place in the review order
        }, onResend: { k in Task { await Pending.shared.resend(k) } })
        .modifier(EWSaveBar(title: "终末地"))   // the tab's own name (HIG Toolbars: "Don't title windows with your app name.")
        // a pull asks the machine to report again (view.js:1150 pullRefresh → live.js ping). The control closes once the ask
        // is out instead of spinning for the up to 11 s the answer takes (as the 方舟 tab, ArknightsTab.swift); the state
        // it adopts comes back through onChange(of: snapAt) below, and sync() runs again when the ping ends
        .refreshable {
            Task { @MainActor in
                await Live.shared.ping()
                sync()
            }
        }
        .task { await load() }
        .onChange(of: relay.snapAt) { _, _ in sync() }
    }

    /// The page's data from the live snap and the unsaved changes. Also read by the 「更多设置」 pages as they draw: on
    /// Android a pushed page keeps the data it was pushed with, so its 「待保存」 / 「已寄出」 lines would not appear.
    static func pageData() -> EndfieldPageData {
        let master = EWMaster.live(game)
        let edits = EWEdits.shared.items   // the unsaved changes of every tab (Logic/Edits.swift); this tab's own keys
        return EndfieldPageData(master: ewShown(master, game: game, edits: edits),
                                lastGoodMaster: EWLastGood.load(game).map { ewShown($0, game: game, edits: edits) },
                                tags: ewTags(game: game, master: master, edits: edits))
    }

    private func load() async {
        // Reuse snapshot managed by Live / AppGlue / StatusTab instead of firing latestState() on every tab switch.
        sync()
    }

    private func sync() {
        let relay = Relay.shared
        EWLastGood.save(snap: relay.snap, game: Self.game)
        ewSyncLive(game: Self.game, master: EWMaster.live(Self.game))
    }
}
