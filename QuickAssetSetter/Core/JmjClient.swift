import Foundation
import CoreFoundation
import Network

/// JMJ 加密机 TCP 管道协议客户端（DNB_YYLJ / DNB_YZYYLJ / DNB_RWSJ2 / DNB_YZRWSJ / DNB_SZESAM）
final class JmjClient {
    struct Result {
        let success: Bool
        let values: [String: String]
        let err: String
        subscript(key: String) -> String? { values[key] }
        init(success: Bool, values: [String: String] = [:], err: String = "") {
            self.success = success; self.values = values; self.err = err
        }
    }

    var host: String
    var port: UInt16
    var timeoutMs: Int

    init(host: String = "183.129.139.220", port: Int = 9009, timeoutMs: Int = 10000) {
        self.host = host
        self.port = UInt16(clamping: port)
        self.timeoutMs = timeoutMs
    }

    private var gbkEncoding: String.Encoding {
        // kCFStringEncodingGB_18030_2000 = 95 (0x5F)，兼容 GBK，避免依赖枚举名跨 Xcode 版本差异
        let cf = CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(95))
        return String.Encoding(rawValue: cf)
    }

    private func callJmj(_ command: String, _ fields: [Any]) -> Result {
        var request = command
        for f in fields { request += "|\(f)" }
        request += "|\r\n"
        let data = request.data(using: gbkEncoding) ?? request.data(using: .utf8)!
        let sem = DispatchSemaphore(value: 0)
        let conn = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
        var received = Data()
        var finished = false
        var finalResult = Result(success: false, err: "加密机接收超时")
        let timeout = DispatchTime.now() + .milliseconds(timeoutMs)
        let queue = DispatchQueue.global(qos: .userInitiated)

        func finish(_ res: Result) {
            guard !finished else { return }
            finished = true
            finalResult = res
            conn.cancel()
            sem.signal()
        }
        func receiveMore() {
            conn.receive(minimumIncompleteLength: 1, maximumLength: 4096) { content, _, _, err in
                if let c = content { received.append(c) }
                let text = String(data: received, encoding: self.gbkEncoding) ?? String(data: received, encoding: .utf8) ?? ""
                if text.contains("\n") || text.contains("-Right|") || text.contains("-Error|") || text.contains("-Err|") {
                    finish(self.parseJmjResponse(command, text))
                } else if let err = err {
                    finish(Result(success: false, err: "加密机通信错误: \(err)"))
                } else {
                    receiveMore()
                }
            }
        }

        conn.stateUpdateHandler = { state in
            switch state {
            case .ready:
                conn.send(content: data, completion: .contentProcessed { err in
                    if let err = err { finish(Result(success: false, err: "加密机发送失败: \(err)")) }
                    else { receiveMore() }
                })
            case .failed(let err):
                finish(Result(success: false, err: "无法连接加密机服务 \(self.host):\(self.port) (\(err))"))
            default: break
            }
        }
        conn.start(queue: queue)
        _ = sem.wait(timeout: timeout)
        if !finished { finish(Result(success: false, err: "加密机接收超时: \(host):\(port)")) }
        return finalResult
    }

    private func parseJmjResponse(_ command: String, _ text: String) -> Result {
        var clean = text.replacingOccurrences(of: "\r", with: "").replacingOccurrences(of: "\n", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let marker = "\(command)-"
        if let pos = clean.range(of: marker) { clean = String(clean[pos.lowerBound...]) }
        let parts = clean.isEmpty ? [] : clean.components(separatedBy: "|")
        let status = parts.first ?? ""
        if status == "\(command)-Right" {
            var vals: [String: String] = [:]
            for (i, v) in parts.dropFirst().enumerated() { vals["\(i)"] = v }
            return Result(success: true, values: vals)
        }
        if status.hasPrefix(marker) {
            return Result(success: false, err: parts.dropFirst().joined(separator: "|").isEmpty ? status : parts.dropFirst().joined(separator: "|"))
        }
        return Result(success: false, err: "加密机返回非预期响应: \(clean.prefix(120))")
    }

    private func tesamId(_ session: [String: String]) -> String {
        if Int(session["KeyState"] ?? "0") == 1 {
            let m = session["MeterNo"] ?? ""
            return String(repeating: "0", count: max(0, 16 - m.count)) + m
        }
        return session["EsamSerialNo"] ?? ""
    }

    private func sidDataMac(_ parts: Result, _ dataKey: String) -> Result {
        guard parts.success else { return parts }
        let v = parts.values
        guard v.count >= 3 else { return Result(success: false, err: "JMJ 任务数据响应字段不足") }
        return Result(success: true, values: [
            "Success": "True", "OutSID": v["0"] ?? "", "OutAttachData": v["1"] ?? "",
            dataKey: v["2"] ?? "", "OutMAC": v["3"] ?? ""
        ])
    }

    func initSession(_ session: [String: String]) -> Result {
        let parts = callJmj("DNB_YYLJ", [Int(session["KeyState"] ?? "0") ?? 0, tesamId(session), session["ASCTR"] ?? ""])
        guard parts.success else { return parts }
        let v = parts.values
        guard v.count >= 3 else { return Result(success: false, err: "JMJ 初始化应用链接响应字段不足") }
        return Result(success: true, values: ["OutRandHost": v["0"] ?? "", "OutSessionInit": v["1"] ?? "", "OutSign": v["2"] ?? ""])
    }

    func verifySession(_ sessionData: String, _ sign: String, _ session: [String: String]) -> Result {
        let parts = callJmj("DNB_YZYYLJ", [
            Int(session["KeyState"] ?? "0") ?? 0, tesamId(session),
            session["OutRandHost"] ?? "", sessionData, sign
        ])
        guard parts.success else { return parts }
        return Result(success: true, values: ["OutSessionKey": parts.values["0"] ?? ""])
    }

    func getSessionData(_ taskType: Int, _ taskData: String, _ session: [String: String], _ operateMode: Int) -> Result {
        let parts = callJmj("DNB_RWSJ2", [
            operateMode, session["EsamSerialNo"] ?? "", session["OutSessionKey"] ?? "", taskType, taskData
        ])
        return sidDataMac(parts, "OutData")
    }

    func verifyMeterData(_ taskData: String, _ mac: String, _ session: [String: String], _ operateMode: Int) -> Result {
        let parts = callJmj("DNB_YZRWSJ", [
            Int(session["KeyState"] ?? "0") ?? 0, operateMode, session["EsamSerialNo"] ?? "",
            session["OutSessionKey"] ?? "", taskData, mac
        ])
        guard parts.success else { return parts }
        return Result(success: true, values: ["OutData": parts.values["0"] ?? ""])
    }

    func setEsamData(_ data: String, _ session: [String: String], _ operateMode: Int) -> Result {
        let m = session["MeterNo"] ?? ""
        let meterNum = String(repeating: "0", count: max(0, 16 - m.count)) + m
        let parts = callJmj("DNB_SZESAM", [
            Int(session["KeyState"] ?? "0") ?? 0, operateMode, session["EsamSerialNo"] ?? "",
            session["OutSessionKey"] ?? "", meterNum.suffix(16), session["OutRandHost"] ?? "", data
        ])
        return sidDataMac(parts, "OutData")
    }
}
