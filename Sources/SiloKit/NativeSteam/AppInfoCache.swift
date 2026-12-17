import CryptoKit
import Foundation

/// Steam's local app-metadata cache, `<Steam>/appcache/appinfo.vdf`: one binary KeyValues tree per app (name,
/// supported OSes, depots, launch entries, Steam Cloud rules), as the client last received it from Steam's
/// servers. It is a cache — deleting it makes Steam download it again — which is also why an edit has to be
/// written the way Steam expects or the client throws the entry away and re-downloads it.
///
/// Layout (little-endian), versions 28 (`0x07564428`) and 29 (`0x07564429`):
/// - `u32 magic`, `u32 universe`; v29 then has `i64 offset` of a string table at the end of the file.
/// - entries until an app id of 0: `u32 appid`, `u32 size`, then `size` bytes = a 60-byte header
///   (`u32 state`, `u32 lastUpdated`, `u64 picsToken`, `20 sha1`, `u32 changeNumber`, `20 sha1 of the
///   KeyValues blob`) followed by the binary KeyValues of the app.
/// - v29 only: `u32 count` + `count` NUL-terminated key names; keys inside the blobs are `u32` indexes into it.
///
/// Version 30 (`0x0756442A`, macOS Steam client of 2026-12-14, measured 2026-12-17) splits the cache into 256
/// files, `appcache/appinfo/appinfo_00.vdf` … `appinfo_ff.vdf` (see `AppInfoStore`). Each one is a complete cache:
/// - a 44-byte header: `u32 magic`, `u32 universe`, `u32 shard index`, `u32 shard count` (256), `u32 app count`,
///   `u32 records size` (80 × apps), `u32 key count`, `u32 key table size`, `u32 data size`,
///   `u32 CRC-32 of records + key table`, `u32 CRC-32 of the header's first 40 bytes`;
/// - one 80-byte record per app: `u32 appid`, `u32 offset` and `u32 size` of its blob in the data section, then
///   68 bytes Silo keeps as they are (state, timestamps, token, the content hash Steam compares);
/// - the key table (NUL-terminated names, as in v29), then the data: per app, the SHA-1 of its KeyValues followed
///   by the KeyValues themselves, the apps back to back in record order.
///
/// Edits are surgical: only the replaced app is re-encoded, every other entry is copied byte for byte, and
/// the v29 string table is only ever appended to, so existing indexes stay valid.
/// (Format as documented by SteamDB; the same approach as mont127/Neutron's `appinfo_write.py`, Apache-2.0.)
public struct AppInfoCache: Sendable {
    public static let magicV28: UInt32 = 0x0756_4428
    public static let magicV29: UInt32 = 0x0756_4429
    public static let magicV30: UInt32 = 0x0756_442A
    static let headerSize = 60
    /// Byte offsets inside an app's 60-byte header.
    static let changeNumberOffset = 36
    static let blobSHA1Offset = 40

    public enum Failure: Error, Equatable {
        case unsupportedMagic(UInt32)
        case truncated(at: Int)
        case badTag(UInt8, at: Int)
        case badKeyIndex(UInt32)
        case appNotFound(UInt32)
        case badShard
    }

    /// One app's entry: its raw header (v28/v29: the 60 bytes before the KeyValues; v30: the record's 68 bytes after
    /// id, offset and size) and its KeyValues tree (the `appinfo` map and anything beside it).
    public struct App: Sendable, Equatable {
        public var appID: UInt32
        public var header: Data
        public var root: [BinaryKVEntry]

        public init(appID: UInt32, header: Data, root: [BinaryKVEntry]) {
            self.appID = appID
            self.header = header
            self.root = root
        }

        /// The `appinfo` map, where `common`, `config`, `depots`, `ufs` live.
        public var info: [BinaryKVEntry] {
            get { root.map("appinfo") ?? root }
            set {
                if root.index(of: "appinfo") != nil { root.set("appinfo", .map(newValue)) } else { root = newValue }
            }
        }

        /// v28/v29 headers only.
        public var changeNumber: UInt32 {
            get { header.readUInt32(at: AppInfoCache.changeNumberOffset) }
            set { header.writeUInt32(newValue, at: AppInfoCache.changeNumberOffset) }
        }
    }

    public let magic: UInt32
    public let universe: UInt32
    private(set) var strings: [String]
    private let data: Data
    /// (app id, byte range of the whole entry including the id and size words; v30: of the app's blob).
    private let slots: [(appID: UInt32, range: Range<Int>)]
    /// v30 only: each app's 80-byte record, in slot order, and the file's shard index and count.
    private let records: [Data]
    private let shardIndex: UInt32
    private let shardCount: UInt32

    public var appIDs: [UInt32] { slots.map(\.appID) }

    /// Keys inside the blobs are indexes into a key table (v29, v30), not inline strings (v28).
    private var keysByIndex: Bool { magic != Self.magicV28 }

    static let v30HeaderSize = 44
    static let v30RecordSize = 80

    public init(data: Data) throws {
        self.data = data
        var r = Reader(data: data, pos: 0)
        magic = try r.u32()
        universe = try r.u32()
        guard magic == Self.magicV28 || magic == Self.magicV29 || magic == Self.magicV30 else {
            throw Failure.unsupportedMagic(magic)
        }
        if magic == Self.magicV30 {
            shardIndex = try r.u32()
            shardCount = try r.u32()
            let count = Int(try r.u32())
            let recordsSize = Int(try r.u32())
            let keyCount = Int(try r.u32())
            let keysSize = Int(try r.u32())
            let dataSize = Int(try r.u32())
            let keysStart = Self.v30HeaderSize + recordsSize
            let dataStart = keysStart + keysSize
            guard recordsSize == count * Self.v30RecordSize, dataStart + dataSize == data.count else {
                throw Failure.badShard
            }
            var t = Reader(data: data, pos: keysStart)
            var strings: [String] = []
            strings.reserveCapacity(keyCount)
            for _ in 0..<keyCount { strings.append(try t.cString()) }
            guard t.pos == dataStart else { throw Failure.badShard }
            self.strings = strings
            var slots: [(UInt32, Range<Int>)] = [], records: [Data] = []
            for i in 0..<count {
                let at = Self.v30HeaderSize + i * Self.v30RecordSize
                let record = data.subdata(in: (data.startIndex + at)..<(data.startIndex + at + Self.v30RecordSize))
                let offset = Int(record.readUInt32(at: 4)), size = Int(record.readUInt32(at: 8))
                guard size >= 21, offset + size <= dataSize else { throw Failure.truncated(at: at) }
                slots.append((record.readUInt32(at: 0), (dataStart + offset)..<(dataStart + offset + size)))
                records.append(record)
            }
            self.slots = slots
            self.records = records
            return
        }
        shardIndex = 0
        shardCount = 0
        records = []
        var endOfApps = data.count
        var strings: [String] = []
        if magic == Self.magicV29 {
            let tableOffset = Int(try r.i64())
            var t = Reader(data: data, pos: tableOffset)
            let count = try t.u32()
            strings.reserveCapacity(Int(count))
            for _ in 0..<count { strings.append(try t.cString()) }
            endOfApps = tableOffset
        }
        self.strings = strings
        var slots: [(UInt32, Range<Int>)] = []
        while r.pos + 8 <= endOfApps {
            let start = r.pos
            let appID = try r.u32()
            if appID == 0 { break }
            let size = Int(try r.u32())
            let end = r.pos + size
            guard end <= endOfApps else { throw Failure.truncated(at: start) }
            slots.append((appID, start..<end))
            r.pos = end
        }
        self.slots = slots
    }

    public init(contentsOf url: URL) throws {
        try self.init(data: try Data(contentsOf: url))
    }

    /// The parsed entry for `appID`, or nil when the cache has no such app.
    public func app(_ appID: UInt32) throws -> App? {
        guard let i = slots.firstIndex(where: { $0.appID == appID }) else { return nil }
        let slot = slots[i]
        if magic == Self.magicV30 {
            var r = Reader(data: data, pos: slot.range.lowerBound + 20)
            return App(appID: appID, header: records[i].subdata(in: 12..<Self.v30RecordSize), root: try readMap(&r))
        }
        let headerStart = slot.range.lowerBound + 8
        let header = data.subdata(in: headerStart..<(headerStart + Self.headerSize))
        var r = Reader(data: data, pos: headerStart + Self.headerSize)
        let root = try readMap(&r)
        return App(appID: appID, header: header, root: root)
    }

    /// The whole file with `app` written in place of its old entry. The header's blob SHA-1 is recomputed: a
    /// stale one makes Steam decide the entry is corrupt and re-download it, which drops the edit.
    public func replacing(_ app: App) throws -> Data {
        guard let index = slots.firstIndex(where: { $0.appID == app.appID }) else {
            throw Failure.appNotFound(app.appID)
        }
        var copy = self
        let blob = copy.encodeMap(app.root)
        if magic == Self.magicV30 {
            var record = records[index]
            if app.header.count == Self.v30RecordSize - 12 { record.replaceSubrange(12..<Self.v30RecordSize, with: app.header) }
            var blobs = slots.map { data.subdata(in: $0.range) }
            blobs[index] = Data(Insecure.SHA1.hash(data: blob)) + blob
            var all = records
            all[index] = record
            return copy.assembleV30(records: all, blobs: blobs)
        }
        var header = app.header
        header.replaceSubrange(Self.blobSHA1Offset..<(Self.blobSHA1Offset + 20),
                               with: Data(Insecure.SHA1.hash(data: blob)))
        var entry = Data()
        entry.appendUInt32(app.appID)
        entry.appendUInt32(UInt32(header.count + blob.count))
        entry.append(header)
        entry.append(blob)

        var body = Data()
        for (i, slot) in slots.enumerated() {
            body.append(i == index ? entry : data.subdata(in: slot.range))
        }
        body.appendUInt32(0)
        return copy.assemble(body: body)
    }

    /// A brand-new cache file holding `apps` — used by tests to build fixtures, never against Steam's own file.
    /// v30: one shard (index 0 of 256); each app's header is its record's 68 bytes after id, offset and size.
    public static func encode(magic: UInt32 = magicV29, universe: UInt32 = 1, apps: [App]) -> Data {
        var cache = AppInfoCache(magic: magic, universe: universe)
        if magic == magicV30 {
            var records: [Data] = [], blobs: [Data] = []
            for app in apps {
                let blob = cache.encodeMap(app.root)
                var record = Data(count: v30RecordSize)
                record.writeUInt32(app.appID, at: 0)
                if app.header.count == v30RecordSize - 12 { record.replaceSubrange(12..<v30RecordSize, with: app.header) }
                records.append(record)
                blobs.append(Data(Insecure.SHA1.hash(data: blob)) + blob)
            }
            return cache.assembleV30(records: records, blobs: blobs)
        }
        var body = Data()
        for app in apps {
            let blob = cache.encodeMap(app.root)
            var header = app.header
            header.replaceSubrange(blobSHA1Offset..<(blobSHA1Offset + 20), with: Data(Insecure.SHA1.hash(data: blob)))
            body.appendUInt32(app.appID)
            body.appendUInt32(UInt32(header.count + blob.count))
            body.append(header)
            body.append(blob)
        }
        body.appendUInt32(0)
        return cache.assemble(body: body)
    }

    private init(magic: UInt32, universe: UInt32) {
        self.magic = magic
        self.universe = universe
        strings = []
        data = Data()
        slots = []
        records = []
        shardIndex = 0
        shardCount = magic == Self.magicV30 ? 256 : 0
    }

    /// A v30 shard from its records (offsets and sizes rewritten here) and blobs (SHA-1 + KeyValues), in order.
    private func assembleV30(records: [Data], blobs: [Data]) -> Data {
        var recordBytes = Data(), offset: UInt32 = 0
        for (record, blob) in zip(records, blobs) {
            var r = record
            r.writeUInt32(offset, at: 4)
            r.writeUInt32(UInt32(blob.count), at: 8)
            recordBytes.append(r)
            offset += UInt32(blob.count)
        }
        var keys = Data()
        for s in strings {
            keys.append(Data(s.utf8))
            keys.append(0)
        }
        var header = Data()
        for value in [magic, universe, shardIndex, shardCount, UInt32(records.count), UInt32(recordBytes.count),
                      UInt32(strings.count), UInt32(keys.count), offset] {
            header.appendUInt32(value)
        }
        header.appendUInt32(CRC32.checksum(recordBytes + keys))
        header.appendUInt32(CRC32.checksum(header))
        var out = header
        out.append(recordBytes)
        out.append(keys)
        for blob in blobs { out.append(blob) }
        return out
    }

    private func assemble(body: Data) -> Data {
        var out = Data()
        out.appendUInt32(magic)
        out.appendUInt32(universe)
        if magic == Self.magicV29 {
            out.appendInt64(Int64(out.count + 8 + body.count))
            out.append(body)
            out.appendUInt32(UInt32(strings.count))
            for s in strings {
                out.append(Data(s.utf8))
                out.append(0)
            }
        } else {
            out.append(body)
        }
        return out
    }

    // MARK: - KeyValues

    private func readKey(_ r: inout Reader) throws -> String {
        guard keysByIndex else { return try r.cString() }
        let index = try r.u32()
        guard Int(index) < strings.count else { throw Failure.badKeyIndex(index) }
        return strings[Int(index)]
    }

    private func readMap(_ r: inout Reader) throws -> [BinaryKVEntry] {
        var entries: [BinaryKVEntry] = []
        while true {
            let at = r.pos
            let tag = try r.u8()
            if tag == 0x08 { return entries }
            let key = try readKey(&r)
            let value: BinaryKV
            switch tag {
            case 0x00: value = .map(try readMap(&r))
            case 0x01: value = .string(try r.cString())
            case 0x02: value = .int32(Int32(bitPattern: try r.u32()))
            case 0x03: value = .float(Float(bitPattern: try r.u32()))
            case 0x04: value = .pointer(Int32(bitPattern: try r.u32()))
            case 0x05: value = .wideString(try r.cString())
            case 0x06: value = .color(Int32(bitPattern: try r.u32()))
            case 0x07: value = .uint64(try r.u64())
            case 0x0A: value = .int64(try r.i64())
            default: throw Failure.badTag(tag, at: at)
            }
            entries.append(BinaryKVEntry(key, value))
        }
    }

    private mutating func keyIndex(_ key: String) -> UInt32 {
        if let i = strings.firstIndex(of: key) { return UInt32(i) }
        strings.append(key)
        return UInt32(strings.count - 1)
    }

    private mutating func encodeMap(_ entries: [BinaryKVEntry]) -> Data {
        var out = Data()
        encode(entries, into: &out)
        out.append(0x08)
        return out
    }

    private mutating func encode(_ entries: [BinaryKVEntry], into out: inout Data) {
        for entry in entries {
            out.append(entry.value.tag)
            if keysByIndex {
                out.appendUInt32(keyIndex(entry.key))
            } else {
                out.append(Data(entry.key.utf8))
                out.append(0)
            }
            switch entry.value {
            case .map(let children):
                encode(children, into: &out)
                out.append(0x08)
            case .string(let s), .wideString(let s):
                out.append(Data(s.utf8))
                out.append(0)
            case .int32(let v), .pointer(let v), .color(let v):
                out.appendUInt32(UInt32(bitPattern: v))
            case .float(let v):
                out.appendUInt32(v.bitPattern)
            case .uint64(let v):
                out.appendUInt64(v)
            case .int64(let v):
                out.appendInt64(v)
            }
        }
    }
}

/// The CRC-32 (IEEE, zlib's) that guards a v30 shard's header and tables.
enum CRC32 {
    private static let table: [UInt32] = (0..<256).map { n in
        var c = UInt32(n)
        for _ in 0..<8 { c = c & 1 != 0 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
        return c
    }

    static func checksum(_ data: Data) -> UInt32 {
        var c: UInt32 = 0xFFFF_FFFF
        for byte in data { c = table[Int((c ^ UInt32(byte)) & 0xFF)] ^ (c >> 8) }
        return c ^ 0xFFFF_FFFF
    }
}

/// A bounds-checked little-endian cursor over the cache bytes.
private struct Reader {
    let data: Data
    var pos: Int

    mutating func take(_ n: Int) throws -> Data {
        guard pos >= 0, pos + n <= data.count else { throw AppInfoCache.Failure.truncated(at: pos) }
        defer { pos += n }
        return data.subdata(in: (data.startIndex + pos)..<(data.startIndex + pos + n))
    }

    mutating func u8() throws -> UInt8 { try take(1)[0] }
    mutating func u32() throws -> UInt32 { try take(4).readUInt32(at: 0) }
    mutating func u64() throws -> UInt64 {
        let d = try take(8)
        return UInt64(d.readUInt32(at: 0)) | (UInt64(d.readUInt32(at: 4)) << 32)
    }
    mutating func i64() throws -> Int64 { Int64(bitPattern: try u64()) }

    mutating func cString() throws -> String {
        guard let end = data[(data.startIndex + pos)...].firstIndex(of: 0) else {
            throw AppInfoCache.Failure.truncated(at: pos)
        }
        let s = String(decoding: data[(data.startIndex + pos)..<end], as: UTF8.self)
        pos = end - data.startIndex + 1
        return s
    }
}

extension Data {
    func readUInt32(at offset: Int) -> UInt32 {
        let base = startIndex + offset
        return UInt32(self[base]) | UInt32(self[base + 1]) << 8 | UInt32(self[base + 2]) << 16
            | UInt32(self[base + 3]) << 24
    }

    mutating func writeUInt32(_ value: UInt32, at offset: Int) {
        let base = startIndex + offset
        for i in 0..<4 { self[base + i] = UInt8(truncatingIfNeeded: value >> (8 * UInt32(i))) }
    }

    mutating func appendUInt32(_ value: UInt32) {
        for i in 0..<4 { append(UInt8(truncatingIfNeeded: value >> (8 * UInt32(i)))) }
    }

    mutating func appendUInt64(_ value: UInt64) {
        for i in 0..<8 { append(UInt8(truncatingIfNeeded: value >> (8 * UInt64(i)))) }
    }

    mutating func appendInt64(_ value: Int64) { appendUInt64(UInt64(bitPattern: value)) }
}
