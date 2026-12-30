import UIKit
import WebKit
import CoreBluetooth

final class MagicViewController: UIViewController, WKScriptMessageHandler, CBCentralManagerDelegate, CBPeripheralDelegate {
    private let serviceUUID = CBUUID(string: "6e400001-b5a3-f393-e0a9-e50e24dcca9e")
    private let rxUUID = CBUUID(string: "6e400002-b5a3-f393-e0a9-e50e24dcca9e")
    private let txUUID = CBUUID(string: "6e400003-b5a3-f393-e0a9-e50e24dcca9e")

    private var webView: WKWebView!
    private var central: CBCentralManager!
    private var peripheral: CBPeripheral?
    private var rxChar: CBCharacteristic?
    private var shouldReconnect = false

    override func viewDidLoad() {
        super.viewDidLoad()
        let config = WKWebViewConfiguration()
        config.userContentController.add(self, name: "magicBle")

        webView = WKWebView(frame: view.bounds, configuration: config)
        webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        view.addSubview(webView)

        if let url = Bundle.main.url(forResource: "index", withExtension: "html") {
            webView.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        }

        central = CBCentralManager(delegate: self, queue: nil)
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == "magicBle",
              let body = message.body as? [String: Any],
              let type = body["type"] as? String else { return }

        switch type {
        case "connect":
            shouldReconnect = true
            if central.state == .poweredOn {
                central.scanForPeripherals(withServices: [serviceUUID], options: nil)
            }
        case "disconnect":
            shouldReconnect = false
            if let p = peripheral { central.cancelPeripheralConnection(p) }
        case "cmd":
            guard let cmd = body["cmd"] as? String,
                  let p = peripheral, let rx = rxChar,
                  let data = cmd.data(using: .utf8) else {
                emit(event: "error", payload: "no_ble")
                return
            }
            let writeType: CBCharacteristicWriteType = rx.properties.contains(.writeWithoutResponse) ? .withoutResponse : .withResponse
            p.writeValue(data, for: rx, type: writeType)
            emit(event: "sent", payload: cmd)
        default:
            break
        }
    }

    private func emit(event: String, payload: String) {
        let escaped = payload
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "'", with: "\\'")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "")
        let js = "window.MagicBLE && window.MagicBLE.onEvent('\(event)', '\(escaped)');"
        DispatchQueue.main.async { self.webView.evaluateJavaScript(js) }
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        emit(event: "state", payload: central.state == .poweredOn ? "on" : "off")
        if central.state == .poweredOn && shouldReconnect {
            central.scanForPeripherals(withServices: [serviceUUID], options: nil)
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String : Any], rssi RSSI: NSNumber) {
        central.stopScan()
        self.peripheral = peripheral
        peripheral.delegate = self
        emit(event: "status", payload: "connecting")
        central.connect(peripheral, options: nil)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        emit(event: "connected", payload: peripheral.name ?? "MagicWiFi")
        peripheral.discoverServices([serviceUUID])
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        rxChar = nil
        emit(event: "disconnected", payload: error?.localizedDescription ?? "")
        if shouldReconnect {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                central.connect(peripheral, options: nil)
            }
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard let svc = peripheral.services?.first(where: { $0.uuid == serviceUUID }) else { return }
        peripheral.discoverCharacteristics([rxUUID, txUUID], for: svc)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristics error: Error?, for service: CBService) {
        for ch in service.characteristics ?? [] {
            if ch.uuid == rxUUID { rxChar = ch }
            if ch.uuid == txUUID { peripheral.setNotifyValue(true, for: ch) }
        }
        if rxChar != nil { emit(event: "ready", payload: "ok") }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard characteristic.uuid == txUUID,
              let data = characteristic.value,
              let text = String(data: data, encoding: .utf8) else { return }
        emit(event: "tx", payload: text)
    }
}
