import Foundation
import XCTest
@testable import ArkRemote

/// CrashRec's ring / marker are written both ways: coalesced in the background (setAsync) and synchronously on hide or a
/// fatal (set). An async snapshot taken before a sync write must never land on disk after it (C 12-06 cross-review defect).
final class RecKitGenerationTests: XCTestCase {
    private func fileText(_ key: String) -> String? {
        (try? Data(contentsOf: RecKit.dir.appendingPathComponent(key + ".json"))).map { String(decoding: $0, as: UTF8.self) }
    }

    private func cleanup(_ keys: String...) {
        for k in keys { try? FileManager.default.removeItem(at: RecKit.dir.appendingPathComponent(k + ".json")) }
    }

    func testSyncWriteMakesOlderAsyncSnapshotStale() {
        let key = "test-gen-\(UUID().uuidString)"
        defer { cleanup(key) }
        let g0 = RecKit.generation(key)
        XCTAssertTrue(RecKit.set(key, "sync-1"))
        XCTAssertEqual(RecKit.generation(key), g0 + 1, "a sync write bumps the key's generation")

        RecKit.setAsync(key, "stale", gen: g0)            // snapshot from before sync-1
        XCTAssertEqual(RecKit.get(key), "sync-1", "a stale async snapshot is dropped, never read back")

        RecKit.setAsync(key, "async-2", gen: RecKit.generation(key))
        XCTAssertEqual(RecKit.get(key), "async-2", "a current async snapshot still goes through")

        XCTAssertTrue(RecKit.set(key, "sync-3"))           // waits out the in-flight async write, then wins
        XCTAssertEqual(fileText(key), "sync-3")
    }

    func testStaleAsyncRacingSyncWritesNeverLandsLast() {
        let key = "test-gen-race-\(UUID().uuidString)"
        let barrier = "test-gen-barrier-\(UUID().uuidString)"
        defer { cleanup(key, barrier) }
        let group = DispatchGroup()
        for i in 0..<300 {
            let g = RecKit.generation(key)                 // snapshot + generation taken together, like persistRing()
            DispatchQueue.global().async(group: group) { RecKit.setAsync(key, "async-\(i)", gen: g) }
            XCTAssertTrue(RecKit.set(key, "sync-\(i)"))
        }
        group.wait()
        XCTAssertTrue(RecKit.set(barrier, "x"))           // serialized on the same io queue: everything queued before has run
        XCTAssertEqual(fileText(key), "sync-299", "the last sync write must be what stays on disk")
        XCTAssertEqual(RecKit.get(key), "sync-299")
    }
}
