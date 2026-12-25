import Foundation

/// DL/T 698.45 备表资产号快速修改全流程（与 PC 版 workflow.py / Android Workflow.kt 对齐）
final class QuickAssetWorkflow {
    struct Config {
        var currentAddress: String = "111111111111"
        let clientAddress: String = "A0"
        var logicalAddr: Int = 0
        var addrType: Int = 0
        var nFe: Int = 4
        var frameMaxSize: Int = 512
        var connectType: Int = 2
        var encryptType: Int = 0
        var operateMode: Int = 3
        var timeTag: String = "00"
        var assetCodePadLeft: Bool = false
        var encryptHost: String = "183.129.139.220"
        var encryptPort: Int = 9009
        var encryptTimeoutMs: Int = 10000
    }

    struct TargetValues {
        var meterNo: String = ""
        var assetCode: String = ""
        var commAddress: String = ""
    }

    struct Snapshot {
        var meterNo: String
        var commAddress: String
        var assetCode: String

        var asDict: [String: String] {
            ["meter_no": meterNo, "comm_address": commAddress, "asset_code": assetCode]
        }
    }

    struct StepResult: Identifiable {
        let id = UUID()
        let step: String
        let success: Bool
        let message: String
        var requestApdu: String = ""
        var requestFrame: String = ""
        var responseFrame: String = ""
        var responseApdu: String = ""
        var details: [String: Any] = [:]
    }

    struct ApduExchangeError: Error {
        let message: String
        var requestFrame: String = ""
        var responseFrame: String = ""
        var responseApdu: String = ""
        var localizedDescription: String { message }
    }

    static let ESAM_INFO_OADS = ["F1000200", "F1000300", "F1000400", "F1000500", "F1000600", "F1000701", "40020200"]
    static let DAR_TEXT: [Int: String] = [
        0: "成功", 1: "硬件失效", 2: "暂时失效", 3: "拒绝读写", 4: "对象未定义",
        5: "对象接口类不符合", 6: "对象不存在", 7: "类型不匹配", 8: "越界", 9: "数据块不可用",
        10: "分帧传输已取消", 11: "不处于分帧传输状态", 12: "块写取消", 13: "不存在块写状态",
        14: "数据块序号无效", 15: "密码错/未授权", 16: "通信速率不能更改",
        17: "年时区数超", 18: "日时段数超", 19: "费率数超", 20: "安全认证不匹配",
        21: "重复充值", 22: "ESAM 验证失败", 23: "安全认证失败"
    ]
    static let CONNECT_RESULT_TEXT: [String: String] = [
        "00": "允许建立应用连接", "01": "密码错误", "02": "对称解密错误",
        "03": "非对称解密错误", "04": "签名错误", "05": "协议版本不匹配",
        "06": "ESAM通信故障", "FF": "其他错误"
    ]
    static let DEFAULT_CONNECT_CONSULT: [String: String] = [
        "protocolNo": "0016",
        "protocolConformance": "FFFFFFFFC0000000",
        "functionConformance": "FFFEC400000000000000000000000000",
        "maxSizeOfTransmitBuf": "512",
        "maxSizeOfReceiveBuf": "512",
        "maxSizeOfWindow": "1",
        "maxSizeOfApdu": "2000",
        "nTimeOut": "7200"
    ]
    static let WORKFLOW_STEPS: [(String, [String])] = [
        ("配置串口属性", ["configureLink"]),
        ("连接电表/读通信地址", ["openLink", "readAddress"]),
        ("读 ESAM 信息", ["readEsamInfo"]),
        ("建立应用链接", ["connectManage"]),
        ("采集原备表数据", ["readOriginalValues"]),
        ("写表号", ["writeMeterNo"]),
        ("写资产号", ["writeAssetCode"]),
        ("写通信地址", ["writeCommAddress"]),
        ("回读确认", ["verifyReads"])
    ]

    static func darText(_ code: Int) -> String {
        DAR_TEXT[code] ?? String(format: "未知 DAR 0x%02X", code)
    }
    static func connectResultText(_ code: String) -> String {
        CONNECT_RESULT_TEXT[code] ?? "未知结果 0x\(code)"
    }

    var config: Config
    let transport: BleTransport
    let encryptClient: JmjClient
    private let onEvent: (String) -> Void

    var session: [String: String] = [:]
    private(set) var remoteAuthorized = false
    private(set) var originalSnapshot: Snapshot?
    private(set) var verifiedSnapshot: Snapshot?
    private(set) var events: [String] = []
    private var lastReqFrames: [String] = []
    private var lastRespFrames: [String] = []

    init(config: Config, transport: BleTransport, onEvent: @escaping (String) -> Void = { _ in }) {
        self.config = config
        self.transport = transport
        self.encryptClient = JmjClient(host: config.encryptHost, port: config.encryptPort, timeoutMs: config.encryptTimeoutMs)
        self.onEvent = onEvent
    }

    func updateEncryptEndpoint(host: String, port: Int) {
        config.encryptHost = host
        config.encryptPort = port
        encryptClient.host = host
        encryptClient.port = UInt16(clamping: port)
    }

    @discardableResult
    private func record(_ result: StepResult) -> StepResult {
        events.append("\(result.step): \(result.message)")
        onEvent("\(result.step): \(result.message)")
        return result
    }

    private func requireEncryptedSuccess(_ res: JmjClient.Result, _ command: String) throws {
        guard res["Success"] == "True" else {
            throw NSError(domain: "Workflow", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "\(command) failed: \(res["Err"] ?? "未知加解密错误")"])
        }
    }

    private func requireSessionFields(_ fields: String...) throws {
        let missing = fields.filter { (session[$0] ?? "").isEmpty }
        guard missing.isEmpty else {
            throw NSError(domain: "Workflow", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "missing session fields: \(missing.joined(separator: ","))"])
        }
    }

    private func requireAuthorized() throws {
        try requireSessionFields("EsamSerialNo", "MeterNo", "KeyState", "ASCTR", "OutRandHost", "OutSessionKey")
        guard remoteAuthorized else {
            throw NSError(domain: "Workflow", code: 3, userInfo: [NSLocalizedDescriptionKey: "请先建立应用连接"])
        }
    }

    private func effectiveMeterNo(_ input: String?) throws -> String {
        let raw = (input ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let text = raw.isEmpty ? (session["MeterNo"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines) : raw
        guard !text.isEmpty else {
            throw NSError(domain: "Workflow", code: 4, userInfo: [NSLocalizedDescriptionKey: "新表号为空，且尚未读取到当前表号"])
        }
        return try Hex.zfillNumeric(String(text.prefix(16)), width: 16, field: "meter_no")
    }

    private func effectiveCommAddress(_ input: String?) throws -> String {
        let raw = (input ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let text = raw.isEmpty ? config.currentAddress.trimmingCharacters(in: .whitespacesAndNewlines) : raw
        guard !text.isEmpty else {
            throw NSError(domain: "Workflow", code: 5, userInfo: [NSLocalizedDescriptionKey: "新通信地址为空，且尚未读取到当前通信地址"])
        }
        return try Hex.zfillNumeric(text, width: 12, field: "comm_address")
    }

    private func err(_ msg: String, code: Int = 9) -> NSError {
        NSError(domain: "Workflow", code: code, userInfo: [NSLocalizedDescriptionKey: msg])
    }

    // MARK: - 基础步骤

    @discardableResult
    func configureLink() -> StepResult {
        do {
            config.currentAddress = try Hex.zfillNumeric(config.currentAddress, width: 12, field: "current_address")
            return record(StepResult(step: "配置串口属性", success: true, message: "配置有效", details: ["transport_kind": "ble"]))
        } catch {
            return record(StepResult(step: "配置串口属性", success: false, message: error.localizedDescription))
        }
    }

    @discardableResult
    func openLink() -> StepResult {
        guard transport.isConnected else {
            return record(StepResult(step: "打开链路", success: false, message: "BLE 链路未连接"))
        }
        return record(StepResult(step: "打开链路", success: true, message: "链路已打开"))
    }

    @discardableResult
    func readAddress() -> StepResult {
        let frame = Dl698.makeReadAddressBroadcast(config.logicalAddr)
        do {
            let response = try transport.transact(frame)
            let apdu = Dl698.getApduText(response)
            let address = try parseGetResponseValue(apdu, "40010200")
            config.currentAddress = try Hex.zfillNumeric(address, width: 12, field: "read communication address")
            return record(StepResult(step: "读通信地址", success: true, message: "成功",
                                     requestFrame: frame, responseFrame: response, responseApdu: apdu,
                                     details: ["address": config.currentAddress]))
        } catch {
            return record(StepResult(step: "读通信地址", success: false, message: error.localizedDescription,
                                     requestFrame: frame))
        }
    }

    @discardableResult
    func readEsamInfo() -> StepResult {
        let apdu = Axdr.getRequestNormalList(Self.ESAM_INFO_OADS, timetag: config.timeTag, piid: 1)
        do {
            let (reqFrame, respFrame, respApdu) = try sendApdu(apdu)
            let values = try parseGetResponseList(respApdu, Self.ESAM_INFO_OADS)
            session["EsamSerialNo"] = values["F1000200"] ?? ""
            session["EsamVersion"] = values["F1000300"] ?? ""
            session["EsamKeyVersion"] = values["F1000400"] ?? ""
            let asctr = (UInt64(values["F1000701"] ?? "", radix: 16) ?? 0) + 1
            session["ASCTR"] = Hex.h8(asctr)
            session["MeterNo"] = String((values["40020200"] ?? "").suffix(12))
            session["KeyState"] = (session["EsamKeyVersion"] == String(repeating: "0", count: 32)) ? "0" : "1"
            try requireSessionFields("EsamSerialNo", "MeterNo", "EsamKeyVersion", "KeyState", "ASCTR")
            var details: [String: String] = [:]
            for k in ["EsamSerialNo", "MeterNo", "EsamKeyVersion", "KeyState", "ASCTR"] {
                details[k] = session[k] ?? ""
            }
            return record(StepResult(step: "读 ESAM 信息", success: true, message: "成功",
                                     requestApdu: apdu, requestFrame: reqFrame,
                                     responseFrame: respFrame, responseApdu: respApdu, details: details))
        } catch {
            return record(exchangeFailure("读 ESAM 信息", error, apdu))
        }
    }

    @discardableResult
    func connectManage() -> StepResult {
        var apdu = ""
        do {
            try requireSessionFields("EsamSerialNo", "MeterNo", "EsamKeyVersion", "KeyState", "ASCTR")
            let initRes = encryptClient.initSession(session)
            try requireEncryptedSuccess(initRes, "ObjMeterFormalInitSession")
            session["OutRandHost"] = initRes["OutRandHost"] ?? ""
            apdu = try connectRequestApdu(initRes)
            let (reqFrame, respFrame, respApdu) = try sendApdu(apdu)
            let (sessionData, sign) = try parseConnectResponse(respApdu)
            let verify = encryptClient.verifySession(sessionData, sign, session)
            try requireEncryptedSuccess(verify, "ObjMeterFormalVerifySession")
            session["OutSessionKey"] = verify["OutSessionKey"] ?? ""
            remoteAuthorized = true
            return record(StepResult(step: "建立管理应用链接", success: true, message: "验证成功",
                                     requestApdu: apdu, requestFrame: reqFrame,
                                     responseFrame: respFrame, responseApdu: respApdu,
                                     details: ["OutRandHost": session["OutRandHost"] ?? "",
                                               "OutSessionKeyBytes": "\((session["OutSessionKey"] ?? "").count / 2)"]))
        } catch {
            remoteAuthorized = false
            originalSnapshot = nil
            verifiedSnapshot = nil
            session["OutSessionKey"] = ""
            return record(exchangeFailure("建立管理应用链接", error, apdu))
        }
    }

    private func readThreeValues() throws -> ([String: String], [String], [String]) {
        try requireAuthorized()
        var observed: [String: String] = [:]
        var reqFrames: [String] = []
        var respFrames: [String] = []
        for oad in ["40020200", "41030200", "40010200"] {
            let apdu = Axdr.getRequestNormal(oad, timetag: config.timeTag)
            let encrypted = try encrypt698(apdu)
            let (reqFrame, respFrame, respApdu) = try sendApdu(encrypted)
            reqFrames.append(reqFrame)
            respFrames.append(respFrame)
            observed[oad] = try parseGetResponseValue(decrypt698(respApdu), oad)
        }
        return (observed, reqFrames, respFrames)
    }

    @discardableResult
    func readOriginalValues() -> StepResult {
        do {
            let (observed, reqFrames, respFrames) = try readThreeValues()
            lastReqFrames = reqFrames
            lastRespFrames = respFrames
            let snapshot = Snapshot(
                meterNo: String((observed["40020200"] ?? "").suffix(12)),
                commAddress: (observed["40010200"] ?? "").paddingLeft(toLength: 12, with: "0"),
                assetCode: observed["41030200"] ?? ""
            )
            originalSnapshot = snapshot
            return record(StepResult(step: "采集原备表数据", success: true, message: "成功",
                                     requestFrame: reqFrames.joined(separator: "\n"),
                                     responseFrame: respFrames.joined(separator: "\n"),
                                     details: ["original": snapshot.asDict, "observed": observed]))
        } catch {
            originalSnapshot = nil
            return record(StepResult(step: "采集原备表数据", success: false, message: error.localizedDescription,
                                     requestFrame: reqFramesOf(error), details: ["observed": [:]]))
        }
    }

    @discardableResult
    func writeMeterNo(_ meterNo: String) -> StepResult {
        var encrypted = ""
        do {
            try requireAuthorized()
            let meterNo16 = try effectiveMeterNo(meterNo)
            let esamLen = try Axdr.makeAxdrLen(meterNo16.count / 2)
            let esamData = "40020200" + esamLen + meterNo16
            let enc = encryptClient.setEsamData(esamData, session, config.operateMode)
            try requireEncryptedSuccess(enc, "ObjMeterFormalSetESAMData")
            let data = try Axdr.makeStruct([
                Axdr.makeOctetString(esamData),
                Axdr.makeSidMac(enc["OutSID"] ?? "", enc["OutAttachData"] ?? "", enc["OutMAC"] ?? "")
            ])
            let apdu = Axdr.actionRequest("F1000400", data, timetag: config.timeTag)
            encrypted = try encrypt698(apdu)
            let (reqFrame, respFrame, respApdu) = try sendApdu(encrypted)
            let dar = try parseActionResponse(decrypt698(respApdu), "F1000400")
            session["MeterNo"] = String(meterNo16.suffix(12))
            return record(StepResult(step: "写表号", success: dar == "成功", message: dar,
                                     requestApdu: encrypted, requestFrame: reqFrame,
                                     responseFrame: respFrame, responseApdu: respApdu,
                                     details: ["meter_no": String(meterNo16.suffix(12)), "esam_data": esamData]))
        } catch {
            return record(exchangeFailure("写表号", error, encrypted))
        }
    }

    @discardableResult
    func writeAssetCode(_ assetCode: String) -> StepResult {
        var encrypted = ""
        do {
            try requireAuthorized()
            let data = try Axdr.makeVisibleString(assetCode, size: 32, withType: true, padLeft: config.assetCodePadLeft)
            let apdu = Axdr.setRequestNormal("41030200", data, timetag: config.timeTag)
            encrypted = try encrypt698(apdu)
            let (reqFrame, respFrame, respApdu) = try sendApdu(encrypted)
            let dar = try parseSetResponse(decrypt698(respApdu), "41030200")
            return record(StepResult(step: "写资产号", success: dar == "成功", message: dar,
                                     requestApdu: encrypted, requestFrame: reqFrame,
                                     responseFrame: respFrame, responseApdu: respApdu,
                                     details: ["asset_code": assetCode,
                                               "pad_mode": config.assetCodePadLeft ? "高位补00" : "低位补00"]))
        } catch {
            return record(exchangeFailure("写资产号", error, encrypted))
        }
    }

    @discardableResult
    func writeCommAddress(_ commAddress: String) -> StepResult {
        var encrypted = ""
        do {
            try requireAuthorized()
            let newAddress = try effectiveCommAddress(commAddress)
            let data = try Axdr.makeOctetString(newAddress)
            let apdu = Axdr.setRequestNormal("40010200", data, timetag: config.timeTag)
            encrypted = try encrypt698(apdu)
            let (reqFrame, respFrame, respApdu) = try sendApdu(encrypted)
            let dar = try parseSetResponse(decrypt698(respApdu), "40010200")
            if dar == "成功" { config.currentAddress = newAddress }
            return record(StepResult(step: "写通信地址", success: dar == "成功", message: dar,
                                     requestApdu: encrypted, requestFrame: reqFrame,
                                     responseFrame: respFrame, responseApdu: respApdu,
                                     details: ["comm_address": newAddress]))
        } catch {
            return record(exchangeFailure("写通信地址", error, encrypted))
        }
    }

    @discardableResult
    func verifyReads(_ targets: TargetValues) -> StepResult {
        lastReqFrames = []
        lastRespFrames = []
        do {
            let expected: [String: String] = [
                "40020200": String(try effectiveMeterNo(targets.meterNo).suffix(12)),
                "41030200": targets.assetCode,
                "40010200": try effectiveCommAddress(targets.commAddress)
            ]
            let (observed, reqFrames, respFrames) = try readThreeValues()
            lastReqFrames = reqFrames
            lastRespFrames = respFrames
            let verified = Snapshot(
                meterNo: String((observed["40020200"] ?? "").suffix(12)),
                commAddress: (observed["40010200"] ?? "").paddingLeft(toLength: 12, with: "0"),
                assetCode: observed["41030200"] ?? ""
            )
            var mismatches: [String] = []
            if verified.meterNo != expected["40020200"] { mismatches.append("表号") }
            if verified.assetCode != expected["41030200"] { mismatches.append("资产号") }
            if verified.commAddress != expected["40010200"] { mismatches.append("通信地址") }
            let details: [String: Any] = ["expected": expected, "observed": observed, "verified": verified.asDict]
            if !mismatches.isEmpty {
                verifiedSnapshot = nil
                return record(StepResult(step: "回读确认", success: false,
                                         message: "回读不一致: \(mismatches.joined(separator: ","))",
                                         requestFrame: reqFrames.joined(separator: "\n"),
                                         responseFrame: respFrames.joined(separator: "\n"),
                                         details: details))
            }
            verifiedSnapshot = verified
            return record(StepResult(step: "回读确认", success: true, message: "全部一致",
                                     requestFrame: reqFrames.joined(separator: "\n"),
                                     responseFrame: respFrames.joined(separator: "\n"),
                                     details: details))
        } catch {
            verifiedSnapshot = nil
            let req = (error as? ApduExchangeError)?.requestFrame ?? lastReqFrames.joined(separator: "\n")
            let resp = (error as? ApduExchangeError)?.responseFrame ?? lastRespFrames.joined(separator: "\n")
            return record(StepResult(step: "回读确认", success: false, message: error.localizedDescription,
                                     requestFrame: req, responseFrame: resp, details: ["observed": [:]]))
        }
    }

    @discardableResult
    func readCurrentValues() -> StepResult {
        do {
            let (observed, reqFrames, respFrames) = try readThreeValues()
            lastReqFrames = reqFrames
            lastRespFrames = respFrames
            let readback = [
                "meter_no": String((observed["40020200"] ?? "").suffix(12)),
                "asset_code": observed["41030200"] ?? "",
                "comm_address": (observed["40010200"] ?? "").paddingLeft(toLength: 12, with: "0")
            ]
            return record(StepResult(step: "手工抄读确认", success: true, message: "成功",
                                     requestFrame: reqFrames.joined(separator: "\n"),
                                     responseFrame: respFrames.joined(separator: "\n"),
                                     details: ["readback": readback, "observed": observed]))
        } catch {
            let req = (error as? ApduExchangeError)?.requestFrame ?? lastReqFrames.joined(separator: "\n")
            let resp = (error as? ApduExchangeError)?.responseFrame ?? lastRespFrames.joined(separator: "\n")
            return record(StepResult(step: "手工抄读确认", success: false, message: error.localizedDescription,
                                     requestFrame: req, responseFrame: resp))
        }
    }

    func buildMaintenanceRecord(region: String, changedDate: String) throws -> LedgerWriter.Record {
        guard let orig = originalSnapshot else { throw err("尚未采集原备表数据，无法生成维护记录") }
        guard let ver = verifiedSnapshot else { throw err("尚未完成回读确认，无法生成维护记录") }
        return LedgerWriter.Record(region: region,
                                   spareMeterNo: orig.meterNo, spareCommAddress: orig.commAddress, spareAssetCode: orig.assetCode,
                                   newMeterNo: ver.meterNo, newCommAddress: ver.commAddress, newAssetCode: ver.assetCode,
                                   changedDate: changedDate)
    }

    // MARK: - 加解密与链路

    func encrypt698(_ apduText: String, taskType: Int = 3, operateMode: Int? = nil) throws -> String {
        let mode = operateMode ?? config.operateMode
        let apdu = Hex.clean(apduText)
        if mode == 0 { return apdu }
        guard mode == 3 else { throw err("unsupported operate mode: \(mode)") }
        try requireAuthorized()
        let enc = encryptClient.getSessionData(taskType, apdu, session, mode)
        try requireEncryptedSuccess(enc, "ObjMeterFormalGetSessionData")
        let sidMac = try Axdr.makeSidMac(enc["OutSID"] ?? "", enc["OutAttachData"] ?? "", enc["OutMAC"] ?? "", withType: false)
        return try Axdr.securityRequest(Axdr.DATA_ENCRYPT, enc["OutData"] ?? "", Axdr.VERIFY_SID_MAC, sidMac)
    }

    func decrypt698(_ apduText: String, operateMode: Int? = nil) throws -> String {
        let apdu = Hex.clean(apduText)
        let items = apdu.chunked(2)
        guard !items.isEmpty else { return apdu }
        if items[0] != "90" { return apdu }
        guard items.count >= 3 else { throw err("安全响应 APDU 过短") }
        if items[1] == "02" {
            let dar = Int(items[2], radix: 16) ?? 0
            throw err(Self.darText(dar), code: 10)
        }
        var offset = 2
        let (plain, nextOff) = try Axdr.takeOctetString(items, offset)
        offset = nextOff
        let mode = operateMode ?? config.operateMode
        var mac = ""
        if mode == 3 {
            offset += 3
            guard offset + 4 <= items.count else { throw err("安全响应 MAC 字段不足") }
            mac = items[offset..<(offset + 4)].joined()
        }
        let verify = encryptClient.verifyMeterData(plain, mac, session, mode)
        try requireEncryptedSuccess(verify, "ObjMeterFormalVerifyMeterData")
        return verify["OutData"] ?? ""
    }

    private func sendApdu(_ apdu: String) throws -> (String, String, String) {
        let frame = try makeFrame(apdu)
        do {
            let responseFrames = try transactCollectResponseFrames(frame)
            let responseApdu = responseFrames.map { Dl698.getApduText($0) }.joined()
            guard !responseApdu.isEmpty else {
                let raw = responseFrames.joined(separator: "\n")
                throw ApduExchangeError(message: "response is not a valid 698 APDU; raw response: \(String(Hex.fmt(raw).prefix(240)))",
                                        requestFrame: frame, responseFrame: raw)
            }
            return (frame, responseFrames.joined(separator: "\n"), responseApdu)
        } catch let e as ApduExchangeError {
            throw ApduExchangeError(message: e.message,
                                    requestFrame: e.requestFrame.isEmpty ? frame : e.requestFrame,
                                    responseFrame: e.responseFrame, responseApdu: e.responseApdu)
        } catch {
            throw ApduExchangeError(message: error.localizedDescription, requestFrame: frame)
        }
    }

    private func transactCollectResponseFrames(_ frame: String) throws -> [String] {
        var responseFrames: [String] = []
        var response = try transport.transact(frame)
        while true {
            let items = Dl698.search698Frame(response)
            guard Dl698.is698Frame(items) else {
                responseFrames.append(response)
                return responseFrames
            }
            let appdata = Dl698.getApplayerDataList(response)
            let frameFlag = Dl698.getFrameSeparationFlag(items)
            if frameFlag != 1 {
                responseFrames.append(response)
                return responseFrames
            }
            if appdata.count == 2 && appdata[1] == "80" {
                throw ApduExchangeError(message: "meter returned a link-layer confirmation without APDU; raw response: \(String(Hex.fmt(response).prefix(240)))",
                                        requestFrame: frame, responseFrame: response)
            }
            guard appdata.count >= 2 else {
                responseFrames.append(response)
                return responseFrames
            }
            let frameNo = Int(appdata[0], radix: 16) ?? 0
            let frameType = appdata[1]
            if frameType == "00" || frameType == "C0" {
                responseFrames.append(response)
                let confirm = Dl698.makeConfirmMsg(currentSaCmd(), config.currentAddress, frameNo, nFe: config.nFe)
                response = try transport.transact(confirm)
                continue
            }
            if frameType == "40" {
                responseFrames.append(response)
                return responseFrames
            }
            throw ApduExchangeError(message: "unsupported 698 segmented response marker 0x\(frameType); raw response: \(String(Hex.fmt(response).prefix(240)))",
                                    requestFrame: frame, responseFrame: response)
        }
    }

    private func makeFrame(_ apdu: String) throws -> String {
        let addr = makeLinkAddress()
        let overhead = 4 + addr.saCmd.count / 2 + Hex.clean(config.currentAddress).count / 2 + 3 + 3
        let apduHex = Hex.clean(apdu)
        guard overhead + apduHex.count / 2 <= config.frameMaxSize else {
            throw err("APDU exceeds configured frame_max_size")
        }
        let caHex = Hex.h2(addr.ca & 0xFF) + Hex.h2((addr.ca >> 8) & 0xFF)
        return Dl698.addLinkLayer("43", addr.saCmd, addr.saText, caHex, apduHex, nFe: config.nFe)
    }

    private func currentSaCmd() -> String { makeLinkAddress().saCmd }

    private func makeLinkAddress() -> Dl698.LinkAddress {
        Dl698.LinkAddress(saText: config.currentAddress,
                          ca: Int(config.clientAddress, radix: 16) ?? 0xA0,
                          logicalAddr: config.logicalAddr,
                          addrType: config.addrType)
    }

    private func connectRequestApdu(_ initRes: JmjClient.Result) throws -> String {
        let c = Self.DEFAULT_CONNECT_CONSULT
        guard config.connectType == 2 else { throw err("only symmetric security management link is implemented for this tool") }
        guard config.encryptType == 0 else { throw err("only management encrypt type is implemented for this tool") }
        var apdu = "0200" + (c["protocolNo"] ?? "") + (c["protocolConformance"] ?? "") + (c["functionConformance"] ?? "")
        apdu += Hex.h4(Int(c["maxSizeOfTransmitBuf"] ?? "0") ?? 0)
        apdu += Hex.h4(Int(c["maxSizeOfReceiveBuf"] ?? "0") ?? 0)
        apdu += Hex.h2(Int(c["maxSizeOfWindow"] ?? "0") ?? 0)
        apdu += Hex.h4(Int(c["maxSizeOfApdu"] ?? "0") ?? 0)
        apdu += Hex.h8(UInt64(c["nTimeOut"] ?? "0") ?? 0)
        return apdu + Hex.h2(config.connectType) + "20" + Hex.clean(initRes["OutSessionInit"] ?? "") +
               "04" + Hex.clean(initRes["OutSign"] ?? "") + "00"
    }

    private func parseConnectResponse(_ apdu: String) throws -> (String, String) {
        let items = Hex.clean(apdu).chunked(2)
        guard items.count > 71 else { throw err("connect response too short") }
        let result = items[71]
        guard result == "00" else { throw err(Self.connectResultText(result)) }
        var offset = 72
        guard items[offset] == "01" else { throw err("connect response missing session data") }
        offset += 1
        let sessionLen = Int(items[offset], radix: 16) ?? 0; offset += 1
        guard offset + sessionLen <= items.count else { throw err("connect response session data truncated") }
        let sessionData = items[offset..<(offset + sessionLen)].joined(); offset += sessionLen
        guard offset < items.count else { throw err("connect response missing sign length") }
        let signLen = Int(items[offset], radix: 16) ?? 0; offset += 1
        guard offset + signLen <= items.count else { throw err("connect response sign truncated") }
        let sign = items[offset..<(offset + signLen)].joined()
        return (sessionData, sign)
    }

    private func parseGetResponseValue(_ apdu: String, _ expectedOad: String) throws -> String {
        let items = Hex.clean(apdu).chunked(2)
        guard items.count >= 9, items[0] == "85", items[1] == "01" else { throw err("not a GetResponseNormal APDU") }
        let oad = items[3..<7].joined()
        guard oad == Hex.clean(expectedOad) else { throw err("response OAD mismatch: expected \(expectedOad), got \(oad)") }
        guard items[7] == "01" else { throw err(Self.darText(Int(items[8], radix: 16) ?? 0)) }
        return try Axdr.takeData(items, 8).value
    }

    private func parseGetResponseList(_ apdu: String, _ expectedOads: [String]) throws -> [String: String] {
        let items = Hex.clean(apdu).chunked(2)
        guard items.count >= 4, items[0] == "85", items[1] == "02" else { throw err("not a GetResponseNormalList APDU") }
        let count = Int(items[3], radix: 16) ?? 0
        var offset = 4
        var values: [String: String] = [:]
        for _ in 0..<count {
            guard offset + 5 <= items.count else { throw err("GetResponseNormalList truncated") }
            let oad = items[offset..<(offset + 4)].joined(); offset += 4
            let choice = items[offset]; offset += 1
            if choice == "01" {
                let v = try Axdr.takeData(items, offset)
                values[oad] = v.value
                offset = v.offset
            } else {
                let dar = Int(items[offset], radix: 16) ?? 0; offset += 1
                throw err("read \(oad) failed: \(Self.darText(dar))")
            }
        }
        let missing = expectedOads.filter { !values.containsKey(Hex.clean($0)) }
        guard missing.isEmpty else { throw err("ESAM response missing OAD: \(missing.joined(separator: ","))") }
        return values
    }

    private func parseSetResponse(_ apdu: String, _ expectedOad: String) throws -> String {
        let items = Hex.clean(apdu).chunked(2)
        guard items.count >= 8, items[0] == "86", items[1] == "01" else { throw err("not a SetResponseNormal APDU") }
        let oad = items[3..<7].joined()
        guard oad == Hex.clean(expectedOad) else { throw err("response OAD mismatch: expected \(expectedOad), got \(oad)") }
        return Self.darText(Int(items[7], radix: 16) ?? 0)
    }

    private func parseActionResponse(_ apdu: String, _ expectedOmd: String) throws -> String {
        let items = Hex.clean(apdu).chunked(2)
        guard items.count >= 8, items[0] == "87", items[1] == "01" else { throw err("not an ActionResponseNormal APDU") }
        let omd = items[3..<7].joined()
        guard omd == Hex.clean(expectedOmd) else { throw err("response OMD mismatch: expected \(expectedOmd), got \(omd)") }
        return Self.darText(Int(items[7], radix: 16) ?? 0)
    }

    private func reqFramesOf(_ error: Error) -> String {
        if let e = error as? ApduExchangeError { return e.requestFrame }
        return lastReqFrames.joined(separator: "\n")
    }

    private func exchangeFailure(_ step: String, _ error: Error, _ requestApdu: String) -> StepResult {
        if let e = error as? ApduExchangeError {
            return StepResult(step: step, success: false, message: e.message,
                              requestApdu: requestApdu, requestFrame: e.requestFrame,
                              responseFrame: e.responseFrame, responseApdu: e.responseApdu)
        }
        return StepResult(step: step, success: false, message: error.localizedDescription,
                          requestApdu: requestApdu)
    }

    @discardableResult
    func runSteps(_ keys: [String], targets: TargetValues) -> [StepResult] {
        var results: [StepResult] = []
        for key in keys {
            let res: StepResult
            switch key {
            case "configureLink": res = configureLink()
            case "openLink": res = openLink()
            case "readAddress": res = readAddress()
            case "readEsamInfo": res = readEsamInfo()
            case "connectManage": res = connectManage()
            case "readOriginalValues": res = readOriginalValues()
            case "writeMeterNo": res = writeMeterNo(targets.meterNo)
            case "writeAssetCode": res = writeAssetCode(targets.assetCode)
            case "writeCommAddress": res = writeCommAddress(targets.commAddress)
            case "verifyReads": res = verifyReads(targets)
            default: continue
            }
            results.append(res)
            if !res.success { break }
        }
        return results
    }

    /// 自动识别波特率（仅回填参数，不改动流程状态）
    func autoDetectBaudrate(_ candidates: [Int]) -> Int? {
        let original = transport.serialParams
        for baud in candidates {
            transport.serialParams = BleTransport.SerialParams(
                baudrate: baud, dataBits: original.dataBits, stopBits: original.stopBits,
                parity: original.parity, timeoutMs: 1200, retries: 1)
            onEvent("尝试波特率: \(baud)")
            do {
                let frame = Dl698.makeReadAddressBroadcast(config.logicalAddr)
                let resp = try transport.transact(frame)
                if !Dl698.getApduText(resp).isEmpty {
                    transport.serialParams = BleTransport.SerialParams(
                        baudrate: baud, dataBits: original.dataBits, stopBits: original.stopBits,
                        parity: original.parity, timeoutMs: original.timeoutMs, retries: original.retries)
                    onEvent("已识别波特率: \(baud)")
                    return baud
                }
            } catch { }
        }
        transport.serialParams = original
        return nil
    }
}

private extension Dictionary where Key == String, Value == String {
    func containsKey(_ key: String) -> Bool { index(forKey: key) != nil }
}

private extension String {
    func paddingLeft(toLength: Int, with: Character) -> String {
        if count >= toLength { return self }
        return String(repeating: with, count: toLength - count) + self
    }
}
