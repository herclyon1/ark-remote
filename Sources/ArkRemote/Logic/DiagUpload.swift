// The diagnostic bucket upload shared by 诊断记录 (件 C), crash-rec and fluency-rec.
//
// Ported from maa-automation/web: seg-frames-logger.js 件 C (:502-519), crash-rec.js flush() and fluency-rec.js put().
// All three PUT one JSON object anonymously into the bucket ark-diag-1315873325 (ap-shanghai): the bucket policy admits
// an anonymous name/cos:PutObject on diag/* and cmd/* (`Sid: ark-cmd-anon-put-only`; read / list / anything else 403,
// seg-frames-logger.js:64-66), so the app holds no key, exactly like the page. The bucket's CORS rule only matters to a
// browser; a native request sends no Origin. Every key is a timestamp + random hex and `x-cos-forbid-overwrite: true`
// keeps a key collision from replacing an earlier record: the same key twice answers 409 FileAlreadyExists, which means
// an earlier try already landed.
// localStorage["ark-diag-bucket"] (the web's test-bench override) is UserDefaults "ark-diag-bucket" here.

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if !os(Android) && canImport(UIKit)
import UIKit
#endif

enum DiagUpload {
    /// seg-frames-logger.js COS_BASE / crash-rec.js / fluency-rec.js BUCKET default.
    static let defaultBucket = "https://ark-diag-1315873325.cos.ap-shanghai.myqcloud.com"

    /// The bucket URL without a trailing slash: the override when one is set, else the default.
    static var bucket: String {
        var v = (UserDefaults.standard.string(forKey: "ark-diag-bucket") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if v.isEmpty { v = defaultBucket }
        while v.hasSuffix("/") { v.removeLast() }
        return v
    }

    /// PUT `data` as `<bucket>/<name>`; `name` is the whole object key, `diag/...` included.
    /// Returns `(true, nil)` on 2xx or idempotent 409; `(false, reason)` with the HTTP status / network reason otherwise.
    static func putWithReason(name: String, data: Data) async -> (ok: Bool, reason: String?) {
        guard let url = URL(string: bucket + "/" + name) else { return (false, "上传地址无效") }
        var req = URLRequest(url: url)
        req.httpMethod = "PUT"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("true", forHTTPHeaderField: "x-cos-forbid-overwrite")
        req.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        req.timeoutInterval = 30
        req.httpBody = data
        #if !os(Android) && canImport(UIKit)
        // fetch keepalive (fluency-rec.js flush on hide): going to the background must not cut the PUT off
        let bg = await MainActor.run { BackgroundGrace("diag-upload") }
        defer { Task { @MainActor in bg.end() } }
        #endif
        do {
            let (respData, resp) = try await URLSession.shared.data(for: req)   // the same call as Net.swift httpFetch (corelibs has it)
            guard let h = resp as? HTTPURLResponse else { return (false, "响应异常") }
            let ok = (200..<300).contains(h.statusCode)
                || (h.statusCode == 409 && Relay.isCosDuplicateConflict(respData))
            if !ok {
                logger.info("diag upload: \(h.statusCode) for \(name)")
                return (false, "HTTP \(h.statusCode)")
            }
            return (true, nil)
        } catch {
            let reason = Live.why(error)
            logger.info("diag upload: \(error.localizedDescription)")
            return (false, reason)
        }
    }

    /// PUT `data` as `<bucket>/<name>`; `name` is the whole object key, `diag/...` included.
    /// true = landed (2xx) or already there (409); false = offline / refused / anything else.
    static func put(name: String, data: Data) async -> Bool {
        await putWithReason(name: name, data: data).ok
    }
}

#if !os(Android) && canImport(UIKit)
/// Background time for one piece of work that must not be cut off when the app goes to the background (an upload, a
/// save's orders). The expiration handler ends the task: beginBackgroundTask(withName:expirationHandler:) docs, "If you
/// don't call endBackgroundTask(_:) for each task before time expires, the system kills the app" - with a nil handler
/// a slow request outliving the grace time got the app killed, and the unsaved changes (memory only) with it.
@MainActor final class BackgroundGrace {
    private var id: UIBackgroundTaskIdentifier = .invalid

    init(_ name: String) {
        id = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
            // called on the main thread (the same docs)
            MainActor.assumeIsolated { self?.end() }
        }
    }

    /// Ends the task once; later calls do nothing.
    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}
#endif
