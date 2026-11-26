#if os(iOS)
import Foundation
import Network

// 连点 (iOS only; Android has its own). iOS lets no app tap another app, so the Mac taps: it holds the developer link to
// this iPhone (on Wi-Fi straight over Tailscale, on 4G through the Redmi on this iPhone's hotspot) and sends touches
// down it (~/Money/手机迁移/桌面整理/ios_clicker.py, in the ios-keep agent). This file is the phone's network client: one
// JSON line to the Mac and one back, over Network (ATS covers URLSession, not NWConnection, and the Mac speaks no HTTPS).

/// The Mac's answer to one command (ios_clicker.py `answer`).
public struct ClickerReply: Decodable, Sendable {
    public var ok = false
    public var why: String?
    public var on: Bool?
    public var rect: [Double]?
    public var hz: Int?
    public var phone: Bool?
    public var route: String?
    public var shot: Bool?
    public var note: String?
    public var jpeg: String?

    enum CodingKeys: String, CodingKey {
        case ok, why, on, rect, hz, phone, shot, note, jpeg
        case route = "where"
    }

    /// One line for the shortcut's banner: what happened, or why not.
    public var summary: String {
        if !ok { return why ?? "没成" }
        if on == true { return "开始连点（每秒 \(hz ?? 3) 下）" }
        if let note, !note.isEmpty { return note }
        return "连点停了"
    }
}

public enum ClickerLink {
    private static func configured(_ defaultsKey: String, infoKey: String) -> String {
        if let v = UserDefaults.standard.string(forKey: defaultsKey)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !v.isEmpty {
            return v
        }
        if let v = (Bundle.main.object(forInfoDictionaryKey: infoKey) as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !v.isEmpty, !v.hasPrefix("$(") {
            return v
        }
        return ""
    }

    /// The Mac on tailnet, read from UserDefaults ("clicker.host") or Info.plist ("ArkClickerHost").
    static var hostString: String { configured("clicker.host", infoKey: "ArkClickerHost") }
    static var host: NWEndpoint.Host? {
        let h = hostString
        return h.isEmpty ? nil : NWEndpoint.Host(h)
    }
    static let port = NWEndpoint.Port(rawValue: 8941)!
    /// The backup way to the Mac when the tailnet path does not open: an ntfy mailbox the Mac listens on
    /// (ios_clicker.py `ntfy_listen`, ARK_CLICKER_TOPIC in ~/.config/ark/push.env); its answers come back on `<topic>-r`.
    /// 10-27 10:30-11:1x his iPhone's Tailscale showed connected and answered nothing, so every press timed out.
    static var ntfyTopic: String { configured("clicker.topic", infoKey: "ArkClickerTopic") }
    /// A tailnet connection not up by then is taken as down and the same command goes by ntfy instead. Once the
    /// connection is up the answer is waited for in full: a slow answer (a picture) must not be done twice.
    static let connectTimeout: TimeInterval = 2.5

    public static func send(_ request: [String: Any], timeout: TimeInterval = 12) async throws -> ClickerReply {
        var request = request
        // The Mac does one id once (ios_clicker.py `answer_once`), so a command that reaches it both ways still
        // toggles once.
        let id = UUID().uuidString
        request["id"] = id
        request["ts"] = Int(Date().timeIntervalSince1970)
        let body = try JSONSerialization.data(withJSONObject: request)
        let line = body + Data("\n".utf8)
        let direct: @Sendable () async throws -> ClickerReply = {
            try JSONDecoder().decode(ClickerReply.self, from: try await exchange(line, timeout: timeout))
        }
        // getshot's picture is larger than one ntfy message (4 KB): tailnet only.
        if request["cmd"] as? String == "getshot" { return try await direct() }
        // Both ways at once, the first answer wins (the owner, 10-28: every press and double press took ~3 s because
        // his iPhone's Tailscale showed connected and passed nothing, so each one waited out connectTimeout before
        // trying ntfy). The Mac does one id once, so a command that reaches it both ways still acts once.
        return try await withCheckedThrowingContinuation { cont in
            let race = FirstAnswer(cont)
            Task { do { race.win(try await direct()) } catch { race.lose(error) } }
            Task { do { race.win(try await viaNtfy(body, id: id, timeout: timeout)) } catch { race.lose(error) } }
        }
    }

    /// Posts the command to the mailbox, then holds one streaming read of the answer mailbox (ntfy pushes each
    /// message down it as it arrives, starting from `since`) until the answer with this id comes.
    private static func viaNtfy(_ body: Data, id: String, timeout: TimeInterval) async throws -> ClickerReply {
        let topic = ntfyTopic
        guard !topic.isEmpty,
              let postURL = URL(string: "https://ntfy.sh/\(topic)"),
              let answersURL = URL(string: "https://ntfy.sh/\(topic)-r/json?since=\(Int(Date().timeIntervalSince1970) - 2)") else {
            throw ClickerError.unconfigured
        }
        var post = URLRequest(url: postURL, timeoutInterval: 8)
        post.httpMethod = "POST"
        post.httpBody = body
        _ = try await URLSession.shared.data(for: post)
        // timeoutInterval is the longest silence on the stream: the answer comes within seconds or not at all.
        let answers = URLRequest(url: answersURL,
                                 timeoutInterval: timeout)
        let (stream, _) = try await URLSession.shared.bytes(for: answers)
        for try await row in stream.lines {
            guard let event = try? JSONSerialization.jsonObject(with: Data(row.utf8)) as? [String: Any],
                  let message = (event["message"] as? String)?.data(using: .utf8),
                  let answer = try? JSONSerialization.jsonObject(with: message) as? [String: Any],
                  answer["id"] as? String == id else { continue }
            return try JSONDecoder().decode(ClickerReply.self, from: message)
        }
        throw ClickerError.timeout
    }

    /// Sends `line`, reads up to the newline the Mac ends its answer with. Throws `unreachable` when the connection
    /// does not open within `connectTimeout`.
    private static func exchange(_ line: Data, timeout: TimeInterval) async throws -> Data {
        guard let host else { throw ClickerError.unreachable }
        let conn = NWConnection(host: host, port: port, using: .tcp)
        let box = ReplyBox()
        return try await withCheckedThrowingContinuation { cont in
            box.cont = cont
            conn.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    box.opened()
                    conn.send(content: line, completion: .contentProcessed { error in
                        if let error { box.finish(conn, .failure(error)) } else { receive(conn, box) }
                    })
                case .failed(let error), .waiting(let error):
                    box.finish(conn, .failure(box.isOpen ? error : ClickerError.unreachable))
                default: break
                }
            }
            conn.start(queue: .global())
            DispatchQueue.global().asyncAfter(deadline: .now() + connectTimeout) {
                if !box.isOpen { box.finish(conn, .failure(ClickerError.unreachable)) }
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                box.finish(conn, .failure(ClickerError.timeout))
            }
        }
    }

    private static func receive(_ conn: NWConnection, _ box: ReplyBox) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { data, _, done, error in
            if let data { box.add(data) }
            if let error { box.finish(conn, .failure(error)); return }
            if let line = box.line() { box.finish(conn, .success(line)); return }
            if done { box.finish(conn, .failure(ClickerError.closed)); return }
            receive(conn, box)
        }
    }
}

/// The two ways race (`ClickerLink.send`): the first answer resumes the caller and the slower one is dropped; when both
/// fail, the second failure is thrown.
private final class FirstAnswer: @unchecked Sendable {
    private let lock = NSLock()
    private var cont: CheckedContinuation<ClickerReply, Error>?
    private var failures = 0

    init(_ cont: CheckedContinuation<ClickerReply, Error>) { self.cont = cont }

    func win(_ reply: ClickerReply) {
        lock.lock(); let c = cont; cont = nil; lock.unlock()
        c?.resume(returning: reply)
    }

    func lose(_ error: Error) {
        lock.lock(); failures += 1
        let c = failures == 2 ? cont : nil
        if c != nil { cont = nil }
        lock.unlock()
        c?.resume(throwing: error)
    }
}

enum ClickerError: LocalizedError {
    case timeout, closed, unreachable, unconfigured
    var errorDescription: String? {
        switch self {
        case .timeout: "电脑没回话（Tailscale 连不上，备用通道也没等到回话：电脑关着或没联网）"
        case .closed: "电脑断开了"
        case .unreachable: "经 Tailscale 连不上电脑"
        case .unconfigured: "未配置电脑地址或备用通道（clicker.host / clicker.topic）"
        }
    }
}

/// The received bytes and the one resume of the continuation, across the connection's callbacks.
private final class ReplyBox: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer = Data()
    private var resumed = false
    private var open = false
    var cont: CheckedContinuation<Data, Error>?

    var isOpen: Bool { lock.withLock { open } }
    func opened() { lock.withLock { open = true } }

    func add(_ data: Data) { lock.withLock { buffer.append(data) } }

    func line() -> Data? {
        lock.withLock { buffer.firstIndex(of: 0x0A).map { buffer[..<$0] } }
    }

    func finish(_ conn: NWConnection, _ result: Result<Data, Error>) {
        let c: CheckedContinuation<Data, Error>? = lock.withLock {
            if resumed { return nil }
            resumed = true
            return cont
        }
        guard let c else { return }
        conn.cancel()
        c.resume(with: result)
    }
}
#endif
