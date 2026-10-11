import Foundation
import Testing
import GRDB
@testable import LibraryCore

private func sources(_ lib: LibraryDatabase, _ itemId: Int64) async throws -> [String: String] {
    Dictionary(uniqueKeysWithValues: try await lib.fieldSources(itemId: itemId).map { ($0.field, $0.source) })
}

@Test func provenanceRecordsSourcePerField() async throws {
    let lib = try LibraryDatabase()
    let s = try await lib.upsertStore(name: "humble")
    let p = try await lib.upsertPurchase(Purchase(storeId: s, remoteKey: "k", title: "B"))
    var it = Item(purchaseId: p, remoteName: "Go Book", machineName: "g", extras: #"{"payee":"O'Reilly"}"#)
    it.id = try await lib.upsertItem(it)
    var d = EditionDraft(); d.title = "Go Book"; d.authors = ["Ann"]; d.publisher = "O'Reilly Media"
    d.pubDate = "2022"; d.isbn13 = "9781492077213"; d.description = "sobre go"; d.source = "openlibrary"
    try await lib.apply(d, to: it)
    var src = try await sources(lib, it.id!)
    #expect(src["editora"] == "openlibrary")
    #expect(src["ano"] == "openlibrary")
    #expect(src["isbn13"] == "openlibrary")
    #expect(src["autor"] == "openlibrary")
    #expect(src["sinopse"] == "openlibrary")

    // edicao manual troca so o que mudou
    let eid = try #require(try await lib.editionInfo(itemId: it.id!)?.id)
    try await lib.updateEdition(eid, publisher: "O'Reilly Media", pubDate: "2023", isbn13: "",
                                isbn10: "", pages: 300, place: "", language: "", kind: "digital")
    src = try await sources(lib, it.id!)
    #expect(src["ano"] == "manual")
    #expect(src["páginas"] == "manual")
    #expect(src["editora"] == "openlibrary") // nao mudou, fonte fica

    // gravacao sem declarar fonte NAO herda a anterior
    try await lib.db.write { d in
        try d.execute(sql: "UPDATE editions SET place='Sebastopol' WHERE id=?", arguments: [eid])
    }
    src = try await sources(lib, it.id!)
    #expect(src["local"] == "desconhecida")
}

/// Fonte declarada numa transacao que falha some com o rollback.
@Test func provenanceSourceRollsBack() async throws {
    let lib = try LibraryDatabase()
    struct Boom: Error {}
    do {
        try await lib.db.write { d in
            try LibraryDatabase.setSource(d, "openlibrary")
            throw Boom()
        }
    } catch is Boom {}
    let left = try await lib.db.read { try LibraryDatabase.currentSource($0) }
    #expect(left == nil)
}
