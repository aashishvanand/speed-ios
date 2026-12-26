import Foundation
import Testing
@testable import CFSpeedKit

@Suite("Localization")
struct LocalizationTests {
    /// The engine's text is looked up in the app's String Catalog, but Xcode
    /// only collects the app's own strings into it.
    @Test("Every translatable string in the engine is in the app's catalog")
    func engineStringsAreInTheCatalog() throws {
        let package = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let catalogFile = package.appending(path: "../../App/Shared/Localizable.xcstrings").standardizedFileURL
        let catalog = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: catalogFile)) as? [String: Any])
        let entries = try #require(catalog["strings"] as? [String: Any])
        // "%lld%% of your %@ plan" → "* of your * plan"
        let keys = Set(entries.keys.map { $0.replacing(/%(lld|@)(%%)?/, with: "*") })

        // The literal, whose interpolations may hold calls one level deep.
        let literal = /String\(localized: "((?:\\\((?:[^()]|\([^()]*\))*\)|[^"\\])*)"/
        var found = 0
        let sources = package.appending(path: "Sources/CFSpeedKit")
        for file in try FileManager.default.contentsOfDirectory(at: sources, includingPropertiesForKeys: nil) where file.pathExtension == "swift" {
            let source = try String(contentsOf: file, encoding: .utf8)
            for match in source.matches(of: literal) {
                let key = String(match.1).replacing(/\\\((?:[^()]|\([^()]*\))*\)%?/, with: "*")
                found += 1
                #expect(keys.contains(key), "\(file.lastPathComponent): \(match.1)")
            }
            #expect(source.ranges(of: "String(localized: \"").count == source.matches(of: literal).count, "A string in \(file.lastPathComponent) that this test can't read")
        }
        #expect(found > 20)
    }

    /// Changing one breaks shortcuts that compare it, or readers of the CSV.
    @Test func exportNamesStayTheSame() {
        #expect([ConnectionType.wifi, .cellular, .wiredEthernet, .other, .unknown].map(\.exportName) == ["Wi-Fi", "Cellular", "Ethernet", "Other", "Unknown"])
        #expect([TestMode.full, .light, .singleConnection].map(\.exportName) == ["Full", "Light", "Single Connection"])
    }
}
