import Foundation
import Testing
@testable import SiloKit

@Suite("Steam launch options for Silo's games")
struct SteamLaunchOptionsTests {
    @Test("Everything up to %command% goes, the game's own arguments stay")
    func cleaned() {
        #expect(SteamLaunchOptions.cleaned("NOTPROTON_FEXMAC=1 %command%") == "")
        #expect(SteamLaunchOptions.cleaned("/usr/bin/env NOTPROTON_PLUGIN_LIBS=/lib/libhud.dylib HUD=1 %command% -dx11")
                == "-dx11")
        #expect(SteamLaunchOptions.cleaned(#"sh -c 'exe=$1 dir=$2; exec "$@"' sh '/g/Mod.bat' '' %COMMAND%  -skipintro "#)
                == "-skipintro")
        // Nothing before %command%, or no %command%: left alone.
        #expect(SteamLaunchOptions.cleaned("%command% -dx11") == nil)
        #expect(SteamLaunchOptions.cleaned("  %command%") == nil)
        #expect(SteamLaunchOptions.cleaned("-dx11 -windowed") == nil)
        #expect(SteamLaunchOptions.cleaned("") == nil)
    }

    @Test("Launch options are read from localconfig.vdf, quotes unescaped")
    func readsLocalConfig() {
        let text = #"""
        "UserLocalConfigStore"
        {
            "Software"
            {
                "Valve"
                {
                    "Steam"
                    {
                        "apps"
                        {
                            "2591280"
                            {
                                "LaunchOptions"     "NOTPROTON_FEXMAC=1 %command%"
                            }
                            "1778820"
                            {
                                "LastPlayed"        "1796248682"
                            }
                            "228980"
                            {
                                "LaunchOptions"     "sh -c \"x\" %command% -dx11"
                            }
                        }
                    }
                }
            }
        }
        """#
        let options = SteamLaunchOptions.launchOptions(localConfigVDF: text)
        #expect(options == [2591280: "NOTPROTON_FEXMAC=1 %command%", 228980: #"sh -c "x" %command% -dx11"#])
    }

    @Test("Only Silo's games with something before %command% change")
    func changes() {
        let options: [UInt32: String] = [1: "A=1 %command% -x", 2: "B=2 %command%", 3: "%command% -y", 4: "C=3 %command%"]
        let changes = SteamLaunchOptions.changes(options: options, games: [1, 3, 4])
        #expect(changes.map(\.appID) == [1, 4])
        #expect(changes.map(\.to) == ["-x", ""])
        #expect(changes.first?.from == "A=1 %command% -x")
    }

    @Test("The script sets each game's options through Steam, quotes escaped")
    func script() {
        let js = SteamLaunchOptions.script([(appID: 7, to: #"-name "a b""#), (appID: 8, to: "")])
        #expect(js.contains(#"[7,"-name \"a b\""]"#))
        #expect(js.contains(#"[8,""]"#))
        #expect(js.contains("SteamClient.Apps.SetAppLaunchOptions(id, o)"))
    }
}
