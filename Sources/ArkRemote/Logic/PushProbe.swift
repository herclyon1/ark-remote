import Foundation

// 运行自检's push check (Pages/Phone/PhoneDiag.swift SelfCheck, item 4): open one ntfy stream, wait for its `open`
// event, close it. The 8 s is a network timeout, not a view on a timer: here in Logic/ with the other request
// timeouts (ark-native-lint skips Logic/: "no views there: retry delays and timers are not UI"). One stream per
// 运行自检 tap, nothing loops (NoPollingTests).
@MainActor enum PushProbe {
    /// ms until the stream's `open` event, or nil after 8 s (or cancellation).
    static func openMs(topic: String) async -> Int? {
        let t0 = RecKit.mono()
        let state = ProbeState()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (cont: CheckedContinuation<Int?, Never>) in
                let stream = NtfyStream(topics: topic, since: "\(nowSec())") { e in
                    if e["event"]?.string == "open" {
                        state.finish(returning: Int(RecKit.mono() - t0))
                    }
                }
                let timeout = Task { @MainActor in
                    do { try await Task.sleep(nanoseconds: 8_000_000_000) } catch { return }
                    state.finish(returning: nil)
                }
                if state.arm(stream: stream, timeout: timeout, cont: cont) {
                    stream.open()
                } else {
                    stream.close()
                    timeout.cancel()
                    cont.resume(returning: nil)
                }
            }
        } onCancel: {
            state.finish(returning: nil)
        }
    }
}

/// Synchronises PushProbe stream, timeout task, continuation and cancellation so the continuation always resumes once.
private final class ProbeState: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    private var stream: NtfyStream?
    private var timeout: Task<Void, Never>?
    private var cont: CheckedContinuation<Int?, Never>?

    func arm(stream s: NtfyStream, timeout t: Task<Void, Never>, cont c: CheckedContinuation<Int?, Never>) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if done { return false }
        stream = s
        timeout = t
        cont = c
        return true
    }

    func finish(returning value: Int?) {
        lock.lock()
        if done { lock.unlock(); return }
        done = true
        let s = stream, t = timeout, c = cont
        stream = nil; timeout = nil; cont = nil
        lock.unlock()
        s?.close()
        t?.cancel()
        c?.resume(returning: value)
    }
}
