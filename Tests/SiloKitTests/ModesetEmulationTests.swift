import Foundation
import Testing
@testable import SiloKit

/// `ModesetEmulation` outside the host: a game started from Steam for macOS through its own app gets the same
/// display-mode emulation, set once per prefix and skipped when `user.reg` already has it.
struct ModesetEmulationTests {
    private let wine = URL(fileURLWithPath: "/rt/bin/wine64")

    private func makePrefix(userReg: String?) throws -> URL {
        let prefix = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("me-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: prefix.appendingPathComponent("drive_c"),
                                                withIntermediateDirectories: true)
        if let userReg { try userReg.write(to: prefix.appendingPathComponent("user.reg"), atomically: true, encoding: .utf8) }
        return prefix
    }

    /// Wine's own spelling in `user.reg` (as measured in a bottle Silo's host had set up).
    private let setReg = """
        WINE REGISTRY Version 2
        [Software\\\\Wine\\\\X11 Driver] 1797067788
        #time=1dd8a1b54cb59a2
        "EmulateModeset"="y"

        [Volatile Environment] 1797030629
        """

    @Test func recognisesWinesOwnSpelling() {
        #expect(ModesetEmulation.isSet(userReg: setReg))
    }

    @Test func aValueUnderAnotherKeyOrSetToNoDoesNotCount() {
        #expect(!ModesetEmulation.isSet(userReg: ""))
        #expect(!ModesetEmulation.isSet(userReg: setReg.replacingOccurrences(of: "=\"y\"", with: "=\"n\"")))
        let otherKey = setReg.replacingOccurrences(of: "X11 Driver]", with: "Mac Driver]")
        #expect(!ModesetEmulation.isSet(userReg: otherKey))
        // Per-exe AppDefaults keys are a different key, not the prefix-wide one.
        let perExe = setReg.replacingOccurrences(of: "[Software\\\\Wine\\\\X11 Driver]",
                                                 with: "[Software\\\\Wine\\\\AppDefaults\\\\Game.exe\\\\X11 Driver]")
        #expect(!ModesetEmulation.isSet(userReg: perExe))
    }

    @Test func alreadySetRunsNoWineAtAll() async throws {
        let prefix = try makePrefix(userReg: setReg); defer { try? FileManager.default.removeItem(at: prefix) }
        let runner = FakeProcessRunner()
        let line = await ModesetEmulation.ensure(prefix: prefix, wine: wine, syncMode: .msync, runner: runner)
        #expect(runner.invocations.isEmpty)
        #expect(line.contains("already set"))
    }

    @Test func missingImportsTheKeyOnceAndCleansUp() async throws {
        let prefix = try makePrefix(userReg: "WINE REGISTRY Version 2\n"); defer { try? FileManager.default.removeItem(at: prefix) }
        let regFile = prefix.appendingPathComponent("drive_c/silo-modeset.reg")
        let written = LockedBox("")
        let runner = FakeProcessRunner()
        runner.onRun = { _ in written.set((try? String(contentsOf: regFile, encoding: .utf8)) ?? "") }
        let line = await ModesetEmulation.ensure(prefix: prefix, wine: wine, syncMode: .msync, runner: runner)
        #expect(runner.invocations.count == 1)
        #expect(runner.invocations.first?.arguments == ["regedit", "/S", "C:\\silo-modeset.reg"])
        #expect(runner.invocations.first?.environment["WINEPREFIX"] == prefix.path)
        #expect(written.value.hasPrefix("REGEDIT4"))
        #expect(written.value.contains("[HKEY_CURRENT_USER\\Software\\Wine\\X11 Driver]\r\n\"EmulateModeset\"=\"y\""))
        #expect(!FileManager.default.fileExists(atPath: regFile.path))
        #expect(line.contains("set now"))
    }

    @Test func aFailedImportIsReported() async throws {
        let prefix = try makePrefix(userReg: nil); defer { try? FileManager.default.removeItem(at: prefix) }
        let runner = FakeProcessRunner()
        runner.defaultResult = ProcessResult(exitCode: 1)
        let line = await ModesetEmulation.ensure(prefix: prefix, wine: wine, syncMode: .msync, runner: runner)
        #expect(line.contains("failed"))
    }
}
