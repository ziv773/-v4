import Foundation
import zlib

/// 按地区归档 Excel 台账（与 PC 版 record_store.py / Android LedgerWriter.kt 表头与列结构一致）
/// 纯 Foundation + zlib 实现，无第三方依赖
enum LedgerWriter {
    struct Record {
        var region: String
        var spareMeterNo: String
        var spareCommAddress: String
        var spareAssetCode: String
        var newMeterNo: String
        var newCommAddress: String
        var newAssetCode: String
        var changedDate: String = {
            let f = DateFormatter()
            f.dateFormat = "yyyy-MM-dd"
            f.locale = Locale(identifier: "zh_CN")
            return f.string(from: Date())
        }()
    }

    struct SavedInfo {
        var fileURL: URL
        var seqNo: Int
        var rowIndex: Int
    }

    static let defaultRegions = ["河南表", "山东表", "山西表", "湖南表"]

    static func normalizeRegion(_ region: String) throws -> String {
        var stem = region.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if stem.hasSuffix(".xlsx") { stem = String(stem.dropLast(5)) }
        guard !stem.isEmpty else { throw NSError(domain: "Ledger", code: 1,
            userInfo: [NSLocalizedDescriptionKey: "请先选择或输入替换地区/台账名称"]) }
        let illegal = CharacterSet(charactersIn: "<>:\"/\\|?*")
        guard !stem.contains(".."), stem.rangeOfCharacter(from: illegal) == nil else {
            throw NSError(domain: "Ledger", code: 2,
                userInfo: [NSLocalizedDescriptionKey: "台账名称包含非法字符: \(region)"])
        }
        return stem
    }

    static func resolvePath(_ region: String, outputDir: URL) throws -> URL {
        try outputDir.appendingPathComponent(normalizeRegion(region) + ".xlsx")
    }

    static func listRegions(_ outputDir: URL) -> [String] {
        try? FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)
        var set: [String] = defaultRegions
        if let files = try? FileManager.default.contentsOfDirectory(at: outputDir, includingPropertiesForKeys: nil) {
            for url in files where url.pathExtension.lowercased() == "xlsx" && !url.lastPathComponent.hasPrefix("~$") {
                let stem = url.deletingPathExtension().lastPathComponent
                if !set.contains(stem) { set.append(stem) }
            }
        }
        return set.sorted()
    }

    @discardableResult
    static func createRegionWorkbook(_ region: String, outputDir: URL) throws -> (URL, Bool) {
        let url = try resolvePath(region, outputDir: outputDir)
        if FileManager.default.fileExists(atPath: url.path) { return (url, false) }
        try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)
        try buildXlsx([]).write(to: url)
        return (url, true)
    }

    // MARK: - OOXML

    private static func escapeXml(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }

    private static func unescapeXml(_ s: String) -> String {
        s.replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&apos;", with: "'")
    }

    private static func colLetter(_ index: Int) -> String {
        var n = index
        var out = ""
        while n > 0 {
            n -= 1
            let ch = Character(UnicodeScalar(65 + (n % 26))!)
            out = String(ch) + out
            n /= 26
        }
        return out
    }

    private static func cell(_ ref: String, _ value: String, _ style: Int = 1) -> String {
        "<c r=\"\(ref)\" s=\"\(style)\" t=\"inlineStr\"><is><t xml:space=\"preserve\">\(escapeXml(value))</t></is></c>"
    }

    private static func buildXlsx(_ records: [Record]) -> Data {
        var rows = ""
        rows += "<row r=\"1\" ht=\"22\" customHeight=\"1\">"
        rows += cell("A1", "", 0) + cell("B1", "备表", 0) + cell("E1", "修改表", 0) + cell("H1", "", 0)
        rows += "</row>"
        let subheaders = ["序号", "表号", "通讯地址", "资产管理码", "表号", "通讯地址", "资产管理码", "改表日期"]
        rows += "<row r=\"2\" ht=\"22\" customHeight=\"1\">"
        for (i, h) in subheaders.enumerated() { rows += cell("\(colLetter(i + 1))2", h, 0) }
        rows += "</row>"
        for (idx, r) in records.enumerated() {
            let rowNo = idx + 3
            let vals = [String(idx + 1), r.spareMeterNo, r.spareCommAddress, r.spareAssetCode,
                        r.newMeterNo, r.newCommAddress, r.newAssetCode, r.changedDate]
            rows += "<row r=\"\(rowNo)\" ht=\"20\" customHeight=\"1\">"
            for (i, v) in vals.enumerated() { rows += cell("\(colLetter(i + 1))\(rowNo)", v, 1) }
            rows += "</row>"
        }
        let widths = [8, 18, 18, 28, 18, 18, 28, 14]
        let colXml = widths.enumerated().map { "<col min=\($0.offset + 1) max=\($0.offset + 1) width=\($0.element) customWidth=\"1\"/>" }.joined()
        let sheet = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
        <sheetViews><sheetView workbookViewId="0"/></sheetViews>
        <sheetFormatPr defaultRowHeight="20"/>
        <cols>\(colXml)</cols>
        <sheetData>\(rows)</sheetData>
        <mergeCells count="2"><mergeCell ref="B1:D1"/><mergeCell ref="E1:G1"/></mergeCells>
        </worksheet>
        """
        let contentTypes = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
        <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
        <Default Extension="xml" ContentType="application/xml"/>
        <Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/>
        <Override PartName="/xl/worksheets/sheet1.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/>
        <Override PartName="/xl/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml"/>
        </Types>
        """
        let rootRels = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
        <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/>
        </Relationships>
        """
        let workbook = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">
        <sheets><sheet name="维护记录" sheetId="1" r:id="rId1"/></sheets>
        </workbook>
        """
        let wbRels = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
        <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet1.xml"/>
        <Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/>
        </Relationships>
        """
        let styles = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
        <fonts count="2"><font><sz val="11"/><name val="Microsoft YaHei"/></font><font><b/><sz val="11"/><name val="Microsoft YaHei"/></font></fonts>
        <fills count="3"><fill><patternFill patternType="none"/></fill><fill><patternFill patternType="gray125"/></fill><fill><patternFill patternType="solid"><fgColor rgb="FFEDF2F8"/><bgColor indexed="64"/></patternFill></fill></fills>
        <borders count="2"><border><left/><right/><top/><bottom/><diagonal/></border><border><left style="thin"><color rgb="FFD0D7DE"/></left><right style="thin"><color rgb="FFD0D7DE"/></right><top style="thin"><color rgb="FFD0D7DE"/></top><bottom style="thin"><color rgb="FFD0D7DE"/></bottom><diagonal/></border></borders>
        <cellStyleXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellStyleXfs>
        <numFmts count="1"><numFmt numFmtId="164" formatCode="@"/></numFmts>
        <cellXfs count="2">
        <xf numFmtId="164" fontId="1" fillId="2" borderId="1" xfId="0" applyNumberFormat="1" applyFont="1" applyFill="1" applyBorder="1" applyAlignment="1"><alignment horizontal="center" vertical="center"/></xf>
        <xf numFmtId="164" fontId="0" fillId="0" borderId="1" xfId="0" applyNumberFormat="1" applyBorder="1" applyAlignment="1"><alignment horizontal="center" vertical="center"/></xf>
        </cellXfs>
        </styleSheet>
        """
        let entries: [(String, String)] = [
            ("[Content_Types].xml", contentTypes),
            ("_rels/.rels", rootRels),
            ("xl/workbook.xml", workbook),
            ("xl/_rels/workbook.xml.rels", wbRels),
            ("xl/styles.xml", styles),
            ("xl/worksheets/sheet1.xml", sheet)
        ]
        return buildZip(entries.map { ($0, Data($1.utf8)) })
    }

    // MARK: - 最小 ZIP 写入（Store 模式，合法 OOXML 包）

    private static func crc32Of(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFFFFFF
        for b in data {
            crc ^= UInt32(b)
            for _ in 0..<8 {
                crc = (crc >> 1) ^ ((crc & 1) != 0 ? 0xEDB88320 : 0)
            }
        }
        return crc ^ 0xFFFFFFFF
    }

    private static func le16(_ v: UInt16) -> [UInt8] { [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF)] }
    private static func le32(_ v: UInt32) -> [UInt8] {
        [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 24) & 0xFF)]
    }

    private static func buildZip(_ entries: [(String, Data)]) -> Data {
        var out = Data()
        var central = Data()
        var offset: UInt32 = 0
        for (name, data) in entries {
            let nameBytes = Data(name.utf8)
            let crc = crc32Of(data)
            var local = Data()
            local.append(contentsOf: le32(0x04034B50))
            local.append(contentsOf: le16(20))       // version needed
            local.append(contentsOf: le16(0x0800))   // UTF-8 flag
            local.append(contentsOf: le16(0))        // store
            local.append(contentsOf: le16(0))        // time
            local.append(contentsOf: le16(0))        // date
            local.append(contentsOf: le32(crc))
            local.append(contentsOf: le32(UInt32(data.count)))
            local.append(contentsOf: le32(UInt32(data.count)))
            local.append(contentsOf: le16(UInt16(nameBytes.count)))
            local.append(contentsOf: le16(0))
            local.append(nameBytes)
            local.append(data)
            out.append(local)

            var cd = Data()
            cd.append(contentsOf: le32(0x02014B50))
            cd.append(contentsOf: le16(20))          // version made by
            cd.append(contentsOf: le16(20))
            cd.append(contentsOf: le16(0x0800))
            cd.append(contentsOf: le16(0))
            cd.append(contentsOf: le16(0))
            cd.append(contentsOf: le16(0))
            cd.append(contentsOf: le32(crc))
            cd.append(contentsOf: le32(UInt32(data.count)))
            cd.append(contentsOf: le32(UInt32(data.count)))
            cd.append(contentsOf: le16(UInt16(nameBytes.count)))
            cd.append(contentsOf: le16(0))
            cd.append(contentsOf: le16(0))
            cd.append(contentsOf: le16(0))
            cd.append(contentsOf: le16(0))
            cd.append(contentsOf: le32(0))
            cd.append(contentsOf: le32(offset))
            cd.append(nameBytes)
            central.append(cd)
            offset += UInt32(local.count)
        }
        let cdOffset = UInt32(out.count)
        out.append(central)
        var eocd = Data()
        eocd.append(contentsOf: le32(0x06054B50))
        eocd.append(contentsOf: le16(0))
        eocd.append(contentsOf: le16(0))
        eocd.append(contentsOf: le16(UInt16(entries.count)))
        eocd.append(contentsOf: le16(UInt16(entries.count)))
        eocd.append(contentsOf: le32(UInt32(central.count)))
        eocd.append(contentsOf: le32(cdOffset))
        eocd.append(contentsOf: le16(0))
        out.append(eocd)
        return out
    }

    /// 读取 ZIP 中指定条目（支持 Store 与 Deflate，兼容 Excel 保存的文件）
    private static func readZipEntry(_ zip: Data, named target: String) -> String? {
        let bytes = [UInt8](zip)
        let u16 = { (i: Int) -> Int in Int(bytes[i]) | (Int(bytes[i + 1]) << 8) }
        let u32 = { (i: Int) -> UInt32 in
            UInt32(bytes[i]) | (UInt32(bytes[i + 1]) << 8) | (UInt32(bytes[i + 2]) << 16) | (UInt32(bytes[i + 3]) << 24)
        }
        var i = 0
        while i + 30 <= bytes.count {
            guard u32(i) == 0x04034B50 else { return nil }
            let method = u16(i + 8)
            let compSize = Int(u32(i + 18))
            let nameLen = u16(i + 26)
            let extraLen = u16(i + 28)
            let nameStart = i + 30
            guard nameStart + nameLen + extraLen + compSize <= bytes.count else { return nil }
            let name = String(data: Data(bytes[nameStart..<(nameStart + nameLen)]), encoding: .utf8) ?? ""
            let dataStart = nameStart + nameLen + extraLen
            if name == target {
                let comp = Array(bytes[dataStart..<(dataStart + compSize)])
                let raw: [UInt8]
                if method == 0 {
                    raw = comp
                } else if method == 8 {
                    raw = inflateRaw(comp)
                } else { return nil }
                return String(data: Data(raw), encoding: .utf8)
            }
            i = dataStart + compSize
        }
        return nil
    }

    private static func inflateRaw(_ comp: [UInt8]) -> [UInt8] {
        var stream = z_stream()
        var out: [UInt8] = []
        var chunk = [UInt8](repeating: 0, count: 16384)
        let chunkCount = chunk.count
        let ok = comp.withUnsafeBufferPointer { inBuf -> Bool in
            stream.next_in = UnsafeMutablePointer<UInt8>(mutating: inBuf.baseAddress!)
            stream.avail_in = uInt(comp.count)
            guard inflateInit2_(&stream, -MAX_WBITS, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else { return false }
            while true {
                let ret: Int32 = chunk.withUnsafeMutableBytes { buf in
                    stream.next_out = buf.baseAddress!.assumingMemoryBound(to: UInt8.self)
                    stream.avail_out = uInt(chunkCount)
                    return inflate(&stream, Z_NO_FLUSH)
                }
                let produced = chunk.count - Int(stream.avail_out)
                out.append(contentsOf: chunk[0..<produced])
                if ret != Z_OK || produced == 0 { break }
            }
            return true
        }
        if ok { inflateEnd(&stream) }
        return out
    }

    private static func readRecords(_ zip: Data, region: String) -> [Record] {
        guard let xml = readZipEntry(zip, named: "xl/worksheets/sheet1.xml") else { return [] }
        var parsed: [Int: [String: String]] = [:]
        let rowRegex = try? NSRegularExpression(pattern: "<row r=\"(\\d+)\"[^>]*>(.*?)</row>", options: .dotMatchesLineSeparators)
        let cellRegex = try? NSRegularExpression(pattern: "<c r=\"([A-Z]+)(\\d+)\"[^>]*>.*?<t[^>]*>(.*?)</t>.*?</c>", options: .dotMatchesLineSeparators)
        let ns = NSRange(xml.startIndex..<xml.endIndex, in: xml)
        for rowMatch in rowRegex?.matches(in: xml, options: [], range: ns) ?? [] {
            let rowNo = Int((xml as NSString).substring(with: rowMatch.range(at: 1))) ?? 0
            guard rowNo > 2 else { continue }
            var cells: [String: String] = [:]
            let body = (xml as NSString).substring(with: rowMatch.range(at: 2))
            let bodyNs = NSRange(body.startIndex..<body.endIndex, in: body)
            for cm in cellRegex?.matches(in: body, options: [], range: bodyNs) ?? [] {
                cells[(body as NSString).substring(with: cm.range(at: 1))] =
                    unescapeXml((body as NSString).substring(with: cm.range(at: 3)))
            }
            parsed[rowNo] = cells
        }
        return parsed.keys.sorted().map { rowNo in
            let c = parsed[rowNo] ?? [:]
            return Record(region: region, spareMeterNo: c["B"] ?? "", spareCommAddress: c["C"] ?? "",
                          spareAssetCode: c["D"] ?? "", newMeterNo: c["E"] ?? "",
                          newCommAddress: c["F"] ?? "", newAssetCode: c["G"] ?? "", changedDate: c["H"] ?? "")
        }
    }

    /// 追加一条维护记录（若文件不存在则自动按模板新建）
    static func save(_ record: Record, outputDir: URL) throws -> SavedInfo {
        let url = try resolvePath(record.region, outputDir: outputDir)
        var existing: [Record] = []
        if let zip = try? Data(contentsOf: url) {
            existing = readRecords(zip, region: record.region)
        }
        existing.append(record)
        try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)
        do {
            try buildXlsx(existing).write(to: url, options: .atomic)
        } catch {
            throw NSError(domain: "Ledger", code: 3,
                userInfo: [NSLocalizedDescriptionKey: "文件 \(url.lastPathComponent) 保存失败（可能正被打开），请关闭后重试"])
        }
        return SavedInfo(fileURL: url, seqNo: existing.count, rowIndex: existing.count + 2)
    }
}
