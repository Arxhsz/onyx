// Copied from the iPhone app by sync_ios.py. Change it there, not here.
// Finds the tables in a ZIP: what "Export" in the Safari settings of an iPhone or Mac saves is one.
import Compression
import Foundation

enum VaultZip {
    struct Broken: Error {}
    static let most = 20 << 20  // bytes in one table

    static func fits(_ data: Data) -> Bool { data.starts(with: [0x50, 0x4B, 0x03, 0x04]) }

    /// Every .csv file in it, unpacked in memory only.
    static func tables(_ data: Data) throws -> [Data] {
        let bytes = [UInt8](data)
        func number(_ at: Int, _ size: Int) throws -> Int {
            guard at >= 0, at + size <= bytes.count else { throw Broken() }
            return (0..<size).reduce(0) { $0 | Int(bytes[at + $1]) << (8 * $1) }
        }
        // the list of files stands at the end, before a comment of at most 65535 bytes
        guard bytes.count >= 22, let end = try stride(from: bytes.count - 22, through: max(0, bytes.count - 22 - 65535), by: -1).first(where: { try number($0, 4) == 0x0605_4B50 }) else { throw Broken() }
        var at = try number(end + 16, 4), out: [Data] = []
        for _ in 0..<(try number(end + 10, 2)) {
            guard try number(at, 4) == 0x0201_4B50 else { throw Broken() }
            let method = try number(at + 10, 2), packed = try number(at + 20, 4), size = try number(at + 24, 4), name = try number(at + 28, 2), local = try number(at + 42, 4)
            guard at + 46 + name <= bytes.count else { throw Broken() }
            let path = String(decoding: bytes[(at + 46)..<(at + 46 + name)], as: UTF8.self)
            at += 46 + name + (try number(at + 30, 2)) + (try number(at + 32, 2))
            guard path.lowercased().hasSuffix(".csv"), !path.hasPrefix("__MACOSX"), size > 0, packed > 0, size <= most else { continue }
            guard try number(local, 4) == 0x0403_4B50 else { throw Broken() }
            let from = local + 30 + (try number(local + 26, 2)) + (try number(local + 28, 2))
            guard from + packed <= bytes.count else { throw Broken() }
            let body = bytes[from..<(from + packed)]
            if method == 0 { out.append(Data(body)); continue }
            guard method == 8 else { throw Broken() }
            var plain = [UInt8](repeating: 0, count: size + 1)
            let count = body.withUnsafeBufferPointer { compression_decode_buffer(&plain, size + 1, $0.baseAddress!, packed, nil, COMPRESSION_ZLIB) }
            guard count == size else { throw Broken() }
            out.append(Data(plain.prefix(size)))
            plain.withUnsafeMutableBytes { _ = memset_s($0.baseAddress!, $0.count, 0, $0.count) }
        }
        return out
    }
}
