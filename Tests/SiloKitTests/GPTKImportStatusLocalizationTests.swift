import Foundation
import Testing

/// The GPTK import status ("Imported GPTK-4.0_beta_4.") was a plain String, so it never reached the strings
/// table and stayed English in the Italian UI. Its keys must exist in both tables.
@Suite("GPTK import status is localized")
struct GPTKImportStatusLocalizationTests {
    private func table(_ lang: String) throws -> [String: String] {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Resources/\(lang).lproj/Localizable.strings")
        let dict = NSDictionary(contentsOf: url) as? [String: String]
        return try #require(dict)
    }

    @Test("Both import-status keys are translated into Italian and present in English")
    func keys() throws {
        let it = try table("it"), en = try table("en")
        #expect(it["Imported %@."] == "Importato %@.")
        #expect(it["Imported %@ — ⚠️ %@"] == "Importato %@ — ⚠️ %@")
        #expect(en["Imported %@."] != nil)
        #expect(en["Imported %@ — ⚠️ %@"] != nil)
    }
}
