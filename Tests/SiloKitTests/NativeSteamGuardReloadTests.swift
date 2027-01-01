import Foundation
import Testing
@testable import SiloKit

@Suite("Native Steam guard reload")
struct NativeSteamGuardReloadTests {
    @Test("After an update the agent is taken out of launchd and registered again from its plist")
    func reloadArguments() {
        let plist = URL(fileURLWithPath: "/Users/u/Library/LaunchAgents/\(NativeSteamGuard.label).plist")
        let args = NativeSteamGuard.reloadArguments(uid: 501, plist: plist)
        #expect(args.first == "-c")
        #expect(args[1].contains(#"/bin/launchctl bootout "$1""#))
        #expect(args[1].contains(#"/bin/launchctl bootstrap "$2" "$3""#))
        // Bootout first, then bootstrap: the other way round would find the job still loaded.
        let script = args[1]
        #expect(script.range(of: "bootout")!.lowerBound < script.range(of: "bootstrap")!.lowerBound)
        #expect(Array(args.dropFirst(2)) == ["sh", "gui/501/\(NativeSteamGuard.label)", "gui/501", plist.path])
    }

    @Test("A bootstrap that fails while launchd is still removing the old job is retried, then gives up")
    func bootstrapRetried() throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        // A stand-in launchctl: bootout succeeds, bootstrap fails (EIO) the first `fails` times.
        let count = tmp.url.appendingPathComponent("count")
        func run(fails: Int) throws -> (status: Int32, bootstraps: Int) {
            try? FileManager.default.removeItem(at: count)
            let plist = URL(fileURLWithPath: "/p.plist")
            var script = NativeSteamGuard.reloadArguments(uid: 501, plist: plist)[1]
            script = script.replacingOccurrences(of: "sleep 1; ", with: "")
                .replacingOccurrences(of: "sleep 0.5", with: "true")
                .replacingOccurrences(of: "/bin/launchctl", with: "launchctl")
            let fake = """
            launchctl() { [ "$1" = bootout ] && return 0; n=$(cat '\(count.path)' 2>/dev/null || echo 0); \
            n=$((n+1)); echo $n > '\(count.path)'; [ $n -gt \(fails) ]; }
            """
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = ["-c", fake + "\n" + script, "sh", "t", "gui/501", plist.path]
            try process.run()
            process.waitUntilExit()
            let n = Int((try? String(contentsOf: count, encoding: .utf8))?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? "") ?? 0
            return (process.terminationStatus, n)
        }
        #expect(try run(fails: 0) == (0, 1))
        #expect(try run(fails: 3) == (0, 4))
        #expect(try run(fails: 20) == (1, 10))
    }
}
