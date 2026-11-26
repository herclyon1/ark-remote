#if os(iOS)
import AVFoundation
import AVKit
import Network
import UIKit
import os

/// 老板键 · 画中画 (10-30): an optional local cover image (Documents/boss-cover.jpg, or a neutral dark cover when absent) in a Picture in Picture window that the App keeps open
/// in the background, 0.1 pt tall so nothing of it shows while he plays. The touchpad's boss key sends "B1" over UDP and
/// the window grows to the picture; "B0" shrinks it back. 原神 stays in front and active the whole time (it drops the
/// connection after about 10 s in the background), and nothing is tapped or captured on the screen. The Notification
/// Center way it replaces took 4.5 to 16 s from the swipe to the picture (10-30, measured on his iPhone).
/// Same public API as Yoroin/GlobalRefresh-PiP's hidden floating window: a video call content controller whose
/// preferredContentSize sets the window's shape.
@MainActor public final class BossPiP: NSObject, AVPictureInPictureControllerDelegate {
    public static let shared = BossPiP()
    static let port: NWEndpoint.Port = 8943
    /// while he plays: 0.1 pt tall, nothing to see
    static let hidden = CGSize(width: 300, height: 0.1)

    private struct PathSignature: Equatable, Sendable {
        let satisfied: Bool
        let interfaces: [String]
    }

    private let log = Logger(subsystem: "com.herclyon.arkremote", category: "BossPiP")
    private var pip: AVPictureInPictureController?
    private var content: AVPictureInPictureVideoCallViewController?
    private weak var sourceView: UIView?
    private var possibleObservation: NSKeyValueObservation?
    private var lifecycleObservers: [NSObjectProtocol] = []
    private var wantsStart = false
    private var shown = CGSize(width: 2034, height: 1398)
    private var listener: NWListener?
    private var listenerGen = 0
    private var listenerFailedOnce = false
    private var restartListenerOnCancel = false
    private var pathMonitor: NWPathMonitor?
    private var lastPath: PathSignature?
    private let queue = DispatchQueue(label: "boss-pip-udp")
    public private(set) var isRunning = false
    public private(set) var isShown = false

    /// Starts PiP on a cold launch as soon as the key window and foreground scene become ready.
    public func startAfterLaunch() {
        wantsStart = true
        installLifecycleObservers()
        start()
    }

    /// Called whenever the App comes to the front: Picture in Picture can only be started from there. Does nothing when
    /// the window is already open.
    public func start() {
        installLifecycleObservers()
        listenerFailedOnce = false
        listen()
        guard AVPictureInPictureController.isPictureInPictureSupported() else {
            log.error("Picture in Picture not supported")
            return
        }
        guard !isRunning else { return }
        wantsStart = true
        if pip == nil || sourceView?.window == nil {
            guard let window = keyWindow() else { return }
            let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)
                .first?.appendingPathComponent("boss-cover.jpg")
            let image = url.flatMap { UIImage(contentsOfFile: $0.path) }
            build(image, in: window)
        }
        startIfPossible()
    }

    /// Grows the window to the picture, or shrinks it back to 0.1 pt.
    public func show(_ on: Bool) {
        isShown = on
        content?.preferredContentSize = on ? shown : Self.hidden
    }

    private func installLifecycleObservers() {
        guard lifecycleObservers.isEmpty else { return }
        let center = NotificationCenter.default
        let keyWindowReady = center.addObserver(forName: UIWindow.didBecomeKeyNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.wantsStart, !self.isRunning else { return }
                self.start()
            }
        }
        let sceneActive = center.addObserver(forName: UIScene.didActivateNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.listener == nil {
                    self.listenerFailedOnce = false
                    self.listen()
                }
                if self.wantsStart, !self.isRunning {
                    self.start()
                }
            }
        }
        let didBackground = center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if !self.isRunning { self.wantsStart = false }
            }
        }
        lifecycleObservers = [keyWindowReady, sceneActive, didBackground]
    }

    private func startIfPossible() {
        guard wantsStart, !isRunning, let pip, !pip.isPictureInPictureActive, pip.isPictureInPicturePossible else {
            return
        }
        guard UIApplication.shared.applicationState != .background else {
            wantsStart = false
            return
        }
        wantsStart = false
        pip.startPictureInPicture()
    }

    private func build(_ image: UIImage?, in window: UIWindow) {
        possibleObservation?.invalidate()
        possibleObservation = nil
        sourceView?.removeFromSuperview()
        if let image {
            shown = CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale)
        }
        // keeps the App running behind the game; mixes, so 原神's sound goes on
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
        try? session.setActive(true)
        let source = UIView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
        source.alpha = 0.01
        source.isUserInteractionEnabled = false
        window.addSubview(source)
        let content = AVPictureInPictureVideoCallViewController()
        content.preferredContentSize = Self.hidden
        content.view.backgroundColor = .black
        if let image {
            let picture = UIImageView(image: image)
            picture.contentMode = .scaleAspectFill
            picture.clipsToBounds = true
            picture.translatesAutoresizingMaskIntoConstraints = false
            content.view.addSubview(picture)
            NSLayoutConstraint.activate([
                picture.leadingAnchor.constraint(equalTo: content.view.leadingAnchor),
                picture.trailingAnchor.constraint(equalTo: content.view.trailingAnchor),
                picture.topAnchor.constraint(equalTo: content.view.topAnchor),
                picture.bottomAnchor.constraint(equalTo: content.view.bottomAnchor),
            ])
        }
        let pip = AVPictureInPictureController(contentSource: .init(activeVideoCallSourceView: source,
                                                                     contentViewController: content))
        pip.canStartPictureInPictureAutomaticallyFromInline = true
        pip.delegate = self
        self.sourceView = source
        self.content = content
        self.pip = pip
        // AVPictureInPictureController.isPictureInPicturePossible flips asynchronously once the source view settles;
        // react via KVO instead of polling with sleeps.
        self.possibleObservation = pip.observe(\.isPictureInPicturePossible, options: [.initial, .new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                self?.startIfPossible()
            }
        }
    }

    private func keyWindow() -> UIWindow? {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows).first(where: \.isKeyWindow)
    }

    // MARK: UDP: "B1" grows, "B0" shrinks, anything else only asks; the answer is "OK <shown> <window open>"

    private func installPathMonitor() {
        guard pathMonitor == nil else { return }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let sig = PathSignature(satisfied: path.status == .satisfied,
                                    interfaces: path.availableInterfaces.map(\.name))
            Task { @MainActor [weak self] in
                guard let self else { return }
                let changed = self.lastPath != sig
                self.lastPath = sig
                if changed, sig.satisfied, self.listener == nil {
                    self.listenerFailedOnce = false
                    self.listen()
                }
            }
        }
        monitor.start(queue: queue)
        pathMonitor = monitor
    }

    private func listen() {
        installPathMonitor()
        guard listener == nil, let listener = try? NWListener(using: .udp, on: Self.port) else { return }
        listenerGen &+= 1
        let gen = listenerGen
        listener.newConnectionHandler = { [queue] connection in
            connection.start(queue: queue)
            BossPiP.receive(on: connection)
        }
        listener.stateUpdateHandler = { [weak self] state in
            let isReady: Bool
            let isCancelled: Bool
            let failedDesc: String?
            switch state {
            case .ready:
                isReady = true; isCancelled = false; failedDesc = nil
            case .cancelled:
                isReady = false; isCancelled = true; failedDesc = nil
            case .failed(let error):
                isReady = false; isCancelled = false; failedDesc = error.localizedDescription
            default:
                return
            }
            Task { @MainActor [weak self] in
                guard let self, self.listenerGen == gen else { return }
                if isReady {
                    self.listenerFailedOnce = false
                    self.restartListenerOnCancel = false
                } else if let failedDesc {
                    self.log.error("UDP listener failed: \(failedDesc, privacy: .public)")
                    // Retry once right after the kernel releases the socket (.cancelled); further recovery waits for
                    // an NWPathMonitor change or foreground scene activation instead of sleeping or spinning.
                    self.restartListenerOnCancel = !self.listenerFailedOnce
                    self.listenerFailedOnce = true
                    self.listener?.cancel()
                } else if isCancelled {
                    self.listener = nil
                    if self.restartListenerOnCancel {
                        self.restartListenerOnCancel = false
                        self.listen()
                    }
                }
            }
        }
        listener.start(queue: queue)
        self.listener = listener
    }

    nonisolated private static func receive(on connection: NWConnection) {
        connection.receiveMessage { data, _, _, error in
            guard error == nil, let data else { return connection.cancel() }
            let cmd = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            Task { @MainActor in
                let me = BossPiP.shared
                if cmd == "B1" || cmd == "B0" { me.show(cmd == "B1") }
                let reply = "OK \(me.isShown ? 1 : 0) \(me.isRunning ? 1 : 0)"
                connection.send(content: Data(reply.utf8), completion: .contentProcessed { _ in })
                BossPiP.receive(on: connection)
            }
        }
    }

    // MARK: AVPictureInPictureControllerDelegate

    nonisolated public func pictureInPictureControllerDidStartPictureInPicture(_ controller: AVPictureInPictureController) {
        MainActor.assumeIsolated {
            isRunning = true
            wantsStart = false
        }
    }

    nonisolated public func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) {
        MainActor.assumeIsolated {
            isRunning = false
            log.notice("Picture in Picture stopped")
        }
    }

    nonisolated public func pictureInPictureController(_ controller: AVPictureInPictureController,
                                                       failedToStartPictureInPictureWithError error: any Error) {
        MainActor.assumeIsolated {
            isRunning = false
            wantsStart = false
            log.error("Picture in Picture failed to start: \(error.localizedDescription, privacy: .public)")
        }
    }
}
#endif
