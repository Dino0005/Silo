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
}
