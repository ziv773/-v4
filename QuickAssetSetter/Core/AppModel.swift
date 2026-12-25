import Foundation
import SwiftUI
import CoreBluetooth
import UniformTypeIdentifiers

enum StepStatus: String {
    case pending, running, done, failed
}

struct StepUiState {
    var status: StepStatus = .pending
    var label: String = "待执行"
}

@MainActor
final class AppModel: ObservableObject {
    // 连接与串口
    @Published var devices: [BleTransport.BleDevice] = []
    @Published var selectedDeviceId: UUID?
    @Published var connected = false
    @Published var batteryText = ""
    @Published var uartStatusHex = ""
    @Published var baudrate = 9600
    @Published var dataBits = 8
    @Published var parity = 2
    @Published var stopBits = 0
    @Published var timeoutMs = 10000
    @Published var retries = 3
    @Published var encryptHost = "183.129.139.220"
    @Published var encryptPort = "9009"
    @Published var busy = false

    // 目标参数
    @Published var targetMeterNo = ""
    @Published var targetAssetCode = ""
    @Published var targetCommAddress = ""
    @Published var assetPadLeft = false
    @Published var allowEmptyAsset = false

    // 流程状态
    @Published var stepUi: [String: StepUiState] = Dictionary(
        uniqueKeysWithValues: QuickAssetWorkflow.WORKFLOW_STEPS.map { ($0.0, StepUiState()) })
    @Published var statusPill = "真实链路模式，未开始"
    @Published var logs: [String] = []
    @Published var originalSnapshot: QuickAssetWorkflow.Snapshot?
    @Published var verifiedSnapshot: QuickAssetWorkflow.Snapshot?
    @Published var manualReadback: [String: String]?
    @Published var currentAddress = "111111111111"
    @Published var detailResult: QuickAssetWorkflow.StepResult?

    // 台账
    @Published var regions: [String] = []
    @Published var region = "河南表"
    @Published var showAdvanced = false
    @Published var showAddRegion = false
    @Published var newRegionInput = ""
    @Published var showVersion = false
    @Published var showRawFrames = false
    @Published var confirmRunAll = false
    @Published var alertMessage: String?

    static var defaultOutputDir: URL = {
        let fm = FileManager.default
        let base = fm.urls(for: .documentDirectory, in: .userDomainMask).first ?? fm.temporaryDirectory
        let dir = base.appendingPathComponent("output", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    let ble = BleTransport()
    private var workflow: QuickAssetWorkflow?

    var serialLabel: String {
        let p = ["N", "O", "E"][safe: parity] ?? "N"
        let s = stopBits == 0 ? "1" : (stopBits == 1 ? "1.5" : "2")
        return "\(baudrate) \(dataBits)\(p)\(s)"
    }

    var progressText: String {
        "已完成 \(stepUi.values.filter { $0.status == .done }.count) / \(QuickAssetWorkflow.WORKFLOW_STEPS.count)"
    }

    var shownAfterSnapshot: QuickAssetWorkflow.Snapshot? {
        if let v = verifiedSnapshot { return v }
        if let m = manualReadback {
            return QuickAssetWorkflow.Snapshot(meterNo: m["meter_no"] ?? "",
                                               commAddress: m["comm_address"] ?? "",
                                               assetCode: m["asset_code"] ?? "")
        }
        return nil
    }

    init() {
        regions = LedgerWriter.listRegions(Self.defaultOutputDir)
        ble.onStatusChange = { [weak self] text in
            Task { @MainActor in self?.uartStatusHex = text }
        }
    }

    func log(_ msg: String) {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        logs.append("[\(f.string(from: Date()))] \(msg)")
        if logs.count > 400 { logs.removeFirst(logs.count - 400) }
    }

    private func setStep(_ key: String, _ status: StepStatus, _ label: String) {
        stepUi[key] = StepUiState(status: status, label: label)
    }

    func resetSteps() {
        stepUi = Dictionary(uniqueKeysWithValues: QuickAssetWorkflow.WORKFLOW_STEPS.map { ($0.0, StepUiState()) })
        statusPill = "真实链路模式，未开始"
        originalSnapshot = nil
        verifiedSnapshot = nil
        manualReadback = nil
        currentAddress = "111111111111"
    }

    private func makeWorkflow() -> QuickAssetWorkflow {
        ble.serialParams = BleTransport.SerialParams(
            baudrate: baudrate, dataBits: dataBits, stopBits: stopBits,
            parity: parity, timeoutMs: timeoutMs, retries: retries)
        var cfg = QuickAssetWorkflow.Config()
        cfg.currentAddress = currentAddress
        cfg.assetCodePadLeft = assetPadLeft
        cfg.encryptHost = encryptHost.trimmingCharacters(in: .whitespacesAndNewlines)
        cfg.encryptPort = Int(encryptPort.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 9009
        let wf = QuickAssetWorkflow(config: cfg, transport: ble) { [weak self] msg in
            Task { @MainActor in self?.log(msg) }
        }
        workflow = wf
        return wf
    }

    private func applyResult(_ res: QuickAssetWorkflow.StepResult, stepKey: String) {
        setStep(stepKey, res.success ? .done : .failed, res.message)
        if let addr = res.details["address"] as? String { currentAddress = addr }
        if let orig = res.details["original"] as? [String: String] {
            originalSnapshot = QuickAssetWorkflow.Snapshot(
                meterNo: orig["meter_no"] ?? "", commAddress: orig["comm_address"] ?? "", assetCode: orig["asset_code"] ?? "")
        }
        if let ver = res.details["verified"] as? [String: String] {
            verifiedSnapshot = QuickAssetWorkflow.Snapshot(
                meterNo: ver["meter_no"] ?? "", commAddress: ver["comm_address"] ?? "", assetCode: ver["asset_code"] ?? "")
        }
        if let rb = res.details["readback"] as? [String: String] {
            manualReadback = rb
        }
        if !res.requestFrame.isEmpty || !res.responseFrame.isEmpty || !res.requestApdu.isEmpty {
            detailResult = res
        }
    }

    private func validateTargets(_ steps: [String]) -> Bool {
        if steps.contains("writeAssetCode") && targetAssetCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !allowEmptyAsset {
            statusPill = "目标校验失败，未开始写入"
            log("目标校验失败: 新资产号为空会写空资产号；请填写资产号，或勾选“允许将资产号写为空”。")
            return false
        }
        return true
    }

    // MARK: - 蓝牙

    func scanDevices() {
        guard !busy else { return }
        busy = true
        Task {
            let found = await ble.scan(timeoutMs: 3500)
            await MainActor.run {
                devices = found
                if selectedDeviceId == nil || !(found.contains { $0.id == selectedDeviceId }) {
                    selectedDeviceId = found.first?.id
                }
                log(found.isEmpty ? "未扫描到可用 ED-N2 设备，请确认设备已上电且蓝牙开启" : "扫描到 \(found.count) 个 ED-N2 设备")
                busy = false
            }
        }
    }

    func toggleConnect() {
        if connected {
            ble.disconnect()
            connected = false
            batteryText = ""
            uartStatusHex = ""
            statusPill = "BLE 已断开"
            log("BLE 已断开")
            return
        }
        guard let dev = devices.first(where: { $0.id == selectedDeviceId }) ?? devices.first else {
            alertMessage = "请先扫描并选择 ED-N2 设备"
            return
        }
        busy = true
        Task {
            let ok = await ble.connect(dev) { msg in
                Task { @MainActor in self.log(msg) }
            }
            await MainActor.run {
                connected = ok
                busy = false
                if ok {
                    statusPill = "ED-N2 已连接 · \(serialLabel)"
                    resetSteps()
                    log("已连接设备: \(ble.deviceName)")
                    ble.readBattery()
                } else {
                    statusPill = "连接失败"
                    log("连接失败，请检查蓝牙权限或设备是否被其他应用占用")
                }
            }
        }
    }

    // MARK: - 流程执行

    private func runSteps(_ keys: [String], stepKeys: [String]) {
        guard !busy else { return }
        guard connected else { alertMessage = "请先连接 ED-N2 蓝牙设备"; return }
        guard validateTargets(stepKeys) else { return }
        busy = true
        Task.detached(priority: .userInitiated) {
            let targets = QuickAssetWorkflow.TargetValues(
                meterNo: await MainActor.run { self.targetMeterNo.trimmingCharacters(in: .whitespacesAndNewlines) },
                assetCode: await MainActor.run { self.targetAssetCode.trimmingCharacters(in: .whitespacesAndNewlines) },
                commAddress: await MainActor.run { self.targetCommAddress.trimmingCharacters(in: .whitespacesAndNewlines) })
            let wf = await MainActor.run { self.makeWorkflow() }
            let results = wf.runSteps(keys, targets: targets)
            await MainActor.run {
                for (k, r) in zip(stepKeys, results) { self.applyResult(r, stepKey: k) }
                if let failed = results.first(where: { !$0.success }) {
                    self.statusPill = "失败: \(failed.message)"
                    self.log("流程失败，已停在失败步骤: \(failed.message)")
                } else {
                    self.statusPill = "当前批次步骤完成"
                }
                self.busy = false
            }
        }
    }

    func runAll() {
        guard !busy, connected else { return }
        guard validateTargets(QuickAssetWorkflow.WORKFLOW_STEPS.flatMap { $0.1 }) else { return }
        confirmRunAll = true
    }

    func confirmRunAllAction() {
        confirmRunAll = false
        resetSteps()
        runSteps(QuickAssetWorkflow.WORKFLOW_STEPS.flatMap { $0.1 },
                 stepKeys: QuickAssetWorkflow.WORKFLOW_STEPS.map { $0.0 })
    }

    func runNext() {
        guard let idx = QuickAssetWorkflow.WORKFLOW_STEPS.firstIndex(where: { stepUi[$0.0]?.status != .done }) else {
            log("所有步骤已完成。")
            return
        }
        let (title, methods) = QuickAssetWorkflow.WORKFLOW_STEPS[idx]
        runSteps(methods, stepKeys: [title])
    }

    func doAutoBaud() {
        guard !busy, connected else { return }
        busy = true
        Task.detached(priority: .userInitiated) {
            let wf = await MainActor.run { self.makeWorkflow() }
            let currentBaud = await MainActor.run { self.baudrate }
            let candidates = ([currentBaud] +
                [300, 600, 1200, 2400, 4800, 9600, 19200, 38400, 57600, 115200, 230400, 460800])
            var unique: [Int] = []
            for b in candidates where !unique.contains(b) { unique.append(b) }
            let found = wf.autoDetectBaudrate(unique)
            await MainActor.run {
                if let found = found {
                    self.baudrate = found
                    self.statusPill = "已识别波特率: \(found)"
                    self.log("自动识别波特率成功: \(found)（执行完整流程时会重新配置链路）")
                } else {
                    self.statusPill = "自动识别波特率失败"
                    self.log("自动识别波特率失败；已尝试所有候选波特率")
                }
                self.busy = false
            }
        }
    }

    func doReadAddress() {
        guard !busy, connected else { return }
        busy = true
        setStep("连接电表/读通信地址", .running, "执行中")
        Task.detached(priority: .userInitiated) {
            let wf = await MainActor.run { self.makeWorkflow() }
            let r = wf.readAddress()
            await MainActor.run {
                self.applyResult(r, stepKey: "连接电表/读通信地址")
                self.busy = false
            }
        }
    }

    func doManualReadback() {
        guard !busy, connected else { return }
        busy = true
        statusPill = "正在手工抄读三项"
        Task.detached(priority: .userInitiated) {
            let wf = await MainActor.run { self.makeWorkflow() }
            let r = wf.readCurrentValues()
            await MainActor.run {
                self.applyResult(r, stepKey: "采集原备表数据")
                self.statusPill = r.success ? "手工抄读完成" : "手工抄读失败: \(r.message)"
                self.log("手工抄读三项: \(r.message)")
                self.busy = false
            }
        }
    }

    // MARK: - 台账

    func saveRecord() {
        guard let orig = originalSnapshot,
              let ver = verifiedSnapshot ?? shownAfterSnapshot else {
            alertMessage = "请先采集原备表数据并完成回读确认/手工抄读"
            return
        }
        let rec = LedgerWriter.Record(region: region,
                                      spareMeterNo: orig.meterNo, spareCommAddress: orig.commAddress, spareAssetCode: orig.assetCode,
                                      newMeterNo: ver.meterNo, newCommAddress: ver.commAddress, newAssetCode: ver.assetCode)
        do {
            let info = try LedgerWriter.save(rec, outputDir: Self.defaultOutputDir)
            regions = LedgerWriter.listRegions(Self.defaultOutputDir)
            statusPill = "维护记录已保存: \(info.fileURL.lastPathComponent) #\(info.seqNo)"
            log("已保存至 \(info.fileURL.lastPathComponent)（序号 \(info.seqNo)，第 \(info.rowIndex) 行） | 备表=(\(orig.meterNo), \(orig.commAddress), \(orig.assetCode)) -> 修改表=(\(ver.meterNo), \(ver.commAddress), \(ver.assetCode))")
        } catch {
            alertMessage = "保存失败: \(error.localizedDescription)"
        }
    }

    func createRegion() {
        do {
            let (url, created) = try LedgerWriter.createRegionWorkbook(newRegionInput, outputDir: Self.defaultOutputDir)
            region = url.deletingPathExtension().lastPathComponent
            regions = LedgerWriter.listRegions(Self.defaultOutputDir)
            log(created ? "已新建维护台账: \(url.lastPathComponent)" : "维护台账已存在，已切换选中: \(url.lastPathComponent)")
            newRegionInput = ""
            showAddRegion = false
        } catch {
            alertMessage = error.localizedDescription
        }
    }

    var summaryText: String {
        """
        将按完整链路执行：配置链路、连接电表/读通信地址、读 ESAM、建立应用链接、采集原备表数据，然后写入三项数据并回读确认。

        当前通信地址：\(currentAddress)
        表号：\(targetMeterNo.isEmpty ? "保持当前表号" : targetMeterNo)
        资产号：\(targetAssetCode.isEmpty ? "写入空资产号" : targetAssetCode)（\(assetPadLeft ? "高位补00" : "低位补00")）
        通信地址：\(targetCommAddress.isEmpty ? "保持当前地址" : targetCommAddress)
        维护台账：\(region).xlsx

        确认继续？
        """
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? { index >= 0 && index < count ? self[index] : nil }
}
