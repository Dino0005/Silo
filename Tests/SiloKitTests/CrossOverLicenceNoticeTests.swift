import Foundation
import Testing
@testable import SiloKit

/// Every import from CrossOver first shows the licence notice (`crossOverLicenceConfirmation`); its words must be in
/// both tables, with the Italian the user chose (2026-12-27).
@Suite("CrossOver licence notice")
struct CrossOverLicenceNoticeTests {
    private func table(_ lang: String) throws -> [String: String] {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Resources/\(lang).lproj/Localizable.strings")
        return try #require(NSDictionary(contentsOf: url) as? [String: String])
    }

    @Test("The notice, its question and its button are translated")
    func translated() throws {
        let it = try table("it"), en = try table("en")
        let notice = "The import uses the files of your CrossOver installation and requires a valid CrossOver licence."
        #expect(it[notice] == "L'import usa i file della tua installazione CrossOver e richiede una licenza CrossOver valida.")
        #expect(it["Import from CrossOver?"] == "Importare da CrossOver?")
        #expect(it["Import"] == "Importa")
        for key in [notice, "Import from CrossOver?", "Import"] { #expect(en[key] != nil) }
    }

    @Test("An import waits for the OK: making the request runs nothing")
    @MainActor
    func waitsForTheOK() async {
        var ran = false
        let request = CrossOverImport { ran = true }
        #expect(!ran)
        await request.perform()
        #expect(ran)
    }
}
