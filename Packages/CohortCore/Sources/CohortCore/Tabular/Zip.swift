// OiOi Cohort Atlas · minimal ZIP container for .xlsx (read: stored + deflate; write: stored).
// Pure Swift so the same code reads hospital spreadsheets on iOS and in Linux tests. Writing uses the
// "stored" method (no compression): Excel, Numbers, LibreOffice, openpyxl and readxl all accept it, and
// it keeps the writer tiny and deterministic. Inflate follows RFC 1951 (structure after zlib's puff.c).

import Foundation

public enum ZipError: Error, Equatable {
    case notZip, corrupt(String), unsupportedMethod(UInt16), entryNotFound(String)
}

public struct ZipEntry: Sendable {
    public var name: String
    public var data: Data
    public init(name: String, data: Data) { self.name = name; self.data = data }
}

public enum Zip {
    // MARK: read

    public static func read(_ data: Data) throws -> [ZipEntry] {
        let b = [UInt8](data)
        guard b.count >= 22 else { throw ZipError.notZip }
        // End of central directory: scan back for 0x06054b50.
        var eocd = -1
        var i = b.count - 22
        while i >= max(0, b.count - 65_557) {
            if b[i] == 0x50, b[i + 1] == 0x4b, b[i + 2] == 0x05, b[i + 3] == 0x06 { eocd = i; break }
            i -= 1
        }
        guard eocd >= 0 else { throw ZipError.notZip }
        let count = Int(u16(b, eocd + 10))
        var p = Int(u32(b, eocd + 16))
        var entries: [ZipEntry] = []
        for _ in 0..<count {
            guard p + 46 <= b.count, u32(b, p) == 0x02014b50 else { throw ZipError.corrupt("central directory") }
            let method = u16(b, p + 10)
            let csize = Int(u32(b, p + 20))
            let nameLen = Int(u16(b, p + 28)), extraLen = Int(u16(b, p + 30)), commentLen = Int(u16(b, p + 32))
            let localOffset = Int(u32(b, p + 42))
            let name = String(decoding: b[(p + 46)..<(p + 46 + nameLen)], as: UTF8.self)
            p += 46 + nameLen + extraLen + commentLen

            guard localOffset + 30 <= b.count, u32(b, localOffset) == 0x04034b50 else { throw ZipError.corrupt("local header \(name)") }
            let lNameLen = Int(u16(b, localOffset + 26)), lExtraLen = Int(u16(b, localOffset + 28))
            let start = localOffset + 30 + lNameLen + lExtraLen
            guard start + csize <= b.count else { throw ZipError.corrupt("entry \(name)") }
            let raw = Array(b[start..<(start + csize)])
            switch method {
            case 0: entries.append(ZipEntry(name: name, data: Data(raw)))
            case 8: entries.append(ZipEntry(name: name, data: Data(try Inflate.inflate(raw))))
            default: throw ZipError.unsupportedMethod(method)
            }
        }
        return entries
    }

    // MARK: write (stored)

    public static func write(_ entries: [ZipEntry]) -> Data {
        var out = [UInt8]()
        var central = [UInt8]()
        // Fixed DOS timestamp 1980-01-01 00:00 → deterministic bytes (same content = same file hash).
        let dosTime: UInt16 = 0, dosDate: UInt16 = 0x21
        for e in entries {
            let name = Array(e.name.utf8)
            let bytes = [UInt8](e.data)
            let crc = CRC32.checksum(bytes)
            let offset = UInt32(out.count)
            out += le32(0x04034b50) + le16(20) + le16(0x0800) + le16(0) + le16(dosTime) + le16(dosDate)
            out += le32(crc) + le32(UInt32(bytes.count)) + le32(UInt32(bytes.count)) + le16(UInt16(name.count)) + le16(0)
            out += name + bytes
            central += le32(0x02014b50) + le16(20) + le16(20) + le16(0x0800) + le16(0) + le16(dosTime) + le16(dosDate)
            central += le32(crc) + le32(UInt32(bytes.count)) + le32(UInt32(bytes.count)) + le16(UInt16(name.count))
            central += le16(0) + le16(0) + le16(0) + le16(0) + le32(0) + le32(offset) + name
        }
        let cdOffset = UInt32(out.count)
        out += central
        out += le32(0x06054b50) + le16(0) + le16(0) + le16(UInt16(entries.count)) + le16(UInt16(entries.count))
        out += le32(UInt32(central.count)) + le32(cdOffset) + le16(0)
        return Data(out)
    }

    @inline(__always) static func u16(_ b: [UInt8], _ i: Int) -> UInt16 { UInt16(b[i]) | UInt16(b[i + 1]) << 8 }
    @inline(__always) static func u32(_ b: [UInt8], _ i: Int) -> UInt32 {
        UInt32(b[i]) | UInt32(b[i + 1]) << 8 | UInt32(b[i + 2]) << 16 | UInt32(b[i + 3]) << 24
    }
    static func le16(_ v: UInt16) -> [UInt8] { [UInt8(v & 0xff), UInt8(v >> 8)] }
    static func le32(_ v: UInt32) -> [UInt8] { [UInt8(v & 0xff), UInt8((v >> 8) & 0xff), UInt8((v >> 16) & 0xff), UInt8(v >> 24)] }
}

public enum CRC32 {
    static let table: [UInt32] = (0..<256).map { i -> UInt32 in
        var c = UInt32(i)
        for _ in 0..<8 { c = (c & 1) != 0 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
        return c
    }
    public static func checksum(_ bytes: [UInt8]) -> UInt32 {
        var c: UInt32 = 0xFFFF_FFFF
        for b in bytes { c = table[Int((c ^ UInt32(b)) & 0xff)] ^ (c >> 8) }
        return c ^ 0xFFFF_FFFF
    }
}

/// RFC 1951 raw-deflate decoder.
public enum Inflate {
    struct State {
        let input: [UInt8]
        var pos = 0
        var bitBuf: UInt32 = 0
        var bitCnt: UInt32 = 0
        var out: [UInt8] = []

        mutating func bits(_ need: UInt32) throws -> UInt32 {
            var val = bitBuf
            while bitCnt < need {
                guard pos < input.count else { throw ZipError.corrupt("deflate: out of input") }
                val |= UInt32(input[pos]) << bitCnt
                pos += 1
                bitCnt += 8
            }
            bitBuf = need == 32 ? 0 : val >> need
            bitCnt -= need
            return need == 32 ? val : val & ((1 << need) - 1)
        }
    }

    struct Huffman {
        var count = [Int](repeating: 0, count: 16)
        var symbol: [Int]
        init(lengths: [Int]) {
            symbol = [Int](repeating: 0, count: lengths.count)
            for l in lengths { count[l] += 1 }
            var offs = [Int](repeating: 0, count: 16)
            for len in 1..<15 { offs[len + 1] = offs[len] + count[len] }
            for (sym, l) in lengths.enumerated() where l != 0 {
                symbol[offs[l]] = sym
                offs[l] += 1
            }
        }
    }

    static let lBase = [3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258]
    static let lExt = [0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0]
    static let dBase = [1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385, 513, 769, 1025, 1537, 2049, 3073,
                        4097, 6145, 8193, 12289, 16385, 24577]
    static let dExt = [0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13]

    public static func inflate(_ input: [UInt8]) throws -> [UInt8] {
        var s = State(input: input)
        var last: UInt32 = 0
        repeat {
            last = try s.bits(1)
            switch try s.bits(2) {
            case 0: try stored(&s)
            case 1: try codes(&s, fixedLen, fixedDist)
            case 2: try dynamic(&s)
            default: throw ZipError.corrupt("deflate: bad block type")
            }
        } while last == 0
        return s.out
    }

    static func stored(_ s: inout State) throws {
        s.bitBuf = 0; s.bitCnt = 0
        guard s.pos + 4 <= s.input.count else { throw ZipError.corrupt("deflate: stored header") }
        let len = Int(s.input[s.pos]) | Int(s.input[s.pos + 1]) << 8
        s.pos += 4
        guard s.pos + len <= s.input.count else { throw ZipError.corrupt("deflate: stored length") }
        s.out += s.input[s.pos..<(s.pos + len)]
        s.pos += len
    }

    static func decode(_ s: inout State, _ h: Huffman) throws -> Int {
        var code = 0, first = 0, index = 0
        for len in 1...15 {
            code |= Int(try s.bits(1))
            let count = h.count[len]
            if code - count < first { return h.symbol[index + (code - first)] }
            index += count
            first += count
            first <<= 1
            code <<= 1
        }
        throw ZipError.corrupt("deflate: bad code")
    }

    static func codes(_ s: inout State, _ lencode: Huffman, _ distcode: Huffman) throws {
        while true {
            var sym = try decode(&s, lencode)
            if sym < 256 { s.out.append(UInt8(sym)); continue }
            if sym == 256 { return }
            sym -= 257
            guard sym < 29 else { throw ZipError.corrupt("deflate: bad length symbol") }
            let len = lBase[sym] + Int(try s.bits(UInt32(lExt[sym])))
            let dsym = try decode(&s, distcode)
            guard dsym < 30 else { throw ZipError.corrupt("deflate: bad distance symbol") }
            let dist = dBase[dsym] + Int(try s.bits(UInt32(dExt[dsym])))
            guard dist <= s.out.count else { throw ZipError.corrupt("deflate: distance too far") }
            let start = s.out.count - dist
            for k in 0..<len { s.out.append(s.out[start + k]) }
        }
    }

    static let fixedLen: Huffman = {
        var l = [Int](repeating: 8, count: 288)
        for i in 144..<256 { l[i] = 9 }
        for i in 256..<280 { l[i] = 7 }
        return Huffman(lengths: l)
    }()
    static let fixedDist = Huffman(lengths: [Int](repeating: 5, count: 30))

    static func dynamic(_ s: inout State) throws {
        let nlen = Int(try s.bits(5)) + 257, ndist = Int(try s.bits(5)) + 1, ncode = Int(try s.bits(4)) + 4
        let order = [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15]
        var lengths = [Int](repeating: 0, count: 19)
        for i in 0..<ncode { lengths[order[i]] = Int(try s.bits(3)) }
        let lencode = Huffman(lengths: lengths)
        var all = [Int]()
        while all.count < nlen + ndist {
            let sym = try decode(&s, lencode)
            if sym < 16 { all.append(sym); continue }
            var rep = 0, val = 0
            switch sym {
            case 16:
                guard let prev = all.last else { throw ZipError.corrupt("deflate: repeat without length") }
                val = prev; rep = 3 + Int(try s.bits(2))
            case 17: rep = 3 + Int(try s.bits(3))
            default: rep = 11 + Int(try s.bits(7))
            }
            guard all.count + rep <= nlen + ndist else { throw ZipError.corrupt("deflate: too many lengths") }
            all += [Int](repeating: val, count: rep)
        }
        let lit = Huffman(lengths: Array(all[0..<nlen]))
        let dist = Huffman(lengths: Array(all[nlen...]))
        try codes(&s, lit, dist)
    }
}
