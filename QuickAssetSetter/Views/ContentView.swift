import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: - Apple HIG Light 色板（与 PC 版 / Android 版保持一致）
enum AppColors {
    static let surface = Color(red: 0.961, green: 0.961, blue: 0.969)      // #F5F5F7
    static let panel = Color.white
    static let panelSubtle = Color(red: 0.937, green: 0.937, blue: 0.957)  // #EFEFF4
    static let input = Color(red: 0.965, green: 0.965, blue: 0.980)
    static let text = Color(red: 0.114, green: 0.114, blue: 0.125)         // #1D1D1F
    static let muted = Color(red: 0.427, green: 0.427, blue: 0.447)        // #6D6D72
    static let tertiary = Color(red: 0.600, green: 0.600, blue: 0.627)
    static let accent = Color(red: 0.000, green: 0.478, blue: 1.000)       // #007AFF
    static let accentSoft = Color(red: 0.902, green: 0.945, blue: 1.000)
    static let success = Color(red: 0.133, green: 0.773, blue: 0.369)      // #34C759
    static let successSoft = Color(red: 0.914, green: 0.969, blue: 0.933)
    static let danger = Color(red: 1.000, green: 0.231, blue: 0.188)       // #FF3B30
    static let dangerSoft = Color(red: 1.000, green: 0.929, blue: 0.918)
    static let borderSoft = Color(red: 0.898, green: 0.898, blue: 0.918)
    static let separator = Color(red: 0.902, green: 0.902, blue: 0.918)
}

struct ContentView: View {
    @StateObject private var model = AppModel()
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 12) {
                    bleCard
                    targetCard
                    workflowCard
                    ledgerCard
                    logCard
                    Spacer(minLength: 24)
                }
                .padding(16)
                .frame(maxWidth: sizeClass == .regular ? 720 : .infinity)
            }
            .background(AppColors.surface.ignoresSafeArea())
            .navigationTitle("快速资产号修改工具")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    HStack(spacing: 8) {
                        StatusPill(connected: model.connected, text: model.statusPill)
                        Button {
                            model.showVersion = true
                        } label: {
                            Image(systemName: "info.circle")
                                .foregroundColor(AppColors.accent)
                        }
                    }
                }
            }
        }
        .alert("提示", isPresented: Binding(
            get: { model.alertMessage != nil },
            set: { if !$0 { model.alertMessage = nil } }
        )) {
            Button("好", role: .cancel) { }
        } message: {
            Text(model.alertMessage ?? "")
        }
        .alert("确认执行完整流程", isPresented: $model.confirmRunAll) {
            Button("取消", role: .cancel) { }
            Button("确认") { model.confirmRunAllAction() }
        } message: {
            Text(model.summaryText)
        }
        .sheet(isPresented: $model.showAddRegion) {
            addRegionSheet
        }
        .sheet(isPresented: $model.showVersion) {
            versionSheet
        }
        .sheet(isPresented: $model.showRawFrames) {
            rawFramesSheet
        }
    }

    // MARK: - 1. BLE 连接

    private var bleCard: some View {
        CardBlock(title: "ED-N2 蓝牙连接", subtitle: "数熵 ED-N2-RS485 · BLE 透传 RS485") {
            HStack(spacing: 8) {
                Button {
                    model.scanDevices()
                } label: {
                    HStack {
                        if model.busy { ProgressView().scaleEffect(0.8) }
                        Text(model.busy ? "扫描中..." : "扫描设备")
                            .font(.system(size: 13, weight: .medium))
                    }
                    .frame(maxWidth: .infinity, minHeight: 36)
                    .background(AppColors.input)
                    .foregroundColor(AppColors.accent)
                    .cornerRadius(10)
                }
                .disabled(model.busy)

                Button {
                    model.toggleConnect()
                } label: {
                    Text(model.connected ? "断开" : "连接")
                        .font(.system(size: 13, weight: .semibold))
                        .frame(minWidth: 74, minHeight: 36)
                        .background(model.connected ? AppColors.danger : AppColors.accent)
                        .foregroundColor(.white)
                        .cornerRadius(10)
                }
                .disabled(model.busy)
            }

            if !model.devices.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("发现设备").font(.system(size: 11)).foregroundColor(AppColors.muted)
                    ForEach(model.devices) { dev in
                        Button {
                            model.selectedDeviceId = dev.id
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: model.selectedDeviceId == dev.id ? "checkmark.circle.fill" : "circle")
                                    .foregroundColor(model.selectedDeviceId == dev.id ? AppColors.accent : AppColors.tertiary)
                                Text(dev.name).font(.system(size: 13)).foregroundColor(AppColors.text)
                                Spacer()
                                Text(dev.id.uuidString.suffix(8))
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundColor(AppColors.tertiary)
                            }
                            .padding(.horizontal, 10).padding(.vertical, 8)
                            .background(model.selectedDeviceId == dev.id ? AppColors.accentSoft : AppColors.panelSubtle)
                            .cornerRadius(8)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    InfoChip(label: "RS485", value: model.serialLabel)
                    if !model.batteryText.isEmpty { InfoChip(label: "电池", value: parseBattery(model.batteryText)) }
                    if !model.uartStatusHex.isEmpty { InfoChip(label: "UART", value: String(model.uartStatusHex.prefix(12))) }
                }
            }
            .padding(.top, 4)

            DisclosureGroup("高级串口 / 加密机参数", isExpanded: Binding(
                get: { model.showAdvanced },
                set: { model.showAdvanced = $0 }
            )) {
                VStack(spacing: 8) {
                    Picker("波特率", selection: $model.baudrate) {
                        ForEach([1200, 2400, 4800, 9600, 19200, 38400, 57600, 115200, 230400, 460800], id: \.self) {
                            Text(String($0)).tag($0)
                        }
                    }
                    HStack(spacing: 8) {
                        Picker("数据位", selection: $model.dataBits) {
                            ForEach([5, 6, 7, 8], id: \.self) { Text(String($0)).tag($0) }
                        }
                        Picker("校验位", selection: $model.parity) {
                            Text("N").tag(0); Text("O").tag(1); Text("E").tag(2)
                        }
                        Picker("停止位", selection: $model.stopBits) {
                            Text("1").tag(0); Text("1.5").tag(1); Text("2").tag(2)
                        }
                    }
                    HStack(spacing: 8) {
                        LabeledField("超时(ms)", text: Binding(
                            get: { String(model.timeoutMs) },
                            set: { model.timeoutMs = Int($0) ?? 0 }))
                        LabeledField("重发次数", text: Binding(
                            get: { String(model.retries) },
                            set: { model.retries = Int($0) ?? 0 }))
                    }
                    Divider().background(AppColors.borderSoft)
                    Text("加密机（JMJ · DNB 管道协议）")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(AppColors.muted)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    HStack(spacing: 8) {
                        LabeledField("主机", text: $model.encryptHost)
                        LabeledField("端口", text: $model.encryptPort)
                            .frame(maxWidth: 100)
                    }
                }
                .padding(.top, 6)
            }
            .font(.system(size: 12, weight: .medium))
            .foregroundColor(AppColors.accent)
            .accentColor(AppColors.accent)
        }
    }

    // MARK: - 2. 目标参数

    private var targetCard: some View {
        CardBlock(title: "本次换表目标", subtitle: "留空则保持当前表号/通信地址；完整流程前请核对") {
            LabeledField("新表号", text: $model.targetMeterNo, keyboard: .numberPad)
            LabeledField("新资产管理码", text: $model.targetAssetCode)
            LabeledField("新通信地址", text: $model.targetCommAddress, keyboard: .numberPad)
            Toggle("资产号高位补零（前补 00 至 32 字节）", isOn: $model.assetPadLeft)
                .font(.system(size: 12))
                .foregroundColor(AppColors.text)
                .toggleStyle(SwitchToggleStyle(tint: AppColors.accent))
            Toggle("允许将资产号写为空", isOn: $model.allowEmptyAsset)
                .font(.system(size: 12))
                .foregroundColor(AppColors.text)
                .toggleStyle(SwitchToggleStyle(tint: AppColors.accent))
            summaryGrid
                .padding(.top, 4)
        }
    }

    private var summaryGrid: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("当前通信地址").font(.system(size: 10)).foregroundColor(AppColors.tertiary)
            Text(model.currentAddress)
                .font(.system(size: 13, weight: .medium, design: .monospaced))
                .foregroundColor(AppColors.text)
            HStack(alignment: .top, spacing: 12) {
                SummaryItem(label: "表号", value: model.targetMeterNo.isEmpty ? "保持当前表号" : model.targetMeterNo)
                SummaryItem(label: "资产号", value: model.targetAssetCode.isEmpty
                            ? (model.assetPadLeft ? "写入空资产号" : "未填写（禁止写空）")
                            : model.targetAssetCode)
            }
            SummaryItem(label: "通信地址", value: model.targetCommAddress.isEmpty ? "保持当前地址" : model.targetCommAddress)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppColors.panelSubtle)
        .cornerRadius(10)
    }

    // MARK: - 3. 流程

    private var workflowCard: some View {
        CardBlock(title: "执行流程", subtitle: model.progressText) {
            HStack(spacing: 8) {
                Button {
                    model.runAll()
                } label: {
                    Text("执行完整流程").font(.system(size: 13, weight: .semibold))
                        .frame(maxWidth: .infinity, minHeight: 36)
                        .background(model.connected && !model.busy ? AppColors.accent : AppColors.tertiary)
                        .foregroundColor(.white).cornerRadius(10)
                }
                .disabled(model.busy || !model.connected)

                Button {
                    model.runNext()
                } label: {
                    Text("执行下一步").font(.system(size: 13, weight: .medium))
                        .frame(maxWidth: .infinity, minHeight: 36)
                        .overlay(RoundedRectangle(cornerRadius: 10).stroke(AppColors.accent, lineWidth: 1))
                        .foregroundColor(AppColors.accent)
                }
                .disabled(model.busy || !model.connected)
            }

            HStack(spacing: 6) {
                SmallAction("识别波特率", enabled: model.connected && !model.busy) { model.doAutoBaud() }
                SmallAction("读通信地址", enabled: model.connected && !model.busy) { model.doReadAddress() }
                SmallAction("手工抄读三项", enabled: model.connected && !model.busy) { model.doManualReadback() }
                SmallAction("重置状态", enabled: !model.busy) {
                    model.resetSteps()
                    model.log("流程状态已重置。")
                }
            }
            .padding(.top, 6)

            VStack(spacing: 0) {
                ForEach(Array(QuickAssetWorkflow.WORKFLOW_STEPS.enumerated()), id: \.offset) { idx, item in
                    StepRow(index: idx + 1, title: item.0, state: model.stepUi[item.0] ?? StepUiState())
                    if idx < QuickAssetWorkflow.WORKFLOW_STEPS.count - 1 {
                        Divider().background(AppColors.separator).padding(.leading, 19)
                    }
                }
            }
            .padding(.top, 6)
        }
    }

    // MARK: - 4. 台账

    private var ledgerCard: some View {
        CardBlock(title: "维护数据对照与台账归档",
                  subtitle: model.originalSnapshot != nil ? "已采集原备表数据" : "等待建立应用链接") {
            Text("备表原值").font(.system(size: 12, weight: .semibold)).foregroundColor(AppColors.muted)
            SnapshotRow(label1: "原表号", value1: model.originalSnapshot?.meterNo,
                        label2: "原通讯地址", value2: model.originalSnapshot?.commAddress)
            SnapshotRow(label1: "原资产管理码", value1: model.originalSnapshot?.assetCode, label2: "", value2: nil)

            Text("修改/复核").font(.system(size: 12, weight: .semibold)).foregroundColor(AppColors.muted)
                .padding(.top, 6)
            SnapshotRow(label1: "新表号", value1: model.shownAfterSnapshot?.meterNo,
                        label2: "新通讯地址", value2: model.shownAfterSnapshot?.commAddress)
            SnapshotRow(label1: "新资产管理码", value1: model.shownAfterSnapshot?.assetCode, label2: "", value2: nil)

            HStack(spacing: 6) {
                Text("地区/台账").font(.system(size: 12)).foregroundColor(AppColors.muted)
                TextField("河南表", text: $model.region)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 13, design: .monospaced))
                Menu {
                    ForEach(model.regions, id: \.self) { r in
                        Button(r) { model.region = r }
                    }
                } label: {
                    Image(systemName: "chevron.down.circle").foregroundColor(AppColors.accent)
                }
                Button("添加") { model.showAddRegion = true }
                    .font(.system(size: 12))
                    .foregroundColor(AppColors.accent)
            }
            .padding(.top, 6)

            Text("保存路径: \(AppModel.defaultOutputDir.path)/\(model.region).xlsx")
                .font(.system(size: 10))
                .foregroundColor(AppColors.tertiary)

            HStack(spacing: 8) {
                Button {
                    model.saveRecord()
                } label: {
                    Text("保存维护记录").font(.system(size: 13, weight: .semibold))
                        .frame(maxWidth: .infinity, minHeight: 36)
                        .background(model.originalSnapshot != nil && model.shownAfterSnapshot != nil ? AppColors.accent : AppColors.tertiary)
                        .foregroundColor(.white).cornerRadius(10)
                }
                .disabled(model.originalSnapshot == nil || model.shownAfterSnapshot == nil)

                Button {
                    presentFiles()
                } label: {
                    Text("打开目录").font(.system(size: 13, weight: .medium))
                        .frame(minWidth: 90, minHeight: 36)
                        .overlay(RoundedRectangle(cornerRadius: 10).stroke(AppColors.accent, lineWidth: 1))
                        .foregroundColor(AppColors.accent)
                }
            }
            .padding(.top, 6)
        }
    }

    private func presentFiles() {
        let files = (try? FileManager.default.contentsOfDirectory(at: AppModel.defaultOutputDir,
                                                                  includingPropertiesForKeys: [.creationDateKey]))
            .map { $0.filter { $0.pathExtension.lowercased() == "xlsx" } } ?? []
        guard !files.isEmpty else {
            model.alertMessage = "台账目录为空，保存维护记录后即可查看"
            return
        }
        let latest = files.sorted { creationDate(of: $0) > creationDate(of: $1) }.first!
        let share = UIActivityViewController(activityItems: [latest], applicationActivities: nil)
        UIApplication.shared.topViewController?.present(share, animated: true)
    }

    // MARK: - 5. 日志

    private var logCard: some View {
        CardBlock(title: "日志和原始报文", subtitle: "\(model.logs.count) 条记录") {
            HStack {
                if let detail = model.detailResult {
                    Button("最近报文: \(detail.step)") { model.showRawFrames = true }
                        .font(.system(size: 11))
                        .foregroundColor(AppColors.accent)
                }
                Spacer()
                Button("清空日志") { model.logs.removeAll() }
                    .font(.system(size: 11))
                    .foregroundColor(AppColors.muted)
            }
            ScrollView {
                Text(model.logs.joined(separator: "\n").isEmpty
                     ? "界面已启动。默认台账保存目录: \(AppModel.defaultOutputDir.path)"
                     : model.logs.joined(separator: "\n"))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(AppColors.text)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minHeight: 150, maxHeight: 300)
            .padding(10)
            .background(AppColors.panelSubtle)
            .cornerRadius(10)
        }
    }

    // MARK: - Sheets

    private var addRegionSheet: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                Text("请输入维护地区，例如：江苏表、安徽表、河北表（将在 output 目录新建对应 Excel 模板）")
                    .font(.system(size: 12)).foregroundColor(AppColors.muted)
                TextField("地区名称", text: $model.newRegionInput)
                    .textFieldStyle(.roundedBorder)
                Spacer()
            }
            .padding(16)
            .navigationTitle("新建维护台账")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { model.showAddRegion = false }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { model.createRegion() }
                }
            }
        }
        .presentationDetents([.height(220)])
    }

    private var versionSheet: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    Text("1.0.0  (ED-N2 BLE 版)").font(.system(size: 14, weight: .semibold))
                    Text("• 基于数熵 ED-N2-RS485 BLE 蓝牙透传，完整复刻桌面版 9 步 DL/T 698.45 备表资产号修改流程")
                    Text("• 支持 JMJ 加密机（DNB_YYLJ / DNB_YZYYLJ / DNB_RWSJ2 / DNB_YZRWSJ / DNB_SZESAM）")
                    Text("• 支持原备表数据采集、改后回读确认、手工抄读三项与自动波特率识别")
                    Text("• 按地区生成标准 .xlsx 维护台账，文本格式 @ 防止前导零丢失")
                    Text("• 适配 iOS 原生 CoreBluetooth 与 Apple HIG 界面")
                }
                .font(.system(size: 13))
                .foregroundColor(AppColors.text)
                .padding(16)
            }
            .navigationTitle("版本更新记录 - 1.0.0")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("关闭") { model.showVersion = false }
                }
            }
        }
        .presentationDetents([.medium])
    }

    private var rawFramesSheet: some View {
        NavigationStack {
            ScrollView {
                if let r = model.detailResult {
                    VStack(alignment: .leading, spacing: 12) {
                        FrameBlock(title: "请求 APDU", text: r.requestApdu)
                        FrameBlock(title: "请求帧", text: r.requestFrame)
                        FrameBlock(title: "响应帧", text: r.responseFrame)
                        FrameBlock(title: "响应 APDU", text: r.responseApdu)
                    }
                    .padding(16)
                }
            }
            .navigationTitle("原始报文 · \(model.detailResult?.step ?? "")")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("关闭") { model.showRawFrames = false }
                }
            }
        }
        .presentationDetents([.large])
    }
}

// MARK: - 子组件

private struct StatusPill: View {
    let connected: Bool
    let text: String
    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(connected ? AppColors.success : AppColors.tertiary).frame(width: 7, height: 7)
            Text(text).font(.system(size: 10))
                .lineLimit(1)
                .foregroundColor(connected ? AppColors.success : AppColors.muted)
                .frame(maxWidth: 150)
        }
        .padding(.horizontal, 9).padding(.vertical, 5)
        .background(connected ? AppColors.successSoft : AppColors.input)
        .cornerRadius(12)
    }
}

private struct CardBlock<Content: View>: View {
    let title: String
    let subtitle: String?
    @ViewBuilder let content: Content

    init(title: String, subtitle: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.subtitle = subtitle
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 15, weight: .semibold)).foregroundColor(AppColors.text)
                if let subtitle = subtitle {
                    Text(subtitle).font(.system(size: 11)).foregroundColor(AppColors.muted)
                }
            }
            content
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppColors.panel)
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(AppColors.borderSoft, lineWidth: 1))
        .cornerRadius(14)
    }
}

private struct InfoChip: View {
    let label: String
    let value: String
    var body: some View {
        HStack(spacing: 4) {
            Text(label + " ").font(.system(size: 10)).foregroundColor(AppColors.muted)
            Text(value).font(.system(size: 10, weight: .medium, design: .monospaced)).foregroundColor(AppColors.text)
        }
        .padding(.horizontal, 9).padding(.vertical, 5)
        .background(AppColors.input).cornerRadius(8)
    }
}

private struct LabeledField: View {
    let label: String
    @Binding var text: String
    var keyboard: UIKeyboardType = .default

    init(_ label: String, text: Binding<String>, keyboard: UIKeyboardType = .default) {
        self.label = label
        self._text = text
        self.keyboard = keyboard
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(.system(size: 11)).foregroundColor(AppColors.muted)
            TextField("", text: $text)
                .keyboardType(keyboard)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .font(.system(size: 13, design: .monospaced))
                .padding(8)
                .background(AppColors.input)
                .overlay(RoundedRectangle(cornerRadius: 9).stroke(AppColors.borderSoft, lineWidth: 1))
                .cornerRadius(9)
        }
        .frame(maxWidth: .infinity)
    }
}

private struct SummaryItem: View {
    let label: String
    let value: String
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.system(size: 10)).foregroundColor(AppColors.tertiary)
            Text(value).font(.system(size: 12, design: .monospaced)).foregroundColor(AppColors.text)
                .lineLimit(2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct SmallAction: View {
    let title: String
    let enabled: Bool
    let action: () -> Void
    init(_ title: String, enabled: Bool = true, _ action: @escaping () -> Void) {
        self.title = title; self.enabled = enabled; self.action = action
    }
    var body: some View {
        Button(action: action) {
            Text(title).font(.system(size: 11)).lineLimit(1)
                .frame(maxWidth: .infinity, minHeight: 28)
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(enabled ? AppColors.accent : AppColors.borderSoft, lineWidth: 1))
                .foregroundColor(enabled ? AppColors.accent : AppColors.tertiary)
        }
        .disabled(!enabled)
    }
}

private struct StepRow: View {
    let index: Int
    let title: String
    let state: StepUiState
    var body: some View {
        let color: Color = {
            switch state.status {
            case .pending: return AppColors.tertiary.opacity(0.45)
            case .running: return AppColors.accent
            case .done: return AppColors.success
            case .failed: return AppColors.danger
            }
        }()
        HStack(spacing: 10) {
            Circle().fill(color).frame(width: 9, height: 9)
            VStack(alignment: .leading, spacing: 2) {
                Text("\(index). \(title)")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(state.status == .pending ? AppColors.muted : AppColors.text)
                Text(state.label).font(.system(size: 10))
                    .lineLimit(1)
                    .foregroundColor(state.status == .done ? AppColors.success
                                     : state.status == .failed ? AppColors.danger : AppColors.tertiary)
            }
            Spacer()
            Text(statusLabel).font(.system(size: 10)).foregroundColor(color)
        }
        .padding(.vertical, 9)
    }
    private var statusLabel: String {
        switch state.status {
        case .pending: return "待执行"
        case .running: return "执行中"
        case .done: return "完成"
        case .failed: return "失败"
        }
    }
}

private struct SnapshotRow: View {
    let label1: String
    let value1: String?
    let label2: String
    let value2: String?
    var body: some View {
        HStack(spacing: 8) {
            snapshotCell(label1, value1)
            if !label2.isEmpty { snapshotCell(label2, value2) }
        }
        .padding(.bottom, 4)
    }
    private func snapshotCell(_ label: String, _ value: String?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.system(size: 10)).foregroundColor(AppColors.tertiary)
            Text(value?.isEmpty == false ? value! : (value == nil ? "未采集" : "(空)"))
                .font(.system(size: 12, design: .monospaced))
                .foregroundColor(value == nil ? AppColors.tertiary : AppColors.text)
                .lineLimit(2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct FrameBlock: View {
    let title: String
    let text: String
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 12, weight: .semibold)).foregroundColor(AppColors.muted)
            Text(text.isEmpty ? "(空)" : Hex.fmt(text))
                .font(.system(size: 10, design: .monospaced))
                .foregroundColor(AppColors.text)
                .textSelection(.enabled)
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(AppColors.panelSubtle).cornerRadius(8)
        }
    }
}

private func creationDate(of url: URL) -> Date {
    let values = try? url.resourceValues(forKeys: [.creationDateKey])
    return values?.creationDate ?? .distantPast
}

private func parseBattery(_ text: String) -> String {
    var map: [String: String] = [:]
    for part in text.split(separator: ";") {
        let kv = part.split(separator: "=", maxSplits: 1)
        if kv.count == 2 { map[String(kv[0])] = String(kv[1]) }
    }
    let p = map["BAT_P"] ?? "?"
    let v = map["BAT_V"] ?? "?"
    let chg = map["BAT_CHG"] == "1" ? " ⚡" : ""
    return "\(p)% \(v)V\(chg)"
}

private extension UIApplication {
    var topViewController: UIViewController? {
        guard let scene = connectedScenes.first as? UIWindowScene,
              let root = scene.windows.first(where: { $0.isKeyWindow })?.rootViewController else { return nil }
        var vc = root
        while let presented = vc.presentedViewController { vc = presented }
        return vc
    }
}
