import CoreBluetooth
import SwiftUI
import WebKit

/// All CoreBluetooth callbacks and WebKit replies run on the main queue.
final class PrinterTransport: NSObject, ObservableObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    typealias Reply = (Any?, String?) -> Void
    struct Device: Identifiable {
        let peripheral: CBPeripheral
        let name: String
        var id: UUID { peripheral.identifier }
    }

    @Published var picking = false
    @Published private(set) var devices: [Device] = []
    weak var webView: WKWebView?
    private var central: CBCentralManager?
    private var prefixes: [String] = []
    private var peripheral: CBPeripheral?
    private var channel: CBCharacteristic?
    private var connectReply: Reply?
    private var writeReply: Reply?
    private var remaining = Data()
    private var deadline: Timer?

    func connect(prefixes: [String], reply: @escaping Reply) {
        guard connectReply == nil, peripheral == nil else { reply(nil, "Printer is busy"); return }
        self.prefixes = prefixes
        devices = []
        connectReply = reply
        picking = true
        armTimeout("No printer selected within 60 seconds", after: 60)
        if let central { centralManagerDidUpdateState(central) }
        else { central = CBCentralManager(delegate: self, queue: .main) }
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn:
            if picking { central.scanForPeripherals(withServices: nil) }
        case .unknown, .resetting: break
        case .unauthorized: finish("Allow Bluetooth access for NiimBlue in System Settings.")
        case .poweredOff: finish("Bluetooth is turned off.")
        default: finish("Bluetooth is unavailable.")
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let name = advertisementData[CBAdvertisementDataLocalNameKey] as? String ?? peripheral.name ?? ""
        let services = advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? []
        let niimbotService = CBUUID(string: "E7810A71-73AE-499D-8C15-FAA9AEF0C3F2")
        guard picking, prefixes.contains(where: name.hasPrefix) || services.contains(niimbotService),
              !devices.contains(where: { $0.id == peripheral.identifier }) else { return }
        devices.append(Device(peripheral: peripheral, name: name.isEmpty ? peripheral.identifier.uuidString : name))
    }

    func choose(_ device: Device) {
        guard picking else { return }
        picking = false
        central?.stopScan()
        peripheral = device.peripheral
        device.peripheral.delegate = self
        armTimeout("Printer connection timed out", after: 20)
        central?.connect(device.peripheral)
    }

    private func armTimeout(_ reason: String, after seconds: TimeInterval) {
        deadline?.invalidate()
        deadline = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self] _ in
            self?.finish(reason)
        }
    }

    func centralManager(_ central: CBCentralManager, didConnect device: CBPeripheral) {
        guard peripheral === device else { return }
        device.discoverServices(nil)
    }
    func centralManager(_ central: CBCentralManager, didFailToConnect device: CBPeripheral, error: Error?) {
        if peripheral === device { finish(error?.localizedDescription ?? "Connection failed") }
    }
    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral device: CBPeripheral, error: Error?) {
        if peripheral === device { finish(error?.localizedDescription ?? "Printer disconnected") }
    }
    func peripheral(_ device: CBPeripheral, didDiscoverServices error: Error?) {
        guard peripheral === device else { return }
        guard error == nil, let services = device.services, !services.isEmpty else {
            finish(error?.localizedDescription ?? "No printer services"); return
        }
        for service in services { device.discoverCharacteristics(nil, for: service) }
    }
    func peripheral(_ device: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard peripheral === device, channel == nil else { return }
        if let candidate = service.characteristics?.first(where: {
            $0.properties.contains([.notify, .writeWithoutResponse])
        }) {
            channel = candidate
            device.setNotifyValue(true, for: candidate)
        } else if device.services?.allSatisfy({ $0.characteristics != nil }) == true {
            finish(error?.localizedDescription ?? "No compatible printer characteristic")
        }
    }
    func peripheral(_ device: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        guard peripheral === device, characteristic === channel else { return }
        guard characteristic.isNotifying, error == nil else { finish(error?.localizedDescription ?? "Notifications unavailable"); return }
        deadline?.invalidate()
        let reply = connectReply
        connectReply = nil
        reply?(device.name ?? "NIIMBOT", nil)
    }
    func peripheral(_ device: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard peripheral === device, characteristic === channel else { return }
        if let error { finish(error.localizedDescription); return }
        if let data = characteristic.value { emit("data", bytes: Array(data)) }
    }

    func write(_ data: Data, reply: @escaping Reply) {
        guard let peripheral, channel?.isNotifying == true, writeReply == nil else {
            reply(nil, "Printer channel unavailable"); return
        }
        writeReply = reply
        remaining = data
        armTimeout("Printer write timed out", after: 10)
        drain(peripheral)
    }
    func peripheralIsReady(toSendWriteWithoutResponse device: CBPeripheral) { drain(device) }
    private func drain(_ device: CBPeripheral) {
        guard peripheral === device, let channel, writeReply != nil else { return }
        let limit = device.maximumWriteValueLength(for: .withoutResponse)
        guard limit > 0 else { finish("Invalid Bluetooth packet size"); return }
        while !remaining.isEmpty && device.canSendWriteWithoutResponse {
            let chunk = remaining.prefix(limit)
            device.writeValue(chunk, for: channel, type: .withoutResponse)
            remaining.removeFirst(chunk.count)
        }
        if remaining.isEmpty {
            deadline?.invalidate()
            let reply = writeReply
            writeReply = nil
            reply?("ok", nil)
        }
    }

    func finish(_ reason: String) {
        deadline?.invalidate()
        if central?.isScanning == true { central?.stopScan() }
        let connected = channel != nil && connectReply == nil
        let old = peripheral
        peripheral = nil
        old?.delegate = nil
        if let old, old.state != .disconnected { central?.cancelPeripheralConnection(old) }
        channel = nil
        picking = false
        devices = []
        remaining = Data()
        connectReply?(nil, reason)
        writeReply?(nil, reason)
        connectReply = nil
        writeReply = nil
        if connected { emit("disconnect", bytes: []) }
    }

    private func emit(_ event: String, bytes: [UInt8]) {
        webView?.callAsyncJavaScript("window.niimPrinterEvent?.(event, bytes);",
            arguments: ["event": event, "bytes": bytes], in: nil, in: .page, completionHandler: nil)
    }
}
