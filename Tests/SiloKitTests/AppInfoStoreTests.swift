import CryptoKit
import Foundation
import Testing
@testable import SiloKit

/// The sharded cache of the macOS Steam client of 2026-12-14 (v30, `appcache/appinfo/appinfo_XX.vdf`), as measured
/// on 2026-12-17 against 256 real shards (452 apps).
enum ShardFixtures {
    /// A record's 68 bytes after id, offset and size, like a real one: 64, change number, last update, token, hash.
    static func recordTail(seed: UInt8) -> Data {
        var d = Data(count: 68)
        d.writeUInt32(64, at: 0)
        for i in 4..<68 { d[i] = seed &+ UInt8(i) }
        return d
    }

    static func shard(_ apps: [AppInfoCache.App]) -> Data {
        AppInfoCache.encode(magic: AppInfoCache.magicV30, apps: apps.enumerated().map { i, app in
            AppInfoCache.App(appID: app.appID, header: recordTail(seed: UInt8(i * 50)), root: app.root)
        })
    }

    /// The parts of a shard: header fields, records, key table, data.
    static func parts(_ d: Data) -> (count: Int, records: Data, keys: Data, blobs: Data) {
        let count = Int(d.readUInt32(at: 16)), recordsSize = Int(d.readUInt32(at: 20)), keysSize = Int(d.readUInt32(at: 28))
        let records = d.subdata(in: 44..<(44 + recordsSize))
        let keys = d.subdata(in: (44 + recordsSize)..<(44 + recordsSize + keysSize))
        return (count, records, keys, d.subdata(in: (44 + recordsSize + keysSize)..<d.count))
    }
}

@Suite("AppInfoCache v30 shards")
struct AppInfoShardTests {
    @Test("CRC-32 is zlib's (the check value of \"123456789\")")
    func crc() {
        #expect(CRC32.checksum(Data("123456789".utf8)) == 0xCBF4_3926)
        #expect(CRC32.checksum(Data()) == 0)
    }

    @Test("A shard reads back what was written, with Steam's header, CRCs, offsets and per-app SHA-1")
    func roundTrip() throws {
        let data = ShardFixtures.shard([AppInfoFixtures.tekken, AppInfoFixtures.tlou])
        #expect(data.readUInt32(at: 0) == AppInfoCache.magicV30)
        #expect(data.readUInt32(at: 12) == 256)
        let p = ShardFixtures.parts(data)
        #expect(p.count == 2 && p.records.count == 160)
        #expect(data.readUInt32(at: 36) == CRC32.checksum(p.records + p.keys))
        #expect(data.readUInt32(at: 40) == CRC32.checksum(data.subdata(in: 0..<40)))
        #expect(Int(data.readUInt32(at: 32)) == p.blobs.count)
        // Each blob: SHA-1 of the KeyValues, then the KeyValues; the second app starts where the first ends.
        let size0 = Int(p.records.readUInt32(at: 8))
        #expect(p.records.readUInt32(at: 84) == UInt32(size0))
        #expect(p.blobs.subdata(in: 0..<20) == Data(Insecure.SHA1.hash(data: p.blobs.subdata(in: 20..<size0))))

        let cache = try AppInfoCache(data: data)
        #expect(cache.magic == AppInfoCache.magicV30)
        #expect(cache.appIDs == [1_778_820, 2_531_310])
        let tekken = try #require(try cache.app(1_778_820))
        #expect(tekken.root == AppInfoFixtures.tekken.root)
        #expect(tekken.header == ShardFixtures.recordTail(seed: 0))
        #expect(try cache.app(2_531_310)?.root == AppInfoFixtures.tlou.root)
        #expect(try cache.app(42) == nil)
    }

    @Test("Re-writing an unchanged app reproduces the shard byte for byte")
    func identity() throws {
        let data = ShardFixtures.shard([AppInfoFixtures.tekken, AppInfoFixtures.tlou, AppInfoFixtures.dualBuild])
        let cache = try AppInfoCache(data: data)
        for id in cache.appIDs { #expect(try cache.replacing(try #require(try cache.app(id))) == data) }
    }

    @Test("Replacing one app keeps the others' blobs and records, moves the offsets and refreshes hashes and CRCs")
    func surgicalReplace() throws {
        let original = ShardFixtures.shard([AppInfoFixtures.tekken, AppInfoFixtures.tlou])
        let cache = try AppInfoCache(data: original)
        var tekken = try #require(try cache.app(1_778_820))
        tekken.info.editMap("common") { $0.setString("brandNewKey", "a value that makes the blob longer") }
        let rewritten = try cache.replacing(tekken)

        let after = try AppInfoCache(data: rewritten)
        #expect(try after.app(1_778_820)?.info.map("common")?.string("brandNewKey") == "a value that makes the blob longer")
        #expect(try after.app(1_778_820)?.header == ShardFixtures.recordTail(seed: 0))
        #expect(try after.app(2_531_310)?.root == AppInfoFixtures.tlou.root)
        let before = ShardFixtures.parts(original), now = ShardFixtures.parts(rewritten)
        // The untouched app's blob is copied as it was, at its new offset; its record differs only there.
        let oldSize0 = Int(before.records.readUInt32(at: 8)), newSize0 = Int(now.records.readUInt32(at: 8))
        #expect(newSize0 > oldSize0)
        #expect(now.records.readUInt32(at: 84) == UInt32(newSize0))
        #expect(now.blobs.subdata(in: newSize0..<now.blobs.count) == before.blobs.subdata(in: oldSize0..<before.blobs.count))
        #expect(now.records.subdata(in: 88..<160) == before.records.subdata(in: 88..<160))
        // The new key is appended: the old table is a prefix of the new one.
        #expect(now.keys.prefix(before.keys.count) == before.keys)
        #expect(now.blobs.subdata(in: 0..<20) == Data(Insecure.SHA1.hash(data: now.blobs.subdata(in: 20..<newSize0))))
        #expect(rewritten.readUInt32(at: 36) == CRC32.checksum(now.records + now.keys))
        #expect(rewritten.readUInt32(at: 40) == CRC32.checksum(rewritten.subdata(in: 0..<40)))
    }

    @Test("A shard whose sizes don't add up is refused")
    func rejectsInconsistentShard() {
        var data = ShardFixtures.shard([AppInfoFixtures.tekken])
        data.append(0)
        #expect(throws: AppInfoCache.Failure.badShard) { try AppInfoCache(data: data) }
    }
}

@Suite("AppInfoStore")
struct AppInfoStoreTests {
    /// Two shards: TEKKEN 8 + TLOU II in `appinfo_00.vdf`, the dual-build game in `appinfo_01.vdf`.
    func shardFolder(_ tmp: TempDir, root: String = "Steam") throws -> URL {
        let folder = try tmp.makeDir("\(root)/appcache/appinfo")
        try ShardFixtures.shard([AppInfoFixtures.tekken, AppInfoFixtures.tlou])
            .write(to: folder.appendingPathComponent("appinfo_00.vdf"))
        try ShardFixtures.shard([AppInfoFixtures.dualBuild]).write(to: folder.appendingPathComponent("appinfo_01.vdf"))
        return folder
    }

    @Test("The shard folder wins over a leftover appinfo.vdf; without either there is no cache")
    func location() throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let appcache = try tmp.makeDir("Steam/appcache")
        #expect(AppInfoStore.location(appCache: appcache) == nil)
        #expect(throws: AppInfoStore.Failure.noCache) { try AppInfoStore(steamRoot: tmp.url.appendingPathComponent("Steam")) }
        try AppInfoFixtures.cacheData([AppInfoFixtures.tlou]).write(to: appcache.appendingPathComponent("appinfo.vdf"))
        #expect(AppInfoStore.location(appCache: appcache)?.lastPathComponent == "appinfo.vdf")
        try FileManager.default.createDirectory(at: appcache.appendingPathComponent("appinfo"), withIntermediateDirectories: true)
        #expect(AppInfoStore.location(appCache: appcache)?.lastPathComponent == "appinfo.vdf")   // empty folder: still the file
        _ = try shardFolder(tmp)
        #expect(AppInfoStore.location(appCache: appcache)?.lastPathComponent == "appinfo")
    }

    @Test("Every shard's apps are found, and an edit rewrites only the shard that holds the app")
    func editsOneShard() throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let folder = try shardFolder(tmp)
        let other = try Data(contentsOf: folder.appendingPathComponent("appinfo_01.vdf"))
        var store = try AppInfoStore(steamRoot: tmp.url.appendingPathComponent("Steam"))
        #expect(store.isSharded)
        #expect(Set(store.appIDs) == [1_778_820, 2_531_310, 203_160])
        #expect(try store.app(203_160)?.root == AppInfoFixtures.dualBuild.root)
        var tekken = try #require(try store.app(1_778_820))
        tekken.info.editMap("common") { $0.setString("oslist", "windows,macos") }
        try store.replace(tekken)
        #expect(store.hasChanges)
        #expect(try store.write() == 1)
        #expect(try Data(contentsOf: folder.appendingPathComponent("appinfo_01.vdf")) == other)
        let reread = try AppInfoStore(at: folder)
        #expect(try reread.app(1_778_820)?.info.map("common")?.string("oslist") == "windows,macos")
        #expect(try reread.app(2_531_310)?.root == AppInfoFixtures.tlou.root)
        #expect(throws: AppInfoCache.Failure.appNotFound(42)) {
            var s = reread
            try s.replace(AppInfoCache.App(appID: 42, header: Data(), root: []))
        }
    }

    @Test("A backup copies the whole shard folder once")
    func backUp() throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let folder = try shardFolder(tmp)
        let store = try AppInfoStore(at: folder)
        let backup = tmp.url.appendingPathComponent("bk/appinfo.orig")
        try store.backUp(to: backup)
        #expect(AppInfoStore.shardURLs(in: backup).map(\.lastPathComponent) == ["appinfo_00.vdf", "appinfo_01.vdf"])
        try Data("changed".utf8).write(to: folder.appendingPathComponent("appinfo_01.vdf"))
        try store.backUp(to: backup)   // already there: kept as it was
        #expect(try Data(contentsOf: backup.appendingPathComponent("appinfo_01.vdf"))
                == ShardFixtures.shard([AppInfoFixtures.dualBuild]))
    }

    @Test("The guard's protection works on a sharded cache and backs up the shards first")
    func protectsShardedCache() throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let steam = tmp.url.appendingPathComponent("Steam")
        let folder = try shardFolder(tmp)
        try tmp.write("Steam/steamapps/appmanifest_1778820.acf", "\"AppState\" { \"appid\" \"1778820\" }")
        let original = try Data(contentsOf: folder.appendingPathComponent("appinfo_00.vdf"))
        let installer = NativeSteamInstaller(steamRoot: steam, backupDir: tmp.url.appendingPathComponent("bk"),
                                             isSteamRunning: { false })
        let results = try installer.protectInstalledWindowsGames()
        #expect(results[1_778_820]?.changed == true)
        #expect(try installer.installedWindowsGameIDs() == [1_778_820])
        let tekken = try #require(try installer.appInfo().app(1_778_820))
        #expect(tekken.info.map("common")?.string("oslist") == "windows,macos")
        #expect(tekken.info.map("config")?.map("launch")?.map("9000")?.string("executable") == "../Silo Runtime/silo-launch")
        #expect(try Data(contentsOf: installer.originalShardsBackupURL.appendingPathComponent("appinfo_00.vdf")) == original)
        #expect(try installer.protectInstalledWindowsGames().isEmpty)   // already protected: nothing written
        let lists = try installer.windowsGameIDsInCache()
        #expect(Set(lists.windowsBuild) == [1_778_820, 2_531_310, 203_160])
    }

    @Test("Restoring from a v29 backup into a sharded cache puts the content back and keeps the shard's record")
    func restoresAcrossLayouts() throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let steam = tmp.url.appendingPathComponent("Steam")
        _ = try shardFolder(tmp)
        let pristine = tmp.url.appendingPathComponent("pristine.vdf")
        try AppInfoFixtures.cacheData([AppInfoFixtures.tlou]).write(to: pristine)
        let installer = NativeSteamInstaller(steamRoot: steam, backupDir: tmp.url.appendingPathComponent("bk"),
                                             isSteamRunning: { false })
        try installer.patch([.init(appID: 2_531_310)])
        #expect(try installer.appInfo().app(2_531_310)?.info.map("config")?.map("launch")?.map("9000") != nil)
        #expect(try installer.restoreOriginal([2_531_310], from: pristine) == [2_531_310])
        let tlou = try #require(try installer.appInfo().app(2_531_310))
        #expect(tlou.root == AppInfoFixtures.tlou.root)
        #expect(tlou.header == ShardFixtures.recordTail(seed: 50))
    }

    @Test("The Windows Steam reader finds a game's launch entries in a shard folder")
    func windowsLaunchesFromShards() throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        _ = try shardFolder(tmp)
        let steam = tmp.url.appendingPathComponent("Steam")
        #expect(SteamAppInfo.windowsLaunches(steamRoot: steam, appID: 2_531_310).map(\.executable)
                == ["launcher.exe", "tlou-ii.exe"])
        #expect(SteamAppInfo.windowsLaunch(steamRoot: steam, appID: 203_160)?.executable == "TombRaider.exe")
        #expect(SteamAppInfo.windowsLaunches(steamRoot: steam, appID: 42).isEmpty)
    }
}

@Suite("AppInfoStore on a real sharded Steam cache (opt-in)")
struct AppInfoRealShardsTests {
    static let path = ProcessInfo.processInfo.environment["SILO_REAL_APPINFO_SHARDS"]

    @Test("Every shard parses, and re-writing each unchanged app reproduces its shard byte for byte",
          .enabled(if: path != nil))
    func realShards() throws {
        let store = try AppInfoStore(at: URL(fileURLWithPath: try #require(Self.path)))
        #expect(store.isSharded)
        #expect(!store.appIDs.isEmpty)
        for file in AppInfoStore.shardURLs(in: store.location) {
            let data = try Data(contentsOf: file)
            let cache = try AppInfoCache(data: data)
            for id in cache.appIDs {
                #expect(try cache.replacing(try #require(try cache.app(id))) == data, "\(file.lastPathComponent) app \(id)")
            }
        }
    }
}
