#if os(iOS)
import CoreBluetooth
import Foundation
import UIKit

// 蓝牙连点's switch (10-29): the Redmi taps this iPhone as a Bluetooth mouse (Android/app/src/main/kotlin/BtMouse.kt)
// and listens on Bluetooth LE for one command line; the 连点开关 shortcut writes it here and reads the Redmi's answer,
// so turning the clicker on and off needs no Mac, Wi-Fi or Tailscale.

public enum RedmiSwitch {
    nonisolated(unsafe) static let service = CBUUID(string: "7a3c0001-5b1e-4c8e-9f6a-2d1e0c0a11e1")
    nonisolated(unsafe) static let command = CBUUID(string: "7a3c0002-5b1e-4c8e-9f6a-2d1e0c0a11e1")
    // He plays one game and taps one place in it (10-29: 「两边都是固定的」, ten-odd taps a second, roughly anywhere
    // in the box): the dialogue box he framed on 手机 › 连点 over the inner display's picture (Genshin letterboxed,
    // 951×669 points), and the same part of the game on the outer display, where it fills the screen.
    static let innerBox = [0.5663, 0.6538, 0.7302, 0.7864]
    static let outerBox = [0.5663, 0.7316, 0.7302, 0.8980]
    static let hz = 12

    @MainActor static var toggleLine: String {
        let s = UIScreen.main.bounds.size
        let w = max(s.width, s.height), h = min(s.width, s.height)       // the game is always held wide
        let box = w > 800 ? innerBox : outerBox
        return "toggle " + box.map { String(format: "%.4f", $0) }.joined(separator: " ") + " \(hz)" + String(format: " %.0f %.0f", w, h)
    }

    /// Writes one line to the Redmi and returns what it says afterwards (e.g. 开始连点，每秒 3 下 / 停了).
    public static func send(_ line: String, timeout: TimeInterval = 5) async throws -> String {
        try await withCheckedThrowingContinuation { cont in
            let link = Link(line: Data(line.utf8), cont: cont)
            Link.live.insert(link)
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { link.finish(.failure(SwitchError.notFound)) }
        }
    }

    /// The clicker toggle: start in the fixed box on whichever display is on, or stop.
    public static func toggle() async throws -> String {
        try await send(await toggleLine)
    }

    /// Asks for Bluetooth on the 连点 page (in front), so the shortcut, which runs in the background, never has to.
    public static func askPermission() {
        if CBCentralManager.authorization == .notDetermined { Link.prompt = CBCentralManager(delegate: nil, queue: nil) }
    }

    public enum SwitchError: LocalizedError {
        case notFound, bluetoothOff
        public var errorDescription: String? {
            switch self {
            case .notFound: return "没找到红米：打开红米遥控 › 手机 › 蓝牙连点"
            case .bluetoothOff: return "这台手机的蓝牙关着或没给遥控用蓝牙"
            }
        }
    }

    // everything runs on the main queue (the central's queue and the timers)
    private final class Link: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate, @unchecked Sendable {
        nonisolated(unsafe) static var live = Set<Link>()
        nonisolated(unsafe) static var prompt: CBCentralManager?
        private var central: CBCentralManager!
        private var peripheral: CBPeripheral?
        private var written: CBCharacteristic?
        private let line: Data
        private var cont: CheckedContinuation<String, Error>?

        init(line: Data, cont: CheckedContinuation<String, Error>) {
            self.line = line
            self.cont = cont
            super.init()
            central = CBCentralManager(delegate: self, queue: .main)
        }

        func finish(_ r: Result<String, Error>) {
            guard let c = cont else { return }
            cont = nil
            if central.isScanning { central.stopScan() }
            if let p = peripheral { central.cancelPeripheralConnection(p) }
            c.resume(with: r)
            Link.live.remove(self)
        }

        func centralManagerDidUpdateState(_ central: CBCentralManager) {
            switch central.state {
            case .poweredOn: central.scanForPeripherals(withServices: [RedmiSwitch.service])
            case .poweredOff, .unauthorized, .unsupported: finish(.failure(SwitchError.bluetoothOff))
            default: break
            }
        }

        func centralManager(_ central: CBCentralManager, didDiscover p: CBPeripheral, advertisementData: [String: Any], rssi: NSNumber) {
            central.stopScan()
            peripheral = p
            p.delegate = self
            central.connect(p)
        }

        func centralManager(_ central: CBCentralManager, didConnect p: CBPeripheral) { p.discoverServices([RedmiSwitch.service]) }

        func centralManager(_ central: CBCentralManager, didFailToConnect p: CBPeripheral, error: Error?) {
            finish(.failure(error ?? SwitchError.notFound))
        }

        func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) {
            guard let s = p.services?.first(where: { $0.uuid == RedmiSwitch.service }) else { return finish(.failure(SwitchError.notFound)) }
            p.discoverCharacteristics([RedmiSwitch.command], for: s)
        }

        func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor s: CBService, error: Error?) {
            guard let c = s.characteristics?.first(where: { $0.uuid == RedmiSwitch.command }) else { return finish(.failure(SwitchError.notFound)) }
            p.writeValue(line, for: c, type: .withResponse)
        }

        func peripheral(_ p: CBPeripheral, didWriteValueFor c: CBCharacteristic, error: Error?) {
            if let error { return finish(.failure(error)) }
            // the Redmi runs the line on its own thread; its answer is ready a moment later
            written = c
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [self] in
                if let c = written { peripheral?.readValue(for: c) }
            }
        }

        func peripheral(_ p: CBPeripheral, didUpdateValueFor c: CBCharacteristic, error: Error?) {
            if let error { return finish(.failure(error)) }
            finish(.success(String(data: c.value ?? Data(), encoding: .utf8) ?? ""))
        }
    }
}
#endif
