import Foundation

// MARK: - Hex
enum Hex {
    static func clean(_ value: String) -> String {
        let s = value.uppercased().filter { $0.isHexDigit }
        precondition(s.count % 2 == 0, "hex string has odd length")
        return s
    }
    static func bytes(_ value: String) -> [UInt8] {
        let s = clean(value)
        var out: [UInt8] = []
        var idx = s.startIndex
        while idx < s.endIndex {
            let next = s.index(idx, offsetBy: 2)
            out.append(UInt8(s[idx..<next], radix: 16) ?? 0)
            idx = next
        }
        return out
    }
    static func text(_ bytes: [UInt8]) -> String {
        bytes.map { String(format: "%02X", $0) }.joined()
    }
    static func fmt(_ value: String) -> String {
        let s = clean(value)
        return stride(from: 0, to: s.count, by: 2).map { i in
            String(s[s.index(s.startIndex, offsetBy: i)..<s.index(s.startIndex, offsetBy: i + 2)])
        }.joined(separator: " ")
    }
    static func reverseBytes(_ value: String) -> String {
        let s = clean(value)
        return stride(from: 0, to: s.count, by: 2).reversed().map { i in
            String(s[s.index(s.startIndex, offsetBy: i)..<s.index(s.startIndex, offsetBy: i + 2)])
        }.joined()
    }
    static func h2(_ v: Int) -> String { String(format: "%02X", v & 0xFF) }
    static func h4(_ v: Int) -> String { String(format: "%04X", v & 0xFFFF) }
    static func h8(_ v: UInt64) -> String { String(format: "%08X", v) }
    static func zfillNumeric(_ value: String?, width: Int, field: String) throws -> String {
        let raw = (value ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: .whitespacesAndNewlines).joined()
        guard !raw.isEmpty, raw.allSatisfy({ $0.isASCII && $0.isNumber }) else {
            throw NSError(domain: "Hex", code: 1, userInfo: [NSLocalizedDescriptionKey: "\(field) must contain decimal digits only"])
        }
        guard raw.count <= width else {
            throw NSError(domain: "Hex", code: 2, userInfo: [NSLocalizedDescriptionKey: "\(field) must be at most \(width) digits"])
        }
        return String(repeating: "0", count: width - raw.count) + raw
    }
}

// MARK: - AXDR
enum Axdr {
    static let DATA_PLAIN = 0
    static let DATA_ENCRYPT = 1
    static let DATA_DAR = 2
    static let VERIFY_SID_MAC = 0
    static let VERIFY_RN = 1
    static let VERIFY_RN_MAC = 2
    static let VERIFY_SID = 3

    struct Value { let typeTag: String; let value: String; let offset: Int }

    static func makeAxdrLen(_ length: Int) throws -> String {
        guard length >= 0 else { throw NSError(domain: "Axdr", code: 1, userInfo: [NSLocalizedDescriptionKey: "AXDR length cannot be negative"]) }
        if length < 128 { return Hex.h2(length) }
        if length < 256 { return "81" + Hex.h2(length) }
        if length < 65536 { return "82" + Hex.h4(length) }
        throw NSError(domain: "Axdr", code: 2, userInfo: [NSLocalizedDescriptionKey: "AXDR length too large"])
    }
    static func readAxdrLen(_ items: [String], _ offset: Int) throws -> (Int, Int) {
        let first = Int(items[offset], radix: 16) ?? 0
        var off = offset + 1
        if first & 0x80 == 0 { return (first, off) }
        let count = first & 0x7F
        guard count == 1 || count == 2 else { throw NSError(domain: "Axdr", code: 3, userInfo: [NSLocalizedDescriptionKey: "unsupported AXDR length-of-length: \(count)"]) }
        var raw = ""
        for i in 0..<count { raw += items[off + i] }
        off += count
        return (Int(raw, radix: 16) ?? 0, off)
    }
    static func makeOctetData(_ octetText: String) throws -> String {
        let text = Hex.clean(octetText)
        return try makeAxdrLen(text.count / 2) + text
    }
    static func makeOctetString(_ octetText: String, withType: Bool = true) throws -> String {
        let body = try makeOctetData(octetText)
        return (withType ? "09" : "") + body
    }
    static func makeVisibleString(_ text: String, size: Int = 0, withType: Bool = true, padLeft: Bool = false) throws -> String {
        var raw = text.unicodeScalars.map { Hex.h2(Int($0.value)) }.joined()
        let charLen = raw.count / 2
        if size > 0 && charLen > size {
            throw NSError(domain: "Axdr", code: 4, userInfo: [NSLocalizedDescriptionKey: "visible-string exceeds fixed size \(size)"])
        }
        if size > 0 {
            let padding = String(repeating: "00", count: size - charLen)
            raw = padLeft ? padding + raw : raw + padding
        }
        let body = try makeAxdrLen(raw.count / 2) + raw
        return (withType ? "0A" : "") + body
    }
    static func makeStruct(_ items: [String], withType: Bool = true) throws -> String {
        let body = try makeAxdrLen(items.count) + items.map { Hex.clean($0) }.joined()
        return (withType ? "02" : "") + body
    }
    static func makeSid(_ sid: String, _ attach: String, withType: Bool = true) throws -> String {
        let attachData = try makeOctetData(attach)
        return (withType ? "5D" : "") + Hex.clean(sid) + attachData
    }
    static func makeSidMac(_ sid: String, _ attach: String, _ mac: String, withType: Bool = true) throws -> String {
        let attachData = try makeOctetData(attach)
        let macData = try makeOctetData(mac)
        return (withType ? "5E" : "") + Hex.clean(sid) + attachData + macData
    }
    static func getRequestNormal(_ oad: String, timetag: String = "00", piid: Int = 0) -> String {
        return "0501" + Hex.h2(piid) + Hex.clean(oad) + Hex.clean(timetag)
    }
    static func getRequestNormalList(_ oads: [String], timetag: String = "00", piid: Int = 0) -> String {
        return "0502" + Hex.h2(piid) + Hex.h2(oads.count) + oads.map { Hex.clean($0) }.joined() + Hex.clean(timetag)
    }
    static func setRequestNormal(_ oad: String, _ data: String, timetag: String = "00", piid: Int = 0) -> String {
        return "0601" + Hex.h2(piid) + Hex.clean(oad) + Hex.clean(data) + Hex.clean(timetag)
    }
    static func actionRequest(_ omd: String, _ data: String, timetag: String = "00", piid: Int = 0) -> String {
        return "0701" + Hex.h2(piid) + Hex.clean(omd) + Hex.clean(data) + Hex.clean(timetag)
    }
    static func securityRequest(_ datatype: Int, _ data: String, _ verifyType: Int, _ verify: String) throws -> String {
        let dataField = try makeOctetData(data)
        return "10" + Hex.h2(datatype) + dataField + Hex.h2(verifyType) + Hex.clean(verify)
    }
    static func takeOctetString(_ items: [String], _ offset: Int) throws -> (String, Int) {
        let (length, off) = try readAxdrLen(items, offset)
        return (items[off..<(off + length)].joined(), off + length)
    }
    static func takeVisibleString(_ items: [String], _ offset: Int) throws -> (String, Int) {
        let (length, off) = try readAxdrLen(items, offset)
        let raw = Array(items[off..<(off + length)])
        var start = 0, end = raw.count
        while start < end && raw[start] == "00" { start += 1 }
        while end > start && raw[end - 1] == "00" { end -= 1 }
        var text = ""
        for i in start..<end where raw[i] != "00" {
            text.append(Character(UnicodeScalar(Int(raw[i], radix: 16) ?? 0) ?? UnicodeScalar(32)!))
        }
        return (text, off + length)
    }
    static func takeData(_ items: [String], _ offset: Int) throws -> Value {
        let tag = items[offset]
        var off = offset + 1
        let value: String
        switch tag {
        case "09", "57": let r = try takeOctetString(items, off); value = r.0; off = r.1
        case "0A": let r = try takeVisibleString(items, off); value = r.0; off = r.1
        case "11": value = String(Int(items[off], radix: 16) ?? 0); off += 1
        case "12": value = String(Int(items[off..<(off + 2)].joined(), radix: 16) ?? 0); off += 2
        case "05", "06": value = String(Int(items[off..<(off + 4)].joined(), radix: 16) ?? 0); off += 4
        case "00": value = "NULL"
        default: throw NSError(domain: "Axdr", code: 5, userInfo: [NSLocalizedDescriptionKey: "unsupported AXDR data type: \(tag)"])
        }
        return Value(typeTag: tag, value: value, offset: off)
    }
}

// MARK: - DL/T 698 Link Layer
enum Dl698 {
    static let POINT_TO_POINT_ADDR = 0

    struct LinkAddress {
        var saText: String = "111111111111"
        var ca: Int = 0
        var logicalAddr: Int = 0
        var addrType: Int = POINT_TO_POINT_ADDR
        var saCmd: String {
            let addrLen = Hex.clean(saText).count / 2
            guard addrLen > 0 else { return "" }
            let encodedLen = addrLen - 1
            if logicalAddr < 2 {
                return Hex.h2(((addrType & 3) << 6) | ((logicalAddr & 3) << 4) | encodedLen)
            }
            return Hex.h2(((addrType & 3) << 6) | 32 | (encodedLen + 1)) + Hex.h2(logicalAddr)
        }
    }

    static func fcs16(_ data: [UInt8]) -> Int {
        var fcs = 0xFFFF
        for b in data {
            fcs ^= Int(b)
            for _ in 0..<8 {
                fcs = (fcs & 1) != 0 ? ((fcs >> 1) ^ 0x8408) : (fcs >> 1)
                fcs &= 0xFFFF
            }
        }
        return fcs ^ 0xFFFF
    }
    private static func fcsLeHex(_ items: [String]) -> String {
        let fcs = fcs16(Hex.bytes(items.joined()))
        return Hex.h2(fcs & 0xFF) + Hex.h2((fcs >> 8) & 0xFF)
    }
    static func addLinkLayer(_ ctrl: String, _ saCmd: String, _ saText: String, _ ca: String, _ apdu: String, nFe: Int = 4) -> String {
        let c = Hex.clean(ctrl), cmd = Hex.clean(saCmd), saRev = Hex.reverseBytes(saText)
        let caHex = Hex.clean(ca), apduHex = Hex.clean(apdu)
        let fullLen = 3 + cmd.count / 2 + 3 + saRev.count / 2 + apduHex.count / 2 + 2
        let header = "68" + Hex.h2(fullLen & 0xFF) + Hex.h2((fullLen >> 8) & 0xFF) + c + cmd + saRev + caHex
        let hcs = fcsLeHex(Hex.clean(header).chunked(2))
        let withoutFcs = header + hcs + apduHex
        let fcs = fcsLeHex(Hex.clean(withoutFcs).chunked(2))
        return String(repeating: "FE", count: nFe) + withoutFcs + fcs + "16"
    }
    static func search698Frame(_ data: String) -> [String] {
        let items = Hex.clean(data).chunked(2)
        if items.count < 6 { return [] }
        for offset in 0..<(items.count - 5) where items[offset] == "68" {
            let msgLen: Int = (Int(items[offset + 2], radix: 16) ?? 0) + (Int(items[offset + 1], radix: 16) ?? 0) * 256
            let end: Int = offset + msgLen + 1
            if end < items.count && items[end] == "16" { return Array(items[offset...end]) }
        }
        return []
    }
    static func is698Frame(_ items: [String]) -> Bool {
        guard items.count >= 11 else { return false }
        let msgLen = (Int(items[2], radix: 16) ?? 0) + (Int(items[1], radix: 16) ?? 0) * 256
        return items[0] == "68" && items.last == "16" && msgLen == items.count - 2
    }
    static func getFrameSeparationFlag(_ items: [String]) -> Int { ((Int(items[3], radix: 16) ?? 0) >> 5) & 1 }
    static func getScFlag(_ items: [String]) -> Int { ((Int(items[3], radix: 16) ?? 0) >> 3) & 1 }
    static func getApplayerDataList(_ data: String) -> [String] {
        let items = search698Frame(data)
        guard is698Frame(items) else { return [] }
        let saLen = ((Int(items[4], radix: 16) ?? 0) & 0x0F) + 1
        let start = 5 + saLen + 3
        guard start <= items.count - 3 else { return [] }
        var apdu = Array(items[start..<(items.count - 3)])
        if getScFlag(items) == 1 { apdu = apdu.map { Hex.h2((Int($0, radix: 16) ?? 0) - 51) } }
        return apdu
    }
    static func getApduList(_ data: String) -> [String] {
        let items = search698Frame(data)
        guard is698Frame(items) else { return [] }
        let saLen = ((Int(items[4], radix: 16) ?? 0) & 0x0F) + 1
        var start = 5 + saLen + 3
        if getFrameSeparationFlag(items) == 1 { start += 2 }
        guard start <= items.count - 3 else { return [] }
        var apdu = Array(items[start..<(items.count - 3)])
        if getScFlag(items) == 1 { apdu = apdu.map { Hex.h2((Int($0, radix: 16) ?? 0) - 51) } }
        return apdu
    }
    static func getApduText(_ data: String) -> String { getApduList(data).joined() }
    static func makeConfirmMsg(_ saCmd: String, _ saText: String, _ frameNo: Int, nFe: Int) -> String {
        return addLinkLayer("63", saCmd, saText, "00" + Hex.h2(frameNo) + "80", "", nFe: nFe)
    }
    static func makeReadAddressBroadcast(_ logicalAddr: Int) -> String {
        return logicalAddr == 0
            ? "FE FE FE FE 68 17 00 43 45 AA AA AA AA AA AA 10 DA 5F 05 01 00 40 01 02 00 00 ED 03 16"
            : "FE FE FE FE 68 17 00 43 55 AA AA AA AA AA AA 10 A2 04 05 01 00 40 01 02 00 00 ED 03 16"
    }
}

extension Array {
    func chunked(_ size: Int) -> [[Element]] {
        guard size > 0 else { return [] }
        var out: [[Element]] = []
        var i = 0
        while i < count {
            out.append(Array(self[i..<Swift.min(i + size, count)]))
            i += size
        }
        return out
    }
}

extension String {
    func chunked(_ size: Int) -> [String] {
        guard size > 0 else { return [] }
        var out: [String] = []
        var i = startIndex
        while i < endIndex {
            let next = index(i, offsetBy: size, limitedBy: endIndex) ?? endIndex
            out.append(String(self[i..<next]))
            i = next
        }
        return out
    }
}
