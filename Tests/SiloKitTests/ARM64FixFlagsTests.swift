import Foundation
import Testing
@testable import SiloKit

@Suite("Graphics proxies on an ARM64 Wine")
struct ARM64FixFlagsTests {
    @Test("an ARM64 launch turns the four proxy fixes off and keeps every other flag")
    func proxiesOff() {
        var flags = EnvFlags()
        flags.metalHUD = true
        flags.extra = ["FOO": "1"]
        #expect(flags.depthFix && flags.spiderMan2Fix && flags.unchartedFix && flags.forzaHorizon6Fix)   // defaults on

        let arm64 = flags.withoutARM64UnsupportedFixes
        #expect(!arm64.depthFix && !arm64.spiderMan2Fix && !arm64.unchartedFix && !arm64.forzaHorizon6Fix)
        var rest = arm64
        rest.depthFix = true; rest.spiderMan2Fix = true; rest.unchartedFix = true; rest.forzaHorizon6Fix = true
        #expect(rest == flags)   // nothing else changed
    }

    @Test("with the fixes off, no d3d11/d3d12 proxy override reaches a God of War launch")
    func noDepthFixOverride() {
        let flags = EnvFlags().withoutARM64UnsupportedFixes
        #expect(!DepthFix.applies(flags, gameExe: URL(fileURLWithPath: "/g/GoW.exe")))
    }
}
