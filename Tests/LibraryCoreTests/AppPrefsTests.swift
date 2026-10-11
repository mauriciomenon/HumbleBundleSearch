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
