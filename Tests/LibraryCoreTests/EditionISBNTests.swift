import Foundation
import GRDB
import Testing
@testable import LibraryCore

// Wiley: o mesmo livro em tres formatos (validos)
private let hbk = "9781119805519", epdf = "9781119805533", epub = "9781119805526"

/// MOBI minimo (mesmo formato do LocalMetaExtraTests): EXTH com os campos dados.
private func syntheticMOBI(_ exth: [(Int, String)]) -> Data {
    func u32(_ v: Int) -> [UInt8] { [UInt8(v >> 24 & 0xFF), UInt8(v >> 16 & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)] }
    var ex: [UInt8] = []
    for (tag, s) in exth { ex += u32(tag) + u32(8 + s.utf8.count) + Array(s.utf8) }
    ex = Array("EXTH".utf8) + u32(12 + ex.count) + u32(exth.count) + ex
    while ex.count % 4 != 0 { ex.append(0) }
    let name = "Full Name"
    var r0 = [UInt8](repeating: 0, count: 16 + 232)
    func put(_ o: Int, _ b: [UInt8]) { r0.replaceSubrange(o ..< o + b.count, with: b) }
    put(16, Array("MOBI".utf8)); put(20, u32(232)); put(28, u32(65001))
    put(84, u32(r0.count + ex.count)); put(88, u32(name.utf8.count))
    put(108, u32(0xFFFF_FFFF)); put(128, u32(0x40))
    r0 += ex + Array(name.utf8)
    var head = [UInt8](repeating: 0, count: 78)
    head[77] = 1
    return Data(head + u32(86) + [0, 0, 0, 0] + r0)
}

/// Livro manual com um .mobi no disco; devolve (item, edicao).
private func bookWithFile(_ lib: LibraryDatabase, _ title: String, isbn13: String?,
                          exth: [(Int, String)]) async throws -> (Int64, Int64) {
    let iid = try await lib.addManualBook(title: title, authors: ["Ann"], isbn13: isbn13, format: "mobi")
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("hbs-isbn-\(UUID()).mobi")
    try syntheticMOBI([(503, title)] + exth).write(to: url)
    let eid = try await lib.db.write { d -> Int64 in
        try d.execute(sql: "UPDATE downloads SET local_path = ? WHERE item_id = ?", arguments: [url.path, iid])
        return try Int64.fetchOne(d, sql: "SELECT edition_id FROM items WHERE id = ?", arguments: [iid])!
    }
    return (iid, eid)
}

private func isbnsOf(_ lib: LibraryDatabase, _ eid: Int64) throws -> [String] {
    try lib.db.read { try String.fetchAll($0, sql: """
        SELECT isbn13 || ':' || kind || ':' || source FROM edition_isbns WHERE edition_id = ? ORDER BY isbn13
        """, arguments: [eid]) }
}

/// Banco antigo: o par principal vira linha da lista (com a fonte da
/// proveniencia); 10 sem par e 10 de outro livro viram linhas; lixo nao.
@Test func migrationBackfillsEditionISBNs() throws {
    let q = try DatabaseQueue()
    try Schema.migrator.migrate(q, upTo: "v23-reader-bookmarks")
    try q.write { d in
        try d.execute(sql: """
            INSERT INTO works(id, title) VALUES (1, 'W');
            INSERT INTO editions(id, work_id, isbn13, isbn10) VALUES
              (1, 1, '9781119805519', '1119805511'),
              (2, 1, NULL, '1119805511'),
              (3, 1, '9781119805533', '1492086894'),
              (4, 1, '123', NULL);
            INSERT INTO field_sources(subject, subject_id, field, source, at)
              VALUES ('edition', 1, 'isbn13', 'google_books', datetime('now'));
            """)
    }
    try Schema.migrator.migrate(q)
    let rows = try q.read { try String.fetchAll($0, sql: """
        SELECT edition_id || ':' || isbn13 || ':' || COALESCE(isbn10,'-') || ':' || kind || ':' || source
        FROM edition_isbns ORDER BY edition_id, isbn13
        """) }
    #expect(rows == [
        "1:9781119805519:1119805511:unknown:google_books",
        "2:9781119805519:1119805511:unknown:edicao",
        "3:9781119805533:1119805538:unknown:edicao",
        "3:9781492086895:1492086894:unknown:edicao",
    ])
}

/// So o bloco de ISBN do livro: anuncio de outro titulo longe dali fica fora;
/// conflito, invalido e numero solto nao dao nada.
@Test func fileCandidatesOfThisBookOnly() {
    let text = "ISBN: 978-1-119-80551-9 (hbk)\nISBN: 978-1-119-80553-3 (ePDF)\nISBN: 978-1-119-80552-6 (ePub)\n"
        + String(repeating: "texto do livro ", count: 60) + "\nTambem da serie: ISBN 978-1-617-29413-6"
    let ch = LocalMetadata.chooseISBN(LocalMetadata.candidates(inText: text), format: "pdf")
    #expect(ch.isbn13 == epdf)
    let mine = LocalMetadata.bookISBNs(ch)
    #expect(mine.map(\.isbn13) == [hbk, epdf, epub])
    #expect(mine.map(\.kind) == [.print, .ebook, .ebook])
    let conflict = LocalMetadata.chooseISBN(LocalMetadata.candidates(
        inText: "ISBN 978-1-492-08689-5\nISBN 978-1-492-09001-4"), format: "pdf")
    #expect(conflict.verdict == .conflict && LocalMetadata.bookISBNs(conflict).isEmpty)
    let loose = LocalMetadata.chooseISBN(LocalMetadata.candidates(inText: "Tel 978-1-492-08689-5"), format: "pdf")
    #expect(LocalMetadata.bookISBNs(loose).isEmpty)
}

/// Arquivo no disco: edicao sem ISBN ganha o principal do arquivo; edicao com
/// o impresso ganha o ebook; conflito nao grava nada. Busca e casamento
/// acham o livro pelo ISBN secundario.
@Test func collectsFileISBNsAndMatchesBySecondary() async throws {
    let lib = try LibraryDatabase()
    let both: [(Int, String)] = [(104, "\(hbk) (hardback)"), (104, "\(epub) (ePub)")]
    let (_, e1) = try await bookWithFile(lib, "Sem ISBN", isbn13: nil,
                                         exth: [(104, "\(hbk) (hardback)"), (104, "\(epdf) (ePDF)")])
    let (i2, e2) = try await bookWithFile(lib, "Com Impresso", isbn13: hbk, exth: both)
    let (_, e3) = try await bookWithFile(lib, "Conflito", isbn13: nil,
                                         exth: [(104, "9781492086895"), (104, "9781617294136")])
    let r = try lib.collectFileISBNs()
    #expect(r.files == 3 && r.primaries == 1)
    #expect(try isbnsOf(lib, e1) == ["\(hbk):print:arquivo", "\(epdf):ebook:arquivo"])
    #expect(try isbnsOf(lib, e2) == ["\(hbk):unknown:manual", "\(epub):ebook:arquivo"])
    #expect(try isbnsOf(lib, e3).isEmpty)
    let primary = try await lib.db.read { try String.fetchOne($0, sql: "SELECT isbn13 FROM editions WHERE id = ?",
                                                               arguments: [e1]) }
    #expect(primary == epdf)
    // de novo: nada novo
    #expect(try lib.collectFileISBNs().added == 0)
    // busca (FTS) pelo ISBN do ebook acha o livro cujo principal e o impresso
    let hits = try await lib.itemRows(search: "978-1-119-80552-6").map(\.id)
    #expect(hits.contains(i2))
    // casamento de edicao por qualquer ISBN da lista
    #expect(try await lib.editionIdByISBN(isbn13: epub, isbn10: nil) == e2)
    #expect(try await lib.editionId(workId: 0, isbn13: epub, isbn10: nil, publisher: nil, pubDate: nil) == e2)
    let ed = try await lib.editionInfo(itemId: i2)
    #expect(ed?.otherIsbns == "\(epub) (ebook)")
}

/// Fonte online: o 10 descartado do par e os ISBNs da lista entram, mas so
/// se o registro cita um ISBN que a edicao ja tem.
@Test func draftISBNsNeedAnAnchor() async throws {
    let lib = try LibraryDatabase()
    let iid = try await lib.addManualBook(title: "Livro", authors: [], isbn13: epdf)
    let eid = try await lib.db.read { try Int64.fetchOne($0, sql: "SELECT edition_id FROM items WHERE id = ?",
                                                         arguments: [iid])! }
    var d = EditionDraft()
    d.source = "google_books"
    d.isbn13 = epdf; d.isbn10 = "1119805511"   // 10 do impresso no mesmo volume
    d.normalizeISBNs()
    #expect(d.isbn10 == "1119805538" && d.isbns.map(\.isbn) == [hbk])
    var stranger = EditionDraft()
    stranger.isbn13 = "9781492086895"; stranger.isbns = [(epub, .ebook)]
    let n = try await lib.db.write { [d, stranger] db in
        (try LibraryDatabase.addDraftISBNs(db, editionId: eid, stranger),
         try LibraryDatabase.addDraftISBNs(db, editionId: eid, d))
    }
    #expect(n.0 == 0 && n.1 == 1)
    #expect(try isbnsOf(lib, eid) == ["\(hbk):print:google_books", "\(epdf):unknown:manual"])
    // pagina da editora: workExample com o tipo de cada formato
    let html = """
        <script type="application/ld+json">{"@type":"Book","name":"X","isbn":"\(hbk)","bookFormat":"Hardcover",
        "workExample":[{"@type":"Book","isbn":"\(epub)","bookFormat":"https://schema.org/EBook"}]}</script>
        """
    let m = PublisherMeta.parse(html, base: URL(string: "https://x.com/b")!)
    #expect(m.isbns.map(\.isbn) == [hbk, epub] && m.isbns.map(\.kind) == [.print, .ebook])
}
