import Foundation
import CoreBluetooth

/// 数熵 ED-N2-RS485 BLE 透明传输（CoreBluetooth）
final class BleTransport: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    static let NUS_SERVICE = CBUUID(string: "6E400001-B5A3-F393-E0A9-E50E24DCCA9E")
    static let NUS_RX = CBUUID(string: "6E400002-B5A3-F393-E0A9-E50E24DCCA9E")
    static let NUS_TX = CBUUID(string: "6E400003-B5A3-F393-E0A9-E50E24DCCA9E")
    static let CFG_SERVICE = CBUUID(string: "8E400001-B5A3-F393-E0A9-E50E24DCCA9E")
    static let CFG_UART_CONFIG = CBUUID(string: "8E400002-B5A3-F393-E0A9-E50E24DCCA9E")
    static let CFG_LINE_STATE = CBUUID(string: "8E400003-B5A3-F393-E0A9-E50E24DCCA9E")
    static let CFG_UART_STATUS = CBUUID(string: "8E400004-B5A3-F393-E0A9-E50E24DCCA9E")
    static let WF_SERVICE = CBUUID(string: "9E400001-B5A3-F393-E0A9-E50E24DCCA9E")
    static let WF_STATUS = CBUUID(string: "9E400003-B5A3-F393-E0A9-E50E24DCCA9E")

    struct SerialParams {
        var baudrate: Int = 9600
        var dataBits: Int = 8
        var stopBits: Int = 0
        var parity: Int = 2   // 0=N, 1=O, 2=E
        var timeoutMs: Int = 10000
        var retries: Int = 3

        var label: String {
            let p = ["N", "O", "E"][safe: parity] ?? "N"
            let s = stopBits == 0 ? "1" : (stopBits == 1 ? "1.5" : "2")
            return "\(baudrate) \(dataBits)\(p)\(s)"
        }
        var configBytes: [UInt8] {
            [UInt8(baudrate & 0xFF), UInt8((baudrate >> 8) & 0xFF),
             UInt8((baudrate >> 16) & 0xFF), UInt8((baudrate >> 24) & 0xFF),
             UInt8(dataBits), UInt8(stopBits), UInt8(parity), 0]
        }
    }

    struct BleDevice: Identifiable, Hashable {
        let id: UUID
        let name: String
    }

    var serialParams = SerialParams()
    var onStatusChange: ((String) -> Void)?
    private(set) var isConnected = false
    private(set) var deviceName = ""
    private(set) var batteryText = ""
    private(set) var uartStatusHex = ""

    private var central: CBCentralManager!
    private var peripheral: CBPeripheral?
    private var rxChar: CBCharacteristic?
    private var txChar: CBCharacteristic?
    private var cfgChar: CBCharacteristic?
    private var lineChar: CBCharacteristic?
    private var statusChar: CBCharacteristic?
    private var wfStatusChar: CBCharacteristic?

    private var scanContinuation: CheckedContinuation<[BleDevice], Never>?
    private var connectContinuation: CheckedContinuation<Bool, Never>?
    private var foundDevices: [UUID: BleDevice] = [:]
    private var discoveredPeripherals: [UUID: CBPeripheral] = [:]
    private var rxLock = NSLock()
    private var rxBuffer = ""

    override init() {
        super.init()
        central = CBCentralManager(delegate: self, queue: .main)
    }

    func waitForPowerOn() async {
        if central.state == .poweredOn { return }
        await withCheckedContinuation { cont in
            powerOnContinuation = cont
        }
    }
    private var powerOnContinuation: CheckedContinuation<Void, Never>?

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        if central.state == .poweredOn {
            powerOnContinuation?.resume()
            powerOnContinuation = nil
        } else {
            scanContinuation?.resume(returning: [])
            scanContinuation = nil
            connectContinuation?.resume(returning: false)
            connectContinuation = nil
        }
    }

    func scan(timeoutMs: Int = 3500) async -> [BleDevice] {
        await waitForPowerOn()
        foundDevices.removeAll()
        discoveredPeripherals.removeAll()
        return await withCheckedContinuation { cont in
            scanContinuation = cont
            central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(timeoutMs)) { [weak self] in
                guard let self = self, let c = self.scanContinuation else { return }
                self.central.stopScan()
                self.scanContinuation = nil
                c.resume(returning: Array(self.foundDevices.values))
            }
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String : Any], rssi RSSI: NSNumber) {
        let advName = advertisementData[CBAdvertisementDataLocalNameKey] as? String ?? ""
        let name = peripheral.name ?? advName
        guard name.contains("数熵ED") || name.contains("ED-N2") else { return }
        foundDevices[peripheral.identifier] = BleDevice(id: peripheral.identifier, name: name.isEmpty ? "数熵ED-N2-RS485" : name)
        discoveredPeripherals[peripheral.identifier] = peripheral
    }

    func connect(_ device: BleDevice, onLog: @escaping (String) -> Void) async -> Bool {
        await waitForPowerOn()
        disconnect()
        return await withCheckedContinuation { cont in
            connectContinuation = cont
            onLog("正在连接 ED-N2: \(device.name)")
            guard let cbPeripheral = discoveredPeripherals[device.id]
                    ?? central.retrievePeripherals(withIdentifiers: [device.id]).first else {
                cont.resume(returning: false); connectContinuation = nil; return
            }
            self.peripheral = cbPeripheral
            cbPeripheral.delegate = self
            central.connect(cbPeripheral, options: nil)
        }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        isConnected = true
        deviceName = peripheral.name ?? "数熵ED-N2-RS485"
        peripheral.discoverServices(nil)
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        let c = connectContinuation; connectContinuation = nil
        c?.resume(returning: false)
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        isConnected = false
        let c = connectContinuation; connectContinuation = nil
        c?.resume(returning: false)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard error == nil else { finishConnect(false); return }
        for s in peripheral.services ?? [] {
            switch s.uuid {
            case Self.NUS_SERVICE: peripheral.discoverCharacteristics([Self.NUS_RX, Self.NUS_TX], for: s)
            case Self.CFG_SERVICE: peripheral.discoverCharacteristics([Self.CFG_UART_CONFIG, Self.CFG_LINE_STATE, Self.CFG_UART_STATUS], for: s)
            case Self.WF_SERVICE: peripheral.discoverCharacteristics([Self.WF_STATUS], for: s)
            default: break
            }
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        for c in service.characteristics ?? [] {
            switch c.uuid {
            case Self.NUS_RX: rxChar = c
            case Self.NUS_TX: txChar = c; peripheral.setNotifyValue(true, for: c)
            case Self.CFG_UART_CONFIG: cfgChar = c
            case Self.CFG_LINE_STATE: lineChar = c
            case Self.CFG_UART_STATUS: statusChar = c; peripheral.setNotifyValue(true, for: c)
            case Self.WF_STATUS: wfStatusChar = c; peripheral.setNotifyValue(true, for: c)
            default: break
            }
        }
        if rxChar != nil && txChar != nil && cfgChar != nil, connectContinuation != nil {
            write(cfgChar!, data: Data(serialParams.configBytes))
            onStatusChange?("串口已配置: \(serialParams.label)")
            finishConnect(true)
        }
    }

    private func finishConnect(_ ok: Bool) {
        guard let c = connectContinuation else { return }
        connectContinuation = nil
        c.resume(returning: ok)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard let data = characteristic.value else { return }
        switch characteristic.uuid {
        case Self.NUS_TX:
            rxLock.lock(); rxBuffer += Hex.text([UInt8](data)); rxLock.unlock()
        case Self.CFG_UART_STATUS: uartStatusHex = Hex.text([UInt8](data))
        case Self.WF_STATUS: batteryText = String(data: data, encoding: .utf8) ?? ""
        default: break
        }
    }

    func readBattery() {
        if let c = wfStatusChar, let p = peripheral { p.readValue(for: c) }
    }

    func writeLineState(dtr: UInt8, rts: UInt8) {
        if let c = lineChar { write(c, data: Data([dtr, rts])) }
    }

    private func write(_ ch: CBCharacteristic, data: Data) {
        guard let p = peripheral else { return }
        let useType: CBCharacteristicWriteType = ch.properties.contains(.writeWithoutResponse) ? .withoutResponse : .withResponse
        p.writeValue(data, for: ch, type: useType)
    }

    func sendRaw(_ frameHex: String) throws {
        guard let ch = rxChar, isConnected else { throw NSError(domain: "Ble", code: 1, userInfo: [NSLocalizedDescriptionKey: "BLE 未连接"]) }
        let bytes = Hex.bytes(frameHex)
        guard bytes.count <= 512 else { throw NSError(domain: "Ble", code: 2, userInfo: [NSLocalizedDescriptionKey: "BLE 单次写入建议不超过 512 字节"]) }
        let chunkSize = max(20, min(512, peripheral?.maximumWriteValueLength(for: .withoutResponse) ?? 20))
        var offset = 0
        while offset < bytes.count {
            let len = min(chunkSize, bytes.count - offset)
            write(ch, data: Data(bytes[offset..<(offset + len)]))
            offset += len
            if offset < bytes.count { Thread.sleep(forTimeInterval: 0.012) }
        }
    }

    func transact(_ frameHex: String) throws -> String {
        let p = serialParams
        var lastError = "meter did not return a complete 698 frame"
        for _ in 0..<max(1, p.retries) {
            rxLock.lock(); rxBuffer = ""; rxLock.unlock()
            do {
                try sendRaw(frameHex)
                let deadline = Date().timeIntervalSince1970 + Double(p.timeoutMs) / 1000.0
                while Date().timeIntervalSince1970 < deadline {
                    var frame: [String] = []
                    rxLock.lock()
                    frame = Dl698.search698Frame(rxBuffer)
                    rxLock.unlock()
                    if !frame.isEmpty { return frame.joined() }
                    Thread.sleep(forTimeInterval: 0.02)
                }
            } catch {
                lastError = error.localizedDescription
            }
            Thread.sleep(forTimeInterval: 0.06)
        }
        throw NSError(domain: "Ble", code: 3, userInfo: [NSLocalizedDescriptionKey: lastError])
    }

    func disconnect() {
        isConnected = false
        if let p = peripheral { central.cancelPeripheralConnection(p) }
        peripheral = nil
        rxChar = nil; txChar = nil; cfgChar = nil; lineChar = nil; statusChar = nil; wfStatusChar = nil
        rxLock.lock(); rxBuffer = ""; rxLock.unlock()
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? { index >= 0 && index < count ? self[index] : nil }
}
