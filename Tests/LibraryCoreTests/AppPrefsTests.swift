import Foundation
import Testing
import GRDB
@testable import LibraryCore

@Test func prefsLiveInDatabase() async throws {
    let lib = try LibraryDatabase()
    let q = SearchQuery(rules: [SearchRule(field: .author, op: .isEmpty)])
    try await lib.setPref("search.query", q)
    #expect(try await lib.pref("search.query", as: SearchQuery.self) == q)
    try await lib.setPref("search.query", Optional<SearchQuery>.none)
    #expect(try await lib.pref("search.query", as: SearchQuery.self) == nil)
    // valor ilegivel lanca em vez de virar "padrao" em silencio
    try await lib.db.write { d in
        try d.execute(sql: "INSERT INTO app_prefs(key,value,updated_at) VALUES('x','{lixo',datetime('now'))")
    }
    await #expect(throws: (any Error).self) { try await lib.pref("x", as: SearchQuery.self) }
}

/// Tema, fonte, automacao, pastas: saem do UserDefaults para app_prefs
/// (com os tipos certos), o banco ganha se ja tinha valor, e mudanca
/// feita depois chega ao banco.
@Test func syncPrefsMoveFromUserDefaultsToDatabase() async throws {
    let suite = "hbs-test-\(UUID().uuidString)"
    let ud = try #require(UserDefaults(suiteName: suite))
    defer { ud.removePersistentDomain(forName: suite) }
    ud.set("verde", forKey: "appTheme")
    ud.set(1, forKey: "uiFontSize")
    ud.set(0.3, forKey: "colSidebarFrac")
    ud.set(false, forKey: "auto.readSafariSession")
    ud.set(#"["/velho"]"#, forKey: "searchFolders") // formato mais antigo
    ud.set("ignorada", forKey: "localFolder")       // lista ja existe
    ud.set("author", forKey: "itemSort")
    let lib = try LibraryDatabase()
    try await lib.setPref("itemSort", "year") // banco ja tinha
    let store = PrefStore()
    try store.attach(lib.db, defaults: ud)
    #expect(store.get("appTheme", as: String.self) == "verde")
    #expect(store.get("uiFontSize", as: Int.self) == 1)
    #expect(store.get("colSidebarFrac", as: Double.self) == 0.3)
    #expect(store.get("auto.readSafariSession", as: Bool.self) == false)
    #expect(store.get("searchFolders", as: [String].self) == ["/velho"])
    #expect(store.get("itemSort", as: String.self) == "year")
    for k in PrefStore.legacyKeys + ["localFolder"] { #expect(ud.object(forKey: k) == nil, "\(k)") }

    store.set("uiFontSize", 2)
    store.flush()
    #expect(try await lib.pref("uiFontSize", as: Int.self) == 2)
    // pasta unica antiga vira a lista quando nao ha lista
    let ud2 = try #require(UserDefaults(suiteName: suite + "b"))
    defer { ud2.removePersistentDomain(forName: suite + "b") }
    ud2.set("/unica", forKey: "localFolder")
    let lib2 = try LibraryDatabase()
    let s2 = PrefStore()
    try s2.attach(lib2.db, defaults: ud2)
    #expect(s2.get("searchFolders", as: [String].self) == ["/unica"])
}

/// Opcoes antigas vao pro banco; o banco ganha se ja tinha valor.
@Test func prefsAdoptedFromOldStore() async throws {
    let old = SearchQuery(rules: [SearchRule(field: .title, op: .regex, value: "^rust")])
    let lib = try LibraryDatabase()
    try await lib.setPref("books.download", DownloadSettings(root: "/banco"))
    try await lib.adoptPrefs([
        "search.query": try JSONEncoder().encode(old),
        "books.download": try JSONEncoder().encode(DownloadSettings(root: "/velho")),
    ])
    #expect(try await lib.pref("search.query", as: SearchQuery.self) == old)
    #expect(try await lib.pref("books.download", as: DownloadSettings.self)?.root == "/banco")
}
