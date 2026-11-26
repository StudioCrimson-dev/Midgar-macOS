import CZlib
import Foundation

/// Minimal ZIP support (stored + deflate, UTF-8 names, no ZIP64) — enough for Midgar's Markdown
/// exports, and compatible with the zips the Arch (Python) and Windows (.NET) apps produce.
public enum ZipError: Error, LocalizedError {
    case notAZip, unsupported(String), corrupt(String)
    public var errorDescription: String? {
        switch self {
        case .notAZip: return "That file isn't a zip archive."
        case .unsupported(let s): return "Unsupported zip feature: \(s)"
        case .corrupt(let s): return "The zip archive is damaged (\(s))."
        }
    }
}

private func crc32Of(_ data: Data) -> UInt32 {
    data.withUnsafeBytes { buf -> UInt32 in
        guard let base = buf.bindMemory(to: Bytef.self).baseAddress else { return 0 }
        return UInt32(crc32(0, base, uInt(buf.count)))
    }
}

private func rawDeflate(_ data: Data) throws -> Data {
    var stream = z_stream()
    guard deflateInit2_(&stream, Z_BEST_COMPRESSION, Z_DEFLATED, -15, 8, Z_DEFAULT_STRATEGY,
                        zlibVersion(), Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
        throw ZipError.corrupt("deflate init")
    }
    defer { deflateEnd(&stream) }
    let bound = Int(deflateBound(&stream, uLong(data.count))) + 64
    var out = Data(count: bound)
    var input = data
    let rc: Int32 = input.withUnsafeMutableBytes { inBuf in
        out.withUnsafeMutableBytes { outBuf in
            stream.next_in = inBuf.bindMemory(to: Bytef.self).baseAddress
            stream.avail_in = uInt(inBuf.count)
            stream.next_out = outBuf.bindMemory(to: Bytef.self).baseAddress
            stream.avail_out = uInt(outBuf.count)
            return deflate(&stream, Z_FINISH)
        }
    }
    guard rc == Z_STREAM_END else { throw ZipError.corrupt("deflate") }
    out.count = Int(stream.total_out)
    return out
}

private func rawInflate(_ data: Data, expected: Int) throws -> Data {
    var stream = z_stream()
    guard inflateInit2_(&stream, -15, zlibVersion(), Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
        throw ZipError.corrupt("inflate init")
    }
    defer { inflateEnd(&stream) }
    var out = Data(count: max(expected, 1))
    var input = data
    let rc: Int32 = input.withUnsafeMutableBytes { inBuf in
        out.withUnsafeMutableBytes { outBuf in
            stream.next_in = inBuf.bindMemory(to: Bytef.self).baseAddress
            stream.avail_in = uInt(inBuf.count)
            stream.next_out = outBuf.bindMemory(to: Bytef.self).baseAddress
            stream.avail_out = uInt(outBuf.count)
            return inflate(&stream, Z_FINISH)
        }
    }
    guard rc == Z_STREAM_END || (rc == Z_BUF_ERROR && expected == 0) else { throw ZipError.corrupt("inflate") }
    out.count = Int(stream.total_out)
    return out
}

private extension Data {
    mutating func le16(_ v: Int) { var x = UInt16(truncatingIfNeeded: v).littleEndian; Swift.withUnsafeBytes(of: &x) { append(contentsOf: $0) } }
    mutating func le32(_ v: UInt32) { var x = v.littleEndian; Swift.withUnsafeBytes(of: &x) { append(contentsOf: $0) } }
    func u16(_ o: Int) -> Int { Int(self[startIndex + o]) | Int(self[startIndex + o + 1]) << 8 }
    func u32(_ o: Int) -> Int { u16(o) | u16(o + 2) << 16 }
}

public final class ZipWriter {
    private var body = Data()
    private var central = Data()
    private var count = 0

    public init() {}

    public func add(_ name: String, _ data: Data) throws {
        let nameData = Data(name.utf8)
        let deflated = try rawDeflate(data)
        let (method, stored) = deflated.count < data.count ? (8, deflated) : (0, data)
        let crc = crc32Of(data)
        let offset = UInt32(body.count)
        // DOS time/date: 1980-01-01 00:00 keeps exports reproducible.
        let (time, date) = (0, (0 << 9) | (1 << 5) | 1)
        var local = Data()
        local.le32(0x04034b50); local.le16(20); local.le16(0x0800); local.le16(method); local.le16(time); local.le16(date)
        local.le32(crc); local.le32(UInt32(stored.count)); local.le32(UInt32(data.count)); local.le16(nameData.count); local.le16(0)
        body.append(local); body.append(nameData); body.append(stored)
        var cd = Data()
        cd.le32(0x02014b50); cd.le16(0x031E); cd.le16(20); cd.le16(0x0800); cd.le16(method); cd.le16(time); cd.le16(date)
        cd.le32(crc); cd.le32(UInt32(stored.count)); cd.le32(UInt32(data.count)); cd.le16(nameData.count)
        cd.le16(0); cd.le16(0); cd.le16(0); cd.le16(0); cd.le32(UInt32(0o100644) << 16); cd.le32(offset)
        central.append(cd); central.append(nameData)
        count += 1
    }

    public func finish() -> Data {
        var out = body
        let cdOffset = out.count
        out.append(central)
        var end = Data()
        end.le32(0x06054b50); end.le16(0); end.le16(0); end.le16(count); end.le16(count)
        end.le32(UInt32(central.count)); end.le32(UInt32(cdOffset)); end.le16(0)
        out.append(end)
        return out
    }
}

public struct ZipReader {
    public struct Entry { public let name: String; let method: Int; let compressedSize: Int; let size: Int; let localOffset: Int }
    public let entries: [Entry]
    private let data: Data

    public init(_ data: Data) throws {
        self.data = data
        guard data.count >= 22 else { throw ZipError.notAZip }
        var eocd = -1
        var i = data.count - 22
        let floor = max(0, data.count - 22 - 65_535)
        while i >= floor {
            if data.u32(i) == 0x06054b50 { eocd = i; break }
            i -= 1
        }
        guard eocd >= 0 else { throw ZipError.notAZip }
        let total = data.u16(eocd + 10)
        var p = data.u32(eocd + 16)
        var list: [Entry] = []
        for _ in 0..<total {
            guard p + 46 <= data.count, data.u32(p) == 0x02014b50 else { throw ZipError.corrupt("central directory") }
            let flags = data.u16(p + 8), method = data.u16(p + 10)
            let csize = data.u32(p + 20), size = data.u32(p + 24)
            let nlen = data.u16(p + 28), elen = data.u16(p + 30), clen = data.u16(p + 32)
            let offset = data.u32(p + 42)
            guard p + 46 + nlen <= data.count else { throw ZipError.corrupt("name") }
            let nameBytes = data.subdata(in: (data.startIndex + p + 46)..<(data.startIndex + p + 46 + nlen))
            let name = String(data: nameBytes, encoding: .utf8)
                ?? String(data: nameBytes, encoding: flags & 0x0800 != 0 ? .utf8 : .isoLatin1) ?? ""
            if flags & 0x1 != 0 { throw ZipError.unsupported("encrypted entries") }
            list.append(Entry(name: name.replacingOccurrences(of: "\\", with: "/"), method: method,
                              compressedSize: csize, size: size, localOffset: offset))
            p += 46 + nlen + elen + clen
        }
        entries = list
    }

    public var names: [String] { entries.filter { !$0.name.hasSuffix("/") }.map(\.name) }

    public func read(_ name: String) throws -> Data {
        guard let e = entries.first(where: { $0.name == name }) else { throw ZipError.corrupt("missing \(name)") }
        let o = e.localOffset
        guard o + 30 <= data.count, data.u32(o) == 0x04034b50 else { throw ZipError.corrupt("local header") }
        let start = o + 30 + data.u16(o + 26) + data.u16(o + 28)
        guard start + e.compressedSize <= data.count else { throw ZipError.corrupt("entry data") }
        let raw = data.subdata(in: (data.startIndex + start)..<(data.startIndex + start + e.compressedSize))
        switch e.method {
        case 0: return raw
        case 8: return try rawInflate(raw, expected: e.size)
        default: throw ZipError.unsupported("compression method \(e.method)")
        }
    }
}
