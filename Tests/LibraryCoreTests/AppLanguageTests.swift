import Foundation
import Testing
@testable import LibraryCore

@Test func appLanguageOverrideRoundTrip() throws {
    let suite = "hbs.test.lang.\(UUID().uuidString)"
    let d = try #require(UserDefaults(suiteName: suite))
    defer { d.removePersistentDomain(forName: suite) }

    #expect(AppLanguage.selected(inAppDomain: d.persistentDomain(forName: suite)) == .system)
    AppLanguage.apply(.esAR, to: d)
    #expect(AppLanguage.selected(inAppDomain: d.persistentDomain(forName: suite)) == .esAR)
    AppLanguage.apply(.system, to: d)
    #expect(AppLanguage.selected(inAppDomain: d.persistentDomain(forName: suite)) == .system)
    // idioma desconhecido gravado por fora: trata como "seguir o sistema"
    #expect(AppLanguage.selected(inAppDomain: ["AppleLanguages": ["fr-FR"]]) == .system)
}
