#if os(iOS)
import Foundation
import SwiftUI
import UserNotifications

/// 手机 › 连点: where on the game's picture to tap and how fast, set here; started and stopped from the game by the
/// AssistiveTouch button running the 「连点开关」 shortcut (Darwin/Sources/ClickerIntents.swift).
/// Network transport (`ClickerReply`, `ClickerLink`, `ClickerError`) lives in `Logic/ClickerLink.swift`.
struct ClickerPage: View {
    @Environment(\.scenePhase) private var scenePhase
    @State private var reply: ClickerReply?
    @State private var picture: UIImage?
    @State private var area = CGRect(x: 0.4, y: 0.4, width: 0.2, height: 0.2)
    @State private var hz = 3
    @State private var loaded = false
    @State private var failure: String?

    var body: some View {
        List {
            Section {
                LabeledContent("电脑", value: linkText)
                if let r = reply, r.ok || r.on != nil {
                    LabeledContent("连点", value: r.on == true ? "在点" : "没在点")
                }
            } footer: {
                if let note = reply?.note, !note.isEmpty { Text(note) }
            }

            Section {
                if let picture {
                    areaPicker(picture)
                        .listRowInsets(EdgeInsets())
                } else {
                    Text("还没有游戏画面").foregroundStyle(.secondary)
                }
            } header: {
                Text("点哪里")
            } footer: {
                Text(picture == nil
                     ? "在游戏里轻点两下悬浮球，电脑记下这一屏的画面，回到这里就能框。"
                     : "在画面上拖一下，框出要点的那块；连点时在框里随机落点。")
            }

            Section {
                Stepper("每秒 \(hz) 下", value: $hz, in: 1...10)
            } header: {
                Text("速度")
            }

            Section {
                Text("设置 › 辅助功能 › 触控 › 辅助触控：打开，「轻点一下」选「连点开关」，「轻点两下」选「连点：记下这屏画面」。")
            } header: {
                Text("悬浮球")
            } footer: {
                Text("电脑要连得上这台手机才能点：手机连着 Wi-Fi，或者开热点给红米、红米的 Tailscale 开着。")
            }
        }
        .navigationTitle("连点")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await load()
            await ClickerNotice.ask()
            RedmiSwitch.askPermission()
        }
        .refreshable { await load() }
        // Back from the game (where the AssistiveTouch button just saved a new picture), the page is still on screen,
        // so .task doesn't run again: fetch on becoming active, as Mail and Weather refresh when brought back.
        .onChange(of: scenePhase) { _, phase in if phase == .active && loaded { Task { await load() } } }
        .onChange(of: hz) { _, _ in if loaded { Task { await save() } } }
    }

    private var linkText: String {
        if let failure { return failure }
        guard let r = reply else { return "正在问…" }
        if r.phone == true { return "连着手机（\(r.route ?? "")）" }
        return "连不到手机"
    }

    /// The saved picture with the area drawn on it; a drag draws a new area (Photos' crop draws its frame on the
    /// picture the same way).
    private func areaPicker(_ image: UIImage) -> some View {
        Image(uiImage: image)
            .resizable()
            .scaledToFit()
            .overlay {
                GeometryReader { geo in
                    let s = geo.size
                    Rectangle()
                        .strokeBorder(Color.accentColor, lineWidth: 2)
                        .background(Color.accentColor.opacity(0.2))
                        .frame(width: area.width * s.width, height: area.height * s.height)
                        .position(x: area.midX * s.width, y: area.midY * s.height)
                        .allowsHitTesting(false)
                    Color.clear
                        .contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance: 4)
                            .onChanged { v in
                                let a = unit(v.startLocation, s), b = unit(v.location, s)
                                area = CGRect(x: min(a.x, b.x), y: min(a.y, b.y),
                                              width: abs(a.x - b.x), height: abs(a.y - b.y))
                            }
                            .onEnded { _ in Task { await save() } })
                }
            }
            .accessibilityLabel("游戏画面，框出的是连点的区域")
    }

    private func unit(_ p: CGPoint, _ s: CGSize) -> CGPoint {
        CGPoint(x: min(1, max(0, p.x / s.width)), y: min(1, max(0, p.y / s.height)))
    }

    private func load() async {
        do {
            let r = try await ClickerLink.send(["cmd": "state"])
            reply = r
            failure = nil
            if let v = r.rect, v.count == 4 {
                area = CGRect(x: v[0], y: v[1], width: v[2] - v[0], height: v[3] - v[1])
            }
            if let h = r.hz { hz = h }
            if r.shot == true, let s = try? await ClickerLink.send(["cmd": "getshot"]), let b64 = s.jpeg,
               let data = Data(base64Encoded: b64) {
                picture = UIImage(data: data)
            }
        } catch {
            failure = error.localizedDescription
        }
        loaded = true
    }

    private func save() async {
        let rect = [area.minX, area.minY, area.maxX, area.maxY]
        if let r = try? await ClickerLink.send(["cmd": "set", "rect": rect, "hz": hz]) { reply = r }
    }
}
/// The banner the 「连点：记下这屏画面」 shortcut shows when it's done. iOS shows a shortcut's own result in the Dynamic
/// Island, but not over a full-screen game, which is where he runs it (10-26: 「在游戏内双击那个悬浮球没有显示是否成功」);
/// a notification banner does show there.
public enum ClickerNotice {
    /// Asks once, from the 连点 page, so the shortcut can post later without the App in front.
    public static func ask() async {
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert])
    }

    /// Posts `title` as a banner (nothing shows if he turned notifications off for the App).
    public static func post(_ title: String, _ body: String) async {
        let center = UNUserNotificationCenter.current()
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        // One banner at a time: a new picture replaces the last one in Notification Center.
        center.removeDeliveredNotifications(withIdentifiers: ["clicker-shot"])
        try? await center.add(UNNotificationRequest(identifier: "clicker-shot", content: content, trigger: nil))
    }
}

/// 老板键 (10-29): optional local cover image (Documents/boss-cover.jpg, not bundled in git) kept in Notification Center as a quiet notification.
/// The touchpad's boss key pulls Notification Center over the game (which stays in front, only inactive, so it does not
/// reconnect) and long-presses this notification, which opens the picture large. Notification Center on the outer
/// display is plain black with no wallpaper behind it (10-29), so the picture has to come in a notification. Posted
/// afresh whenever the App runs (opened, the 连点 shortcut, or the touchpad launching it in the background after the boss
/// key): an old one sinks. 10-30 the iPhone's log showed the one posted 10-29 15:41 put into the History section, fifth
/// group down, after two restarts; pulled down, Notification Center showed only the newest, and the boss key found no
/// picture with Do Not Disturb off too. The boss key finds it on the screen by its red thumbnail.
public enum BossNotice {
    static let id = "boss-picture"

    /// Notifications the App posts while it is in front are dropped unless a delegate says how to show them, not even
    /// kept in Notification Center (the simulator's log, 10-29: "Saving notification … NO"); set once at launch.
    public static func install() {
        UNUserNotificationCenter.current().delegate = Presenter.shared
    }

    final class Presenter: NSObject, UNUserNotificationCenterDelegate, Sendable {
        static let shared = Presenter()
        func userNotificationCenter(_ center: UNUserNotificationCenter,
                                    willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
            // the picture goes straight into the list; the 连点 shortcut's result keeps its banner
            notification.request.identifier.hasPrefix(BossNotice.id) ? [.list] : [.banner, .list]
        }
    }

    // launch and becoming active both post at start-up; two adds of the same id at once lose one ("Repository could not
    // save notification due to mismatched revision numbers", simulator 10-29): one at a time, and not twice in a row
    @MainActor private static var posting = false
    @MainActor private static var postedAt = Date.distantPast

    @MainActor public static func post() async {
        if posting || Date().timeIntervalSince(postedAt) < 5 { return }
        posting = true
        // launched in the background by the touchpad: finish before iOS suspends the App again
        let task = UIApplication.shared.beginBackgroundTask(withName: "boss-picture")
        defer {
            posting = false
            if task != .invalid { UIApplication.shared.endBackgroundTask(task) }
        }
        let center = UNUserNotificationCenter.current()
        let status = await center.notificationSettings().authorizationStatus
        guard status == .authorized || status == .provisional || status == .ephemeral,
              let src = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?.appendingPathComponent("boss-cover.jpg"), FileManager.default.fileExists(atPath: src.path),
              var jpeg = try? Data(contentsOf: src), jpeg.count > 2 else { return }
        // a new notification each time, then the old ones go. The store keeps one file per picture content, so removing
        // an old notification with the same picture deleted the new one's file too and it had no thumbnail ("Was unable
        // to generate thumbnail … doesn't exist", SpringBoard, simulator 10-29, A found it). A comment segment with a
        // fresh id right after the JPEG's start marker makes every copy's content different; viewers skip comments
        let note = Data(UUID().uuidString.utf8)
        jpeg.insert(contentsOf: Data([0xFF, 0xFE, 0, UInt8(note.count + 2)]) + note, at: 2)
        // the attachment moves its file into the notification store: hand it a copy
        let copy = FileManager.default.temporaryDirectory.appendingPathComponent("boss-cover-\(UUID().uuidString).jpg")
        guard (try? jpeg.write(to: copy)) != nil,
              let picture = try? UNNotificationAttachment(identifier: "picture", url: copy) else { return }
        let content = UNMutableNotificationContent()
        content.title = "老板键"
        content.attachments = [picture]
        // its own stack, not under the 连点 shortcut's banners
        content.threadIdentifier = id
        // straight into Notification Center: no banner, no sound, does not light the screen
        content.interruptionLevel = .passive
        let fresh = "\(id)-\(UUID().uuidString)"
        guard (try? await center.add(UNNotificationRequest(identifier: fresh, content: content, trigger: nil))) != nil
        else { return }
        postedAt = Date()
        let old = await center.deliveredNotifications().map(\.request.identifier).filter { $0.hasPrefix(id) && $0 != fresh }
        center.removeDeliveredNotifications(withIdentifiers: old)
    }
}
#endif
