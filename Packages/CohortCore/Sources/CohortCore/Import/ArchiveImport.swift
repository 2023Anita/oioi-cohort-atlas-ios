// OiOi Cohort Atlas · b16 压缩包导入 (proposal-zip-import.md): read a .zip of records on the device, no network.
//
//  • Own reader: end-of-central-directory → central directory → each entry's local header; methods 0 (stored) and
//    8 (deflate). Inflate uses Apple's Compression framework (raw deflate, COMPRESSION_ZLIB) on iOS and the pure-Swift
//    `Inflate` (RFC 1951) elsewhere (Linux tests). CRC-32 and the declared size are checked for every entry.
//  • Names: UTF-8 when general-purpose bit 11 is set; otherwise strict UTF-8 first, then GBK / GB 18030 (Windows
//    "发送到压缩文件夹" writes Chinese names in the system code page without the flag), then Latin-1.
//  • Skipped (with a reason): __MACOSX/, hidden files (.DS_Store, ._x), Thumbs.db / desktop.ini, folders, anything that
//    is not a PDF or an image, files over 300 MB, unsafe paths (".." or absolute), a zip inside a zip inside a zip.
//    A zip inside the zip is opened once (one level).
//  • Refused as a whole: an encrypted archive (decrypt it first), ZIP64 / multi-disk archives, more than 2 GB once
//    unpacked, or a compression ratio over 100 (zip bomb) — checked from the central directory before anything is
//    unpacked, and again while unpacking (an entry that inflates beyond its declared size is rejected).
//  • Nothing is written by its archive name: the caller receives the bytes of each kept file and stores them under a
//    random temporary name it deletes right after the import.

import Foundation
#if canImport(Compression)
import Compression
#endif
#if canImport(CoreFoundation)
import CoreFoundation
#endif

public struct ArchiveLimits: Sendable, Equatable {
    /// Total unpacked bytes (all kept and nested entries together).
    public var maxTotalBytes: Int64
    /// One file.
    public var maxEntryBytes: Int64
    /// Unpacked / packed above this = zip bomb.
    public var maxRatio: Double
    /// Ratios are judged only above this unpacked size (a few kilobytes of blank text compress far beyond 100 : 1).
    public var ratioFloorBytes: Int64

    public init(maxTotalBytes: Int64 = 2 * 1024 * 1024 * 1024, maxEntryBytes: Int64 = 300 * 1024 * 1024,
                maxRatio: Double = 100, ratioFloorBytes: Int64 = 1024 * 1024) {
        self.maxTotalBytes = maxTotalBytes; self.maxEntryBytes = maxEntryBytes; self.maxRatio = maxRatio; self.ratioFloorBytes = ratioFloorBytes
    }

    public static let standard = ArchiveLimits()
}

/// The archive as a whole cannot be imported.
public enum ArchiveError: Error, Equatable, Sendable {
    case notZip
    /// Encrypted entries (general-purpose bit 0): the person should decrypt the archive first.
    case encrypted
    /// ZIP64 or split (multi-disk) archives.
    case unsupported
    /// More than `maxTotalBytes` once unpacked.
    case tooLarge(Int64)
    /// Compression ratio above `maxRatio`.
    case compressionBomb
    case corrupt(String)
}

/// Why one entry was not imported (shown on the result page with the file name).
public enum ArchiveSkipReason: String, Codable, Sendable, CaseIterable {
    /// __MACOSX/ resource forks.
    case macMetadata
    /// .DS_Store, ._name, Thumbs.db, desktop.ini, any name starting with a dot.
    case hidden
    /// Not a PDF or an image.
    case unsupportedType
    /// Larger than the per-file limit.
    case tooLarge
    /// "../" or an absolute path in the name.
    case unsafePath
    /// A zip inside a zip inside the zip.
    case nestedTooDeep
    /// A nested zip that is encrypted.
    case encrypted
    /// A nested zip that would break the size / ratio limits.
    case compressionBomb
    /// Damaged entry (CRC or size mismatch, unknown method, not really a PDF / image).
    case unreadable
    /// Zero bytes.
    case empty
    /// Same content as another file in the archive.
    case duplicate
}

public struct ArchiveSkip: Sendable, Hashable {
    /// Path inside the archive ("病历/张三/化验.pdf"; nested: "inner.zip/a.pdf").
    public var path: String
    public var reason: ArchiveSkipReason
    public init(path: String, reason: ArchiveSkipReason) { self.path = path; self.reason = reason }
}

/// One central-directory entry (name already decoded).
public struct ArchiveEntry: Sendable, Hashable {
    public var name: String
    public var flags: UInt16
    public var method: UInt16
    public var crc32: UInt32
    public var compressedSize: Int64
    public var uncompressedSize: Int64
    public var localHeaderOffset: Int64
    public var isDirectory: Bool { name.hasSuffix("/") || name.hasSuffix("\\") }
    public var isEncrypted: Bool { flags & 0x0001 != 0 }
    public var nameIsUTF8: Bool { flags & 0x0800 != 0 }
}

/// Random access to the archive's bytes (a file read piece by piece, or bytes already in memory).
public protocol ArchiveByteSource: Sendable {
    var size: Int64 { get }
    func read(offset: Int64, count: Int) throws -> [UInt8]
}

public struct DataByteSource: ArchiveByteSource {
    let bytes: [UInt8]
    public init(_ data: Data) { bytes = [UInt8](data) }
    public init(bytes: [UInt8]) { self.bytes = bytes }
    public var size: Int64 { Int64(bytes.count) }
    public func read(offset: Int64, count: Int) throws -> [UInt8] {
        guard offset >= 0, count >= 0, offset + Int64(count) <= size else { throw ArchiveError.corrupt("read past end") }
        return Array(bytes[Int(offset)..<(Int(offset) + count)])
    }
}

/// Reads a file on disk piece by piece (a 2 GB archive is never loaded whole).
public final class FileByteSource: ArchiveByteSource, @unchecked Sendable {
    private let handle: FileHandle
    private let lock = NSLock()
    public let size: Int64
    public init(url: URL) throws {
        handle = try FileHandle(forReadingFrom: url)
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
    }
    deinit { try? handle.close() }
    public func read(offset: Int64, count: Int) throws -> [UInt8] {
        guard offset >= 0, count >= 0, offset + Int64(count) <= size else { throw ArchiveError.corrupt("read past end") }
        lock.lock(); defer { lock.unlock() }
        try handle.seek(toOffset: UInt64(offset))
        let d = try handle.read(upToCount: count) ?? Data()
        guard d.count == count else { throw ArchiveError.corrupt("short read") }
        return [UInt8](d)
    }
}

public struct ZipArchiveReader: Sendable {
    public let source: any ArchiveByteSource
    public let entries: [ArchiveEntry]

    public init(source: any ArchiveByteSource) throws {
        self.source = source
        entries = try Self.centralDirectory(source)
    }

    public init(data: Data) throws { try self.init(source: DataByteSource(data)) }

    // MARK: central directory

    static func centralDirectory(_ s: any ArchiveByteSource) throws -> [ArchiveEntry] {
        guard s.size >= 22 else { throw ArchiveError.notZip }
        let tailCount = Int(min(s.size, 22 + 65_535))
        let tail = try s.read(offset: s.size - Int64(tailCount), count: tailCount)
        var eocd = -1
        var i = tail.count - 22
        while i >= 0 {
            if tail[i] == 0x50, tail[i + 1] == 0x4b, tail[i + 2] == 0x05, tail[i + 3] == 0x06 { eocd = i; break }
            i -= 1
        }
        guard eocd >= 0 else { throw ArchiveError.notZip }
        let disk = u16(tail, eocd + 4), cdDisk = u16(tail, eocd + 6)
        let countOnDisk = u16(tail, eocd + 8), count = u16(tail, eocd + 10)
        let cdSize = u32(tail, eocd + 12), cdOffset = u32(tail, eocd + 16)
        if disk != 0 || cdDisk != 0 || countOnDisk != count { throw ArchiveError.unsupported }
        if count == 0xFFFF || cdSize == 0xFFFF_FFFF || cdOffset == 0xFFFF_FFFF { throw ArchiveError.unsupported }
        // A ZIP64 end-of-central-directory locator right before the EOCD record.
        if eocd >= 20, u32(tail, eocd - 20) == 0x07064b50 { throw ArchiveError.unsupported }
        guard Int64(cdOffset) + Int64(cdSize) <= s.size else { throw ArchiveError.corrupt("central directory") }
        let cd = try s.read(offset: Int64(cdOffset), count: Int(cdSize))
        var p = 0
        var out: [ArchiveEntry] = []
        for _ in 0..<Int(count) {
            guard p + 46 <= cd.count, u32(cd, p) == 0x02014b50 else { throw ArchiveError.corrupt("central directory") }
            let flags = u16(cd, p + 8), method = u16(cd, p + 10)
            let crc = u32(cd, p + 16)
            let csize = u32(cd, p + 20), usize = u32(cd, p + 24)
            let nameLen = Int(u16(cd, p + 28)), extraLen = Int(u16(cd, p + 30)), commentLen = Int(u16(cd, p + 32))
            let local = u32(cd, p + 42)
            guard p + 46 + nameLen <= cd.count else { throw ArchiveError.corrupt("entry name") }
            if csize == 0xFFFF_FFFF || usize == 0xFFFF_FFFF || local == 0xFFFF_FFFF { throw ArchiveError.unsupported }
            let rawName = Array(cd[(p + 46)..<(p + 46 + nameLen)])
            out.append(ArchiveEntry(name: ArchiveNames.decode(rawName, utf8Flag: flags & 0x0800 != 0), flags: flags, method: method,
                                    crc32: crc, compressedSize: Int64(csize), uncompressedSize: Int64(usize),
                                    localHeaderOffset: Int64(local)))
            p += 46 + nameLen + extraLen + commentLen
        }
        return out
    }

    // MARK: extract one entry

    /// The entry's bytes, checked against its declared size and CRC-32. Never inflates beyond `limit` (or the
    /// declared size): a lying header cannot make it allocate more.
    public func extract(_ e: ArchiveEntry, limit: Int64) throws -> Data {
        if e.isEncrypted { throw ArchiveError.encrypted }
        guard e.uncompressedSize <= limit else { throw ArchiveError.tooLarge(e.uncompressedSize) }
        let lh = try source.read(offset: e.localHeaderOffset, count: 30)
        guard Self.u32(lh, 0) == 0x04034b50 else { throw ArchiveError.corrupt("local header") }
        let start = e.localHeaderOffset + 30 + Int64(Self.u16(lh, 26)) + Int64(Self.u16(lh, 28))
        guard start + e.compressedSize <= source.size else { throw ArchiveError.corrupt("entry data") }
        let raw = try source.read(offset: start, count: Int(e.compressedSize))
        let bytes: [UInt8]
        switch e.method {
        case 0:
            bytes = raw
        case 8:
            bytes = try Self.inflate(raw, expected: Int(e.uncompressedSize))
        default:
            throw ArchiveError.corrupt("method \(e.method)")
        }
        guard Int64(bytes.count) == e.uncompressedSize else { throw ArchiveError.corrupt("size") }
        guard CRC32.checksum(bytes) == e.crc32 else { throw ArchiveError.corrupt("crc") }
        return Data(bytes)
    }

    /// Raw deflate into a buffer of exactly the declared size (+1 byte, to notice an entry that inflates further).
    static func inflate(_ raw: [UInt8], expected: Int) throws -> [UInt8] {
        if expected == 0 { return [] }
        #if canImport(Compression)
        var out = [UInt8](repeating: 0, count: expected + 1)
        let n = out.withUnsafeMutableBufferPointer { dst in
            raw.withUnsafeBufferPointer { src in
                compression_decode_buffer(dst.baseAddress!, expected + 1, src.baseAddress!, raw.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard n == expected else { throw ArchiveError.corrupt("inflate") }
        out.removeLast()
        return out
        #else
        let out = try Inflate.inflate(raw)
        guard out.count == expected else { throw ArchiveError.corrupt("inflate") }
        return out
        #endif
    }

    @inline(__always) static func u16(_ b: [UInt8], _ i: Int) -> UInt16 { UInt16(b[i]) | UInt16(b[i + 1]) << 8 }
    @inline(__always) static func u32(_ b: [UInt8], _ i: Int) -> UInt32 {
        UInt32(b[i]) | UInt32(b[i + 1]) << 8 | UInt32(b[i + 2]) << 16 | UInt32(b[i + 3]) << 24
    }
}

// MARK: - names

public enum ArchiveNames {
    /// GB 18030 (a superset of GBK / GB 2312) as a Foundation string encoding.
    public static let gb18030: String.Encoding = {
        let cf = CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue))
        return String.Encoding(rawValue: cf)
    }()

    /// File name bytes → text: UTF-8 flag → UTF-8; otherwise strict UTF-8, then GBK / GB 18030, then Latin-1.
    public static func decode(_ raw: [UInt8], utf8Flag: Bool) -> String {
        if raw.allSatisfy({ $0 < 0x80 }) { return String(decoding: raw, as: UTF8.self) }
        if utf8Flag, let s = String(bytes: raw, encoding: .utf8) { return s }
        if let s = String(bytes: raw, encoding: .utf8) { return s }
        if let s = String(data: Data(raw), encoding: gb18030), !s.isEmpty { return s }
        return String(bytes: raw, encoding: .isoLatin1) ?? String(decoding: raw, as: UTF8.self)
    }

    /// Path components ("a\\b/c.pdf" → ["a", "b", "c.pdf"]).
    public static func components(_ name: String) -> [String] {
        name.replacingOccurrences(of: "\\", with: "/").split(separator: "/", omittingEmptySubsequences: true).map(String.init)
    }

    /// "../x", "a/../../x", "/etc/x", "C:\\x" — never written, never trusted.
    public static func isUnsafe(_ name: String) -> Bool {
        let n = name.replacingOccurrences(of: "\\", with: "/")
        if n.hasPrefix("/") || n.hasPrefix("~") { return true }
        if n.range(of: #"^[A-Za-z]:"#, options: .regularExpression) != nil { return true }
        if n.contains("\u{0}") { return true }
        return components(n).contains("..")
    }

    static let recordExtensions: Set<String> = ["pdf", "jpg", "jpeg", "png", "heic", "heif", "tif", "tiff", "bmp", "gif", "webp"]
    static let junkNames: Set<String> = ["thumbs.db", "desktop.ini", ".ds_store", "ehthumbs.db"]

    public enum Kind: Equatable, Sendable { case record, archive, skip(ArchiveSkipReason) }

    /// What to do with an entry, from its name alone.
    public static func classify(_ name: String) -> Kind {
        if isUnsafe(name) { return .skip(.unsafePath) }
        let parts = components(name)
        guard let last = parts.last else { return .skip(.unsupportedType) }
        if parts.contains(where: { $0 == "__MACOSX" }) { return .skip(.macMetadata) }
        if parts.contains(where: { $0.hasPrefix(".") }) || junkNames.contains(last.lowercased()) { return .skip(.hidden) }
        let ext = (last as NSString).pathExtension.lowercased()
        if ext == "zip" { return .archive }
        if recordExtensions.contains(ext) { return .record }
        return .skip(.unsupportedType)
    }

    /// Bytes look like what the extension says (PDF header, or a known image signature).
    public static func contentMatches(_ data: Data, name: String) -> Bool {
        let b = [UInt8](data.prefix(1024))
        let ext = ((components(name).last ?? name) as NSString).pathExtension.lowercased()
        if ext == "pdf" {
            guard b.count >= 5 else { return false }
            for i in 0...(b.count - 5) where b[i] == 0x25 && b[i + 1] == 0x50 && b[i + 2] == 0x44 && b[i + 3] == 0x46 && b[i + 4] == 0x2D { return true }
            return false
        }
        guard b.count >= 4 else { return false }
        if b[0] == 0xFF && b[1] == 0xD8 { return true }                                  // JPEG
        if b[0] == 0x89 && b[1] == 0x50 && b[2] == 0x4E && b[3] == 0x47 { return true }  // PNG
        if b[0] == 0x47 && b[1] == 0x49 && b[2] == 0x46 { return true }                  // GIF
        if (b[0] == 0x49 && b[1] == 0x49) || (b[0] == 0x4D && b[1] == 0x4D) { return true } // TIFF
        if b[0] == 0x42 && b[1] == 0x4D { return true }                                  // BMP
        if b.count >= 12, b[4] == 0x66, b[5] == 0x74, b[6] == 0x79, b[7] == 0x70 { return true } // HEIC / HEIF (ftyp)
        if b.count >= 12, b[0] == 0x52, b[1] == 0x49, b[2] == 0x46, b[3] == 0x46 { return true } // WEBP (RIFF)
        return false
    }
}

// MARK: - scan an archive into record files

/// One PDF or image taken out of the archive.
public struct ArchiveFile: Sendable, Hashable {
    /// Path inside the archive (nested: "inner.zip/a.pdf").
    public var path: String
    /// The file's own name ("化验_0312.pdf").
    public var fileName: String
    /// The folder it sat in ("病历/张三"), nested archives included ("病历/张三.zip"). A hint that the files belong
    /// to one patient — never used to file them without the fingerprint / name check.
    public var folder: String?
    public var byteCount: Int64
}

public struct ArchiveScanResult: Sendable {
    public var files: [ArchiveFile] = []
    public var skipped: [ArchiveSkip] = []
    /// Bytes handed to the caller.
    public var unpackedBytes: Int64 = 0
    /// Skips per reason.
    public var skippedByReason: [ArchiveSkipReason: Int] {
        Dictionary(grouping: skipped, by: \.reason).mapValues(\.count)
    }
    /// Files per folder hint (folders with more than one file suggest one patient per folder).
    public var folders: [String: Int] {
        Dictionary(grouping: files.compactMap(\.folder), by: { $0 }).mapValues(\.count)
    }
}

public enum ArchiveImporter {
    /// Check the whole archive before anything is unpacked: encryption, total size, ratio.
    public static func preflight(_ reader: ZipArchiveReader, limits: ArchiveLimits = .standard) throws {
        let files = reader.entries.filter { !$0.isDirectory }
        if files.contains(where: \.isEncrypted) { throw ArchiveError.encrypted }
        let total = files.reduce(Int64(0)) { $0 + $1.uncompressedSize }
        if total > limits.maxTotalBytes { throw ArchiveError.tooLarge(total) }
        let packed = files.reduce(Int64(0)) { $0 + $1.compressedSize }
        if total > limits.ratioFloorBytes, Double(total) / Double(max(packed, 1)) > limits.maxRatio { throw ArchiveError.compressionBomb }
        for e in files where e.uncompressedSize > limits.ratioFloorBytes {
            if Double(e.uncompressedSize) / Double(max(e.compressedSize, 1)) > limits.maxRatio { throw ArchiveError.compressionBomb }
        }
    }

    /// Walk the archive: every kept PDF / image goes to `deliver` (its bytes, once, in archive order); nested
    /// archives are opened one level deep. Throws `ArchiveError` when the archive itself must be refused.
    @discardableResult
    public static func scan(_ reader: ZipArchiveReader, limits: ArchiveLimits = .standard,
                            deliver: (ArchiveFile, Data) throws -> Void) throws -> ArchiveScanResult {
        try preflight(reader, limits: limits)
        var result = ArchiveScanResult()
        var budget = limits.maxTotalBytes
        var seen = Set<String>()
        try walk(reader, prefix: "", depth: 0, limits: limits, budget: &budget, seen: &seen, result: &result, deliver: deliver)
        return result
    }

    static func walk(_ reader: ZipArchiveReader, prefix: String, depth: Int, limits: ArchiveLimits, budget: inout Int64,
                     seen: inout Set<String>, result: inout ArchiveScanResult, deliver: (ArchiveFile, Data) throws -> Void) throws {
        for e in reader.entries where !e.isDirectory {
            let path = prefix + e.name
            switch ArchiveNames.classify(e.name) {
            case .skip(let r):
                result.skipped.append(ArchiveSkip(path: path, reason: r))
            case .archive:
                guard depth == 0 else { result.skipped.append(ArchiveSkip(path: path, reason: .nestedTooDeep)); continue }
                guard e.uncompressedSize <= limits.maxEntryBytes else { result.skipped.append(ArchiveSkip(path: path, reason: .tooLarge)); continue }
                guard e.uncompressedSize <= budget else { throw ArchiveError.tooLarge(limits.maxTotalBytes + 1) }
                let inner: ZipArchiveReader
                do {
                    let data = try reader.extract(e, limit: limits.maxEntryBytes)
                    inner = try ZipArchiveReader(data: data)
                    try preflight(inner, limits: ArchiveLimits(maxTotalBytes: budget, maxEntryBytes: limits.maxEntryBytes,
                                                              maxRatio: limits.maxRatio, ratioFloorBytes: limits.ratioFloorBytes))
                } catch ArchiveError.encrypted {
                    result.skipped.append(ArchiveSkip(path: path, reason: .encrypted)); continue
                } catch ArchiveError.compressionBomb, ArchiveError.tooLarge {
                    result.skipped.append(ArchiveSkip(path: path, reason: .compressionBomb)); continue
                } catch {
                    result.skipped.append(ArchiveSkip(path: path, reason: .unreadable)); continue
                }
                try walk(inner, prefix: path + "/", depth: depth + 1, limits: limits, budget: &budget, seen: &seen,
                         result: &result, deliver: deliver)
            case .record:
                if e.uncompressedSize > limits.maxEntryBytes { result.skipped.append(ArchiveSkip(path: path, reason: .tooLarge)); continue }
                if e.uncompressedSize == 0 { result.skipped.append(ArchiveSkip(path: path, reason: .empty)); continue }
                guard e.uncompressedSize <= budget else { throw ArchiveError.tooLarge(limits.maxTotalBytes + 1) }
                let data: Data
                do { data = try reader.extract(e, limit: min(limits.maxEntryBytes, budget)) } catch {
                    result.skipped.append(ArchiveSkip(path: path, reason: .unreadable)); continue
                }
                guard ArchiveNames.contentMatches(data, name: e.name) else {
                    result.skipped.append(ArchiveSkip(path: path, reason: .unreadable)); continue
                }
                let hash = SHA256.hex(data)
                guard seen.insert(hash).inserted else { result.skipped.append(ArchiveSkip(path: path, reason: .duplicate)); continue }
                budget -= Int64(data.count)
                let parts = ArchiveNames.components(path)
                let folder = parts.count > 1 ? parts.dropLast().joined(separator: "/") : nil
                let file = ArchiveFile(path: path, fileName: parts.last ?? e.name, folder: folder, byteCount: Int64(data.count))
                result.files.append(file)
                result.unpackedBytes += Int64(data.count)
                try deliver(file, data)
            }
        }
    }
}

// MARK: - counts of one 添加病历 batch

/// What the progress page and the result page count (one definition for both, b16 fix: the pages disagreed).
/// 共 N 份 = every file the person handed over, archives counted by every file inside them, skipped ones included;
/// the skipped ones are also listed on their own.
public struct ImportTally: Sendable, Equatable {
    /// Files that went to reading (PDFs / images picked, or taken out of an archive).
    public var queued: Int
    /// Same content as a file already in the project, found before reading (not in `queued`).
    public var duplicatesBeforeReading: Int
    /// Left out of an archive (__MACOSX, hidden files, other types, empty, too deep …).
    public var archiveSkipped: Int
    /// Same content found while reading (part of `queued`).
    public var duplicatesWhileReading: Int
    /// Could not be read (part of `queued`).
    public var unreadable: Int
    /// Files of `queued` handled so far.
    public var done: Int
    /// Records stored (a bound PDF cut into admissions counts once per admission).
    public var records: Int

    public init(queued: Int, duplicatesBeforeReading: Int, archiveSkipped: Int, duplicatesWhileReading: Int,
                unreadable: Int, done: Int, records: Int) {
        self.queued = queued; self.duplicatesBeforeReading = duplicatesBeforeReading; self.archiveSkipped = archiveSkipped
        self.duplicatesWhileReading = duplicatesWhileReading; self.unreadable = unreadable; self.done = done; self.records = records
    }

    /// 共 N 份.
    public var found: Int { queued + duplicatesBeforeReading + archiveSkipped }
    /// 跳过 (every reason).
    public var skipped: Int { duplicatesBeforeReading + archiveSkipped + duplicatesWhileReading + unreadable }
    /// Files read and stored (before cutting).
    public var read: Int { max(0, min(done, queued) - duplicatesWhileReading - unreadable) }
    /// Still to read.
    public var pending: Int { max(0, queued - done) }
    /// found = read + skipped + pending, at every moment.
    public var isConsistent: Bool { found == read + skipped + pending }
}
