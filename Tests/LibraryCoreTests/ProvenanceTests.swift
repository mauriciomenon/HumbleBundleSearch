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

/// Um livro por inteiro: edicao pelo titulo, sinopse pelo ISBN, autor
/// pela busca da obra, capa pela pagina da editora — e o retorno diz o
/// que mudou e de onde veio, sem "desconhecida".
@Test func enrichBookRunsAllStepsWithSources() async throws {
    let lib = try LibraryDatabase()
    let s = try await lib.upsertStore(name: "humble")
    let p = try await lib.upsertPurchase(Purchase(storeId: s, remoteKey: "k", title: "B"))
    let id = try await lib.upsertItem(Item(purchaseId: p, remoteName: "Learning Go", machineName: "lg",
        extras: #"{"payee":"O'Reilly"}"#))
    _ = try await lib.upsertDownload(Download(itemId: id, format: "pdf"))
    let changed = try #require(try await lib.enrichBook(id,
        fetch: { title, _ in
            var d = EditionDraft(); d.title = "Learning Go"; d.publisher = "O'Reilly Media"
            d.pubDate = "2021"; d.isbn13 = "9781492077213"; d.source = "openlibrary"
            // titulo sozinho nao traz autor: a etapa de obra completa
            return title.lowercased().contains("learning go") ? d : nil
        },
        isbnFetch: { _ in
            var d = EditionDraft(); d.title = "Learning Go"; d.authors = ["Jon Bodner"]
            d.description = "Go idiomatico"; d.source = "google_books"
            return d
        },
        olFetch: { _ in nil },
        pubFetch: { _ in PublisherMeta.Result(cover: "https://cdn.oreilly.com/x.jpg") }))
    let bySource = Dictionary(changed.map { ($0.field, $0.source) }, uniquingKeysWith: { a, _ in a })
    #expect(bySource["editora"] == "openlibrary")
    #expect(bySource["isbn13"] == "openlibrary")
    #expect(bySource["sinopse"] == "google_books")
    #expect(bySource["autor"] == "google_books")
    #expect(!changed.contains { $0.source == "desconhecida" }, "\(changed)")
    let info = try #require(try await lib.editionInfo(itemId: id))
    #expect(info.authors == "Jon Bodner")
    #expect(try await lib.enrichBook(9999) == nil)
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

/// A desfeita do guarda devolve tambem a fonte anterior do campo: o
/// registro de proveniencia sobrescreve a linha (subject, id, campo), e
/// essa troca precisa entrar no undo log.
@Test func guardRevertRestoresPreviousFieldSource() async throws {
    let lib = try LibraryDatabase()
    let s = try await lib.upsertStore(name: "humble")
    let p = try await lib.upsertPurchase(Purchase(storeId: s, remoteKey: "k", title: "B"))
    var it = Item(purchaseId: p, remoteName: "Go", machineName: "g")
    it.id = try await lib.upsertItem(it)
    var d = EditionDraft(); d.title = "Go"; d.publisher = "Packt"; d.source = "openlibrary"
    try await lib.apply(d, to: it)
    let eid = try #require(try await lib.editionInfo(itemId: it.id!)?.id)
    try await lib.startUndoLog()
    try await lib.db.write { d in
        try LibraryDatabase.setSource(d, "google_books")
        try d.execute(sql: "UPDATE editions SET publisher=? WHERE id=?", arguments: ["Errada", eid])
    }
    #expect(try await lib.fieldSources(itemId: it.id!).first { $0.field == "editora" }?.source == "google_books")
    _ = try await lib.revertUndoLog()
    try await lib.stopUndoLog()
    #expect(try await lib.editionInfo(itemId: it.id!)?.publisher == "Packt")
    #expect(try await lib.fieldSources(itemId: it.id!).first { $0.field == "editora" }?.source == "openlibrary")
}
