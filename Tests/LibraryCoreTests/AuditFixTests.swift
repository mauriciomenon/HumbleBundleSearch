import Foundation
import Testing
import GRDB
@testable import LibraryCore

private func tempDir() throws -> URL {
    let u = FileManager.default.temporaryDirectory
        .appendingPathComponent("hbs-audit-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
    return u
}

/// Dois setSource na mesma transacao: ao confirmar, a conexao volta a
/// fonte de ANTES (antes ficava presa na primeira desta transacao).
@Test func nestedSetSourceRestoresOuterSource() async throws {
    let lib = try LibraryDatabase()
    try await lib.db.write { try LibraryDatabase.putSource($0, "fora") }
    try await lib.db.write { d in
        try LibraryDatabase.setSource(d, "refinado: amazon")
        try LibraryDatabase.setSource(d, "manual")
    }
    #expect(try await lib.db.read { try LibraryDatabase.currentSource($0) } == "fora")
}

/// Valor visivel digitado pelo usuario nao e trocado pelas fontes, mesmo
/// sem candidato "manual" semeado (edicao durante o refineAll).
@Test func refineNeverOverwritesManualValue() async throws {
    let lib = try LibraryDatabase()
    let s = try await lib.upsertStore(name: "humble")
    let p = try await lib.upsertPurchase(Purchase(storeId: s, remoteKey: "k", title: "B"))
    var it = Item(purchaseId: p, remoteName: "Livro", machineName: "l")
    it.id = try await lib.upsertItem(it)
    var d = EditionDraft(); d.title = "Livro"; d.isbn13 = "9781805125068"; d.source = "openlibrary"
    try await lib.apply(d, to: it)
    let eid = try #require(try await lib.editionInfo(itemId: it.id!)?.id)
    try await lib.updateEdition(eid, publisher: "Minha Editora", pubDate: "", isbn13: "", isbn10: "",
                                pages: nil, place: "", language: "", kind: "digital")
    try await lib.db.write { d in
        for src in ["amazon", "google_books"] {
            try LibraryDatabase.putCandidate(d, .publisher, id: eid, source: src, value: "Outra")
        }
    }
    _ = try await lib.refine(editionId: eid)
    #expect(try await lib.editionInfo(itemId: it.id!)?.publisher == "Minha Editora")
}

/// Valor antigo da mesma fonte nao vota junto com a resposta nova dela;
/// paginas que as fontes "concordam" (margem de 10%) nao sao reescritas.
@Test func refinementDoesNotDoubleCountOrNudgePages() async throws {
    let c = { (s: String, v: String) in Refinement.Candidate(source: s, value: v) }
    // OL (0.5) + anterior OL (0.405) passava a Amazon (0.9) sozinha
    let a = Refinement.choose(.publisher, [c("openlibrary", "X Press"), c("anterior (openlibrary)", "X Press"),
                                           c("amazon", "Y Books")])
    #expect(a?.value == "Y Books")
    let lib = try LibraryDatabase()
    let s = try await lib.upsertStore(name: "humble")
    let p = try await lib.upsertPurchase(Purchase(storeId: s, remoteKey: "k", title: "B"))
    var it = Item(purchaseId: p, remoteName: "Livro", machineName: "l")
    it.id = try await lib.upsertItem(it)
    var d = EditionDraft(); d.title = "Livro"; d.isbn13 = "9780138050955"; d.pages = 480; d.source = "openlibrary"
    try await lib.apply(d, to: it)
    let eid = try #require(try await lib.editionInfo(itemId: it.id!)?.id)
    try await lib.db.write { d in
        try LibraryDatabase.putCandidate(d, .pages, id: eid, source: "openlibrary", value: "480")
        try LibraryDatabase.putCandidate(d, .pages, id: eid, source: "amazon", value: "448")
    }
    _ = try await lib.refine(editionId: eid)
    #expect(try await lib.editionInfo(itemId: it.id!)?.pages == 480)
}

@Test func corroborationSourceParsingFixes() async throws {
    // ISBN nao brasileiro: nao consulta e NAO conta como resposta
    await #expect(throws: BrasilAPI.NotApplicable.self) {
        _ = try await BrasilAPI.fetch(isbn: "9781593278557")
    }
    // separador de milhar nas paginas
    let html = """
        <span id="productTitle">Big Book</span>
        <div id="rpi-attribute-book_details-fiona_pages" class="x"><div class="a-section rpi-attribute-value"> <span>1,024 pages</span></div></div>
        """
    #expect(AmazonBooks.parseProduct(html)?.pages == 1024)
    // sufixo nao e sobrenome
    #expect(Refinement.authorKeys(#"["John Smith Jr."]"#) == ["smith"])
    #expect(Refinement.authorKeys(#"["John Smith Jr."]"#) != Refinement.authorKeys(#"["Bob Jones Jr."]"#))
}

@Test func csvImportSurvivesInfinityAndUnescapesFormulas() async throws {
    #expect(LibraryDatabase.cents(.infinity) == nil)
    #expect(LibraryDatabase.cents(.nan) == nil)
    #expect(LibraryDatabase.cents(19.99) == 1999)
    let lib = try LibraryDatabase()
    let csv = "title,remote_name,total\n'+1 Guide,'+1 Guide,inf\n"
    try await lib.importCSV(Data(csv.utf8))
    let name = try await lib.db.read { try String.fetchOne($0, sql: "SELECT remote_name FROM items") }
    #expect(name == "+1 Guide")
}

/// Voto do OpenLibrary vem do registro da EDIÇÃO: "How Linux Works" 3ª ed.
/// e 2020/390 páginas, não 2004 (1ª publicação da obra).
@Test func openLibraryEditionRecordIsEditionLevel() throws {
    let json = #"{"publishers":["No Starch Press"],"title":"How Linux Works","subtitle":"What Every Superuser Should Know","number_of_pages":390,"languages":[{"key":"/languages/eng"}],"publish_date":"Oct 2020","isbn_13":["9781718500402"]}"#
    let obj = try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
    let d = try #require(OpenLibrary.parseEdition(obj, isbn: "9781718500402"))
    #expect(d.pubDate == "2020" && d.pages == 390 && d.publisher == "No Starch Press")
    #expect(d.language == "eng" && d.authors.isEmpty && d.isbn13 == "9781718500402")
    #expect(OpenLibrary.parseEdition(["title": "X", "number_of_pages": 0], isbn: "9781718500402")?.pages == nil)
}

/// v17 descarta os votos de obra do OpenLibrary e a marca de "conferido",
/// sem tocar nos votos de outras fontes nem nos campos de obra.
@Test func migrationV17DropsWorkLevelOpenLibraryVotes() async throws {
    let lib = try LibraryDatabase()
    try await lib.db.write { d in
        for (f, s) in [("ano", "openlibrary"), ("páginas", "openlibrary"), ("ano", "amazon"), ("título", "openlibrary")] {
            try d.execute(sql: "INSERT INTO field_candidates(subject, subject_id, field, source, value, at) VALUES(?,?,?,?,?,datetime('now'))",
                          arguments: [f == "título" ? "work" : "edition", 1, f, s, "x"])
        }
        try d.execute(sql: "DELETE FROM grdb_migrations WHERE identifier = 'v17-drop-work-level-ol-votes'")
        try d.execute(sql: "INSERT INTO lookups(subject, subject_id, step, attempts, last_at, next_at) VALUES('edition', 1, 'corroborate', 1, datetime('now'), datetime('now','+90 days'))")
    }
    try Schema.migrator.migrate(lib.db)
    let left = try await lib.db.read { try Row.fetchAll($0, sql: "SELECT field, source FROM field_candidates ORDER BY 1, 2").map { "\($0["field"] as String)/\($0["source"] as String)" } }
    #expect(left == ["ano/amazon", "título/openlibrary"], "\(left)")
    #expect(try await lib.db.read { try Int.fetchOne($0, sql: "SELECT count(*) FROM lookups WHERE step='corroborate'") } == 0)
}

/// Origem dos dados: todos os campos aparecem (vazios sem valor), a origem
/// vem em texto legivel e as outras fontes que discordam sao listadas.
@Test func provenanceShowsEveryFieldWithCurrentValueAndOthers() async throws {
    #expect(LibraryDatabase.sourceLabel("anterior (openlibrary)") == "OpenLibrary")
    // data verdadeira: valor antigo existia ANTES da migracao; mesma fonte
    // repetindo o mesmo valor depois = confirmado nessa data
    let mig = "2026-10-11 04:43:30"
    #expect(LibraryDatabase.atLabel(source: "anterior (openlibrary)", at: mig, field: .publisher,
                                    current: "No Starch", candidate: nil) == "antes de 11/10/2026")
    #expect(LibraryDatabase.atLabel(source: "anterior (openlibrary)", at: mig, field: .publisher,
                                    current: "No Starch", candidate: ("No Starch", "2026-10-12 19:00:00"))
            == "confirmado em 12/10/2026")
    #expect(LibraryDatabase.atLabel(source: "anterior (openlibrary)", at: mig, field: .publisher,
                                    current: "No Starch", candidate: ("Outra", "2026-10-12 19:00:00"))
            == "antes de 11/10/2026")
    #expect(LibraryDatabase.atLabel(source: "google_books", at: "2026-10-13 09:01:02", field: .publisher,
                                    current: "X", candidate: nil) == "13/10/2026")
    #expect(LibraryDatabase.sourceLabel("refinado: amazon+google_books") == "Amazon + Google Books — concordam")
    #expect(LibraryDatabase.sourceLabel("refinado: amazon") == "Amazon — conferido")
    #expect(LibraryDatabase.sourceLabel("manual") == "Editado por você")
    #expect(LibraryDatabase.sourceLabel("desconhecida") == "origem não registrada")

    let lib = try LibraryDatabase()
    let s = try await lib.upsertStore(name: "humble")
    let p = try await lib.upsertPurchase(Purchase(storeId: s, remoteKey: "k", title: "B"))
    var it = Item(purchaseId: p, remoteName: "Livro", machineName: "l")
    it.id = try await lib.upsertItem(it)
    // sem edicao nenhuma: os 12 campos aparecem, todos sem dados
    let empty = try await lib.provenance(itemId: it.id!)
    #expect(empty.count == 12 && empty.allSatisfy { $0.value == nil && $0.source == nil })
    #expect(empty.map(\.field).starts(with: ["Título", "Subtítulo", "Autores", "Editora"]))

    var d = EditionDraft(); d.title = "Livro"; d.isbn13 = "9781805125068"; d.pages = 480
    d.source = "openlibrary"
    try await lib.apply(d, to: it)
    let eid = try #require(try await lib.editionInfo(itemId: it.id!)?.id)
    try await lib.db.write { d in
        try LibraryDatabase.putCandidate(d, .pages, id: eid, source: "amazon", value: "352")
        try LibraryDatabase.putCandidate(d, .pages, id: eid, source: "google_books", value: "482") // dentro da margem
    }
    let rows = try await lib.provenance(itemId: it.id!)
    let pages = try #require(rows.first { $0.field == "Páginas" })
    #expect(pages.value == "480")
    #expect(pages.source == "openlibrary")
    #expect(pages.others.map(\.source) == ["Amazon"], "\(pages.others)") // 482 ~ 480: concorda, nao aparece
    #expect(rows.first { $0.field == "Autores" }?.value == nil) // continua visivel, sem dado
    #expect(rows.first { $0.field == "ISBN-13" }?.value == "9781805125068")
}

/// "Nao achei" so vale quando nenhuma fonte falhou: Google sem cota + OL vazio
/// nao grava espera de 30 dias (Unreachable); fonte que nao se aplica nao conta
/// como falha; fonte que acha o livro ganha mesmo com outra falhando.
@Test func notFoundIsNotCachedWhenASourceFailed() async throws {
    struct Down: Error {}
    let empty: MetadataSources.Source = { _ in nil }
    let down: MetadataSources.Source = { _ in throw Down() }
    let na: MetadataSources.Source = { _ in throw BrasilAPI.NotApplicable() }
    let book: MetadataSources.Source = { _ in var d = EditionDraft(); d.title = "X"; return d }
    await #expect(throws: MetadataSources.Unreachable.self) {
        _ = try await MetadataSources.first([("google", down), ("ol", empty)], "q") { _ in true }
    }
    // todas responderam vazio (uma nao se aplica): "nao achei" de verdade
    let none = try await MetadataSources.first([("cbl", na), ("ol", empty)], "q") { _ in true }
    #expect(none == nil)
    let found = try await MetadataSources.first([("google", down), ("ol", book)], "q") { _ in true }
    #expect(found?.title == "X")
}

/// O OpenLibrary dizer "nao conheco" (passada de lugar/sumario) nao pode
/// esconder o livro da passada de sinopse, que depende do Google.
@Test func olOnlyMissDoesNotHideBookFromDescriptionPass() async throws {
    let lib = try LibraryDatabase()
    let s = try await lib.upsertStore(name: "humble")
    let p = try await lib.upsertPurchase(Purchase(storeId: s, remoteKey: "k", title: "B"))
    var it = Item(purchaseId: p, remoteName: "Livro", machineName: "l")
    it.id = try await lib.upsertItem(it)
    _ = try await lib.upsertDownload(Download(itemId: it.id!, format: "pdf"))
    var d = EditionDraft(); d.title = "Livro"; d.isbn13 = "9781805125068"; d.source = "openlibrary"
    try await lib.apply(d, to: it)
    // 1) passada so-OL: o OL nao conhece a edicao → espera SO do passo meta_ol
    _ = try await lib.enrichOpenLibrary(limit: 10, fetch: { _ in nil })
    let steps = try await lib.db.read { try String.fetchAll($0, sql: "SELECT step FROM lookups ORDER BY step") }
    #expect(!steps.contains("meta"), "\(steps)")
    // 2) passada de sinopse: o Google (agora) responde e a sinopse entra
    let n = try await lib.enrichDescriptions(limit: 10, isbnFetch: { _ in
        var x = EditionDraft(); x.description = "Sinopse do Google"; x.source = "google_books"; return x
    }, olFetch: { _ in nil })
    #expect(n == 1)
    #expect(try await lib.editionInfo(itemId: it.id!)?.description == "Sinopse do Google")
}

/// Google falhando na passada de sinopse nao grava a espera `meta`, mesmo com
/// o OpenLibrary respondendo vazio.
@Test func descriptionPassSkipsWaitWhenGoogleFailed() async throws {
    struct Down: Error {}
    let lib = try LibraryDatabase()
    let s = try await lib.upsertStore(name: "humble")
    let p = try await lib.upsertPurchase(Purchase(storeId: s, remoteKey: "k", title: "B"))
    var it = Item(purchaseId: p, remoteName: "Livro", machineName: "l")
    it.id = try await lib.upsertItem(it)
    _ = try await lib.upsertDownload(Download(itemId: it.id!, format: "pdf"))
    var d = EditionDraft(); d.title = "Livro"; d.isbn13 = "9781805125068"; d.source = "openlibrary"
    try await lib.apply(d, to: it)
    _ = try await lib.enrichDescriptions(limit: 10, isbnFetch: { _ in throw Down() }, olFetch: { _ in nil })
    #expect(try await lib.db.read { try Int.fetchOne($0, sql: "SELECT count(*) FROM lookups WHERE step='meta'") } == 0)
}

/// v18 limpa as esperas falsas; as de editora/capa ficam.
@Test func migrationV18ClearsFalseMissWaits() async throws {
    let lib = try LibraryDatabase()
    try await lib.db.write { d in
        for step in ["meta", "work_fill", "skeleton_upgrade", "publisher", "cover"] {
            try d.execute(sql: "INSERT INTO lookups(subject, subject_id, step, attempts, last_at, next_at) VALUES('item', 1, ?, 1, datetime('now'), datetime('now','+30 days'))", arguments: [step])
        }
        try d.execute(sql: "DELETE FROM grdb_migrations WHERE identifier = 'v18-clear-false-miss-waits'")
    }
    try Schema.migrator.migrate(lib.db)
    let left = try await lib.db.read { try String.fetchAll($0, sql: "SELECT step FROM lookups ORDER BY step") }
    #expect(left == ["cover", "publisher"], "\(left)")
}

/// "1920" (erro de digitacao copiado entre fontes) nao vence a Amazon (2020);
/// sem alternativa plausivel o ano e mantido.
@Test func implausibleYearDoesNotVote() {
    let c = { (s: String, v: String) in Refinement.Candidate(source: s, value: v) }
    let w = Refinement.choose(.year, [c("anterior (google_books)", "1920"), c("openlibrary", "1920"), c("amazon", "2020")])
    #expect(w?.value == "2020")
    #expect(Refinement.choose(.year, [c("openlibrary", "1920")])?.value == "1920")
}

/// relinkItems nao perde ISBN/idioma/local nem a sinopse/autores/serie da
/// obra que some, e recusa from == to.
@Test func relinkKeepsEditionFieldsAndAbsorbsWork() async throws {
    let lib = try LibraryDatabase()
    let w1 = try await lib.upsertWork(title: "Skel", subtitle: nil, language: nil, description: "Sinopse so da obra velha")
    let w2 = try await lib.upsertWork(title: "Livro Real", subtitle: nil, language: nil, description: nil)
    let skel = try await lib.insertEdition(Edition(workId: w1, publisher: nil, pubDate: nil, isbn10: "1593278551",
        isbn13: nil, pages: nil, place: "Sao Paulo", kind: "digital", language: "por", extras: nil))
    let keep = try await lib.insertEdition(Edition(workId: w2, publisher: "Pub", pubDate: "2020", isbn10: nil,
        isbn13: "9781593278557", pages: 10, place: nil, kind: "digital", language: nil, extras: nil))
    let s = try await lib.upsertStore(name: "humble")
    let p = try await lib.upsertPurchase(Purchase(storeId: s, remoteKey: "k", title: "B"))
    let item = try await lib.upsertItem(Item(purchaseId: p, remoteName: "Livro Real", machineName: "lr"))
    try await lib.db.write { try $0.execute(sql: "UPDATE items SET edition_id=? WHERE id=?", arguments: [skel, item]) }
    try await lib.relinkItems(fromEdition: skel, to: skel) // guard: nao apaga a si mesma
    #expect(try await lib.db.read { try Int.fetchOne($0, sql: "SELECT count(*) FROM editions WHERE id=?", arguments: [skel]) } == 1)
    try await lib.relinkItems(fromEdition: skel, to: keep)
    let (i10, lang, place, desc) = try await lib.db.read { d in
        let e = try Row.fetchOne(d, sql: "SELECT isbn10, language, place FROM editions WHERE id=?", arguments: [keep])!
        return (e["isbn10"] as String?, e["language"] as String?, e["place"] as String?,
                try String.fetchOne(d, sql: "SELECT description FROM works WHERE id=?", arguments: [w2]))
    }
    #expect(i10 == "1593278551" && lang == "por" && place == "Sao Paulo")
    #expect(desc == "Sinopse so da obra velha")
}

/// Digital nao casa com edicao impressa pelo mesmo ISBN; impressa so com impressa.
@Test func editionIdKeepsPrintAndDigitalApart() async throws {
    let lib = try LibraryDatabase()
    let w = try await lib.upsertWork(title: "T", subtitle: nil, language: nil, description: nil)
    let print = try await lib.insertEdition(Edition(workId: w, publisher: nil, pubDate: nil, isbn10: nil,
        isbn13: "9781593278557", pages: nil, place: nil, kind: "print", language: nil, extras: nil))
    #expect(try await lib.editionId(workId: w, isbn13: "9781593278557", isbn10: nil, publisher: nil, pubDate: nil, kind: "digital") == nil)
    #expect(try await lib.editionId(workId: w, isbn13: "9781593278557", isbn10: nil, publisher: nil, pubDate: nil, kind: "print") == print)
}

/// Refinar nunca tira autor (Amazon lista 2 de 3), mas formato "Sobrenome,
/// Nome" ainda vira "Nome Sobrenome".
@Test func refineNeverDropsAuthors() async throws {
    let lib = try LibraryDatabase()
    let s = try await lib.upsertStore(name: "humble")
    let p = try await lib.upsertPurchase(Purchase(storeId: s, remoteKey: "k", title: "B"))
    var it = Item(purchaseId: p, remoteName: "Livro", machineName: "l")
    it.id = try await lib.upsertItem(it)
    var d = EditionDraft(); d.title = "Livro"; d.isbn13 = "9781805128748"; d.source = "openlibrary"
    d.authors = ["Ana Souza", "Bia Lima", "Caio Reis"]
    try await lib.apply(d, to: it)
    let info = try #require(try await lib.editionInfo(itemId: it.id!))
    let wid = try await lib.db.read { try Int64.fetchOne($0, sql: "SELECT work_id FROM editions WHERE id=?", arguments: [info.id]) }!
    try await lib.db.write { d in
        try LibraryDatabase.putCandidate(d, .authors, id: wid, source: "amazon",
                                         value: #"["Ana Souza","Bia Lima"]"#)
    }
    _ = try await lib.refine(editionId: info.id!)
    let authors = try await lib.editionInfo(itemId: it.id!)?.authors ?? ""
    #expect(authors.contains("Caio Reis"), "\(authors)")
    // e a lista cortada (1 de 3) cresce de volta quando outra fonte tem os 3
    try await lib.db.write { d in
        try d.execute(sql: "DELETE FROM work_authors WHERE work_id=? AND author_id IN (SELECT id FROM authors WHERE name IN ('Bia Lima','Caio Reis'))", arguments: [wid])
        try LibraryDatabase.putCandidate(d, .authors, id: wid, source: "openlibrary",
                                         value: #"["Ana Souza","Bia Lima","Caio Reis"]"#)
    }
    _ = try await lib.refine(editionId: info.id!)
    let back = try await lib.editionInfo(itemId: it.id!)?.authors ?? ""
    #expect(back.contains("Bia Lima") && back.contains("Caio Reis"), "\(back)")
}

/// Exportar e importar de novo devolve o mesmo texto, inclusive "'=x" e "+1".
@Test func csvRoundTripKeepsFormulaLookingNames() async throws {
    let lib = try LibraryDatabase()
    let s = try await lib.upsertStore(name: "humble")
    let p = try await lib.upsertPurchase(Purchase(storeId: s, remoteKey: "k", title: "B"))
    for (n, m) in [("+1 Guide", "a"), ("'=Quoted", "b"), ("Normal", "c")] {
        _ = try await lib.upsertItem(Item(purchaseId: p, remoteName: n, machineName: m))
    }
    let csv = try await lib.exportCSV()
    let lib2 = try LibraryDatabase()
    try await lib2.importCSV(Data(csv.utf8))
    let names = try await lib2.db.read { try String.fetchAll($0, sql: "SELECT remote_name FROM items ORDER BY remote_name") }
    #expect(names == ["'=Quoted", "+1 Guide", "Normal"], "\(names) csv=\(csv)")
}

/// Nome limitado em BYTES (APFS: 255); "extensao" enorme nao e extensao.
@Test func sanitizeCapsUTF8Bytes() {
    let cjk = String(repeating: "書", count: 200) + ".pdf"   // 600+ bytes
    let s = LibraryDatabase.sanitize(cjk)
    #expect(s.utf8.count <= 240 && s.hasSuffix(".pdf"))
    let dotted = "Vol. " + String(repeating: "x", count: 300)
    #expect(LibraryDatabase.sanitize(dotted).utf8.count <= 240)
    #expect(LibraryDatabase.sanitize("Curto.pdf") == "Curto.pdf")
}

/// Arquivo ja no lugar certo fica; outro com o mesmo nome desejado ganha
/// "(2)" — antes o plano dava o nome dele ao outro e o Aplicar travava.
@Test func organizePlanDoesNotConflictWithStayingFile() throws {
    let root = try tempDir()
    defer { try? FileManager.default.removeItem(at: root) }
    let fm = FileManager.default
    try fm.createDirectory(at: root.appendingPathComponent("Pub"), withIntermediateDirectories: true)
    let x = root.appendingPathComponent("Pub/Foo.pdf").path
    let y = root.appendingPathComponent("Foo.pdf").path
    fm.createFile(atPath: x, contents: Data("x".utf8))
    fm.createFile(atPath: y, contents: Data("y".utf8))
    func src(_ path: String, _ id: Int64) -> OrganizeSource {
        OrganizeSource(path: path, downloadIds: [id], title: "Foo", authors: ["Ann"], publisher: "Pub",
                       year: "2020", isbn: "9781492077213", format: "pdf", bundle: "B",
                       originalName: "Foo.pdf", remoteName: "Foo")
    }
    let plan = BookOrganizer.plan([src(x, 1), src(y, 2)], root: root,
                                  options: OrganizeOptions(pattern: "{titulo}", byPublisher: true, keepName: []))
    #expect(BookOrganizer.validate(plan, root: root.path).isEmpty)
    #expect(plan.filter { $0.from != $0.to }.map(\.to) == [root.appendingPathComponent("Pub/Foo2.pdf").path])
}

/// ISBN com hifen na busca vira o token unico do indice; ISBN-10 tambem e
/// indexado quando ha 13.
@Test func searchByHyphenatedISBNAndISBN10() async throws {
    #expect(LibraryDatabase.ftsQuery("978-1-59327-584-6") == #""9781593275846"*"#)
    #expect(LibraryDatabase.ftsQuery("well-known") == #""well-known"*"#)
    let lib = try LibraryDatabase()
    let s = try await lib.upsertStore(name: "humble")
    let p = try await lib.upsertPurchase(Purchase(storeId: s, remoteKey: "k", title: "B"))
    var it = Item(purchaseId: p, remoteName: "Livro", machineName: "l")
    it.id = try await lib.upsertItem(it)
    var d = EditionDraft(); d.title = "Livro"; d.isbn13 = "9781593275846"; d.isbn10 = "1593275846"
    try await lib.apply(d, to: it)
    try await lib.rebuildFTS()
    let hits = try await lib.db.read { d in
        try ["978-1-59327-584-6", "1593275846"].map {
            try Int.fetchOne(d, sql: "SELECT count(*) FROM books_fts WHERE books_fts MATCH ?",
                             arguments: [LibraryDatabase.ftsQuery($0)!]) ?? 0
        }
    }
    #expect(hits == [1, 1])
}

/// Saida forcada no meio do guarda: o snapshot DESTE processo vira
/// NAO-CONFERIDO; o de outro processo nao e tocado.
@Test func forcedExitKeepsOwnSnapshotOnly() throws {
    let dir = try tempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let mine = LibraryDatabase.runSnapshotPrefix(pid: getpid()) + "a.sqlite"
    let other = LibraryDatabase.runSnapshotPrefix(pid: 1) + "b.sqlite"
    for n in [mine, other] { FileManager.default.createFile(atPath: dir.appendingPathComponent(n).path, contents: Data()) }
    LibraryDatabase.keepUncheckedSnapshots(in: dir)
    let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
    #expect(names.contains(other) && !names.contains(mine))
    #expect(names.contains { $0.hasPrefix("pre-enrich-NAO-CONFERIDO-") })
}

/// Restaurar de arquivo que sumiu (ou vazio) falha sem tocar na biblioteca.
@Test func restoreRefusesMissingOrEmptyCopy() async throws {
    let dir = try tempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let lib = try LibraryDatabase(path: dir.appendingPathComponent("lib.sqlite").path)
    let s = try await lib.upsertStore(name: "humble")
    let p = try await lib.upsertPurchase(Purchase(storeId: s, remoteKey: "k", title: "B"))
    _ = try await lib.upsertItem(Item(purchaseId: p, remoteName: "Livro", machineName: "l"))
    let missing = dir.appendingPathComponent("library-2026-01-01.sqlite")
    await #expect(throws: (any Error).self) { try await lib.restore(from: missing) }
    #expect(!FileManager.default.fileExists(atPath: missing.path))
    let empty = dir.appendingPathComponent("vazio.sqlite")
    try DatabaseQueue(path: empty.path).close()
    await #expect(throws: (any Error).self) { try await lib.restore(from: empty) }
    #expect(try await lib.db.read { try Int.fetchOne($0, sql: "SELECT count(*) FROM items") } == 1)
}

/// Guarda do app (escopo = o livro enriquecido): o usuario apagar OUTRO
/// livro enquanto isso nao e dano e nao e desfeito.
@Test func scopedGuardIgnoresUserChangesToOtherBooks() async throws {
    let dir = try tempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let lib = try LibraryDatabase(path: dir.appendingPathComponent("lib.sqlite").path)
    let s = try await lib.upsertStore(name: "humble")
    let p = try await lib.upsertPurchase(Purchase(storeId: s, remoteKey: "k", title: "B"))
    var ids: [Int64] = []
    for (n, isbn) in [("Um", "9781593278557"), ("Dois", "9781492077213")] {
        var it = Item(purchaseId: p, remoteName: n, machineName: n.lowercased())
        it.id = try await lib.upsertItem(it)
        var d = EditionDraft(); d.title = n; d.isbn13 = isbn
        try await lib.apply(d, to: it)
        ids.append(it.id!)
    }
    let other = ids[1]
    let r = try await lib.guarded(snapshotDir: dir, scopeItems: [ids[0]]) {
        try await lib.db.write { try $0.execute(sql: "DELETE FROM items WHERE id = ?", arguments: [other]) }
        return 1
    }
    #expect(r.damage.isClean)
    #expect(try await lib.db.read { try Int.fetchOne($0, sql: "SELECT count(*) FROM items") } == 1)
}

/// Revisao codex 2 (14/10): os tres bloqueios de liberar a v1.5.0.
@Test func fanaticalKeepsFormatOfAlreadyImportedFile() async throws {
    let json = """
    {"_id":"o1","date":"2024-08-19T12:00:00.000Z","items":[{"_id":"i1","name":"Cloud","type":"book",
     "downloads":[{"files":[{"_id":"f1","format":"pdf","md5":"m1"},{"_id":"f2","format":"pdf","md5":"m2"}]}]}]}
    """
    let order = try Fanatical.decodeOrder(Data(json.utf8))
    let lib = try LibraryDatabase()
    try await lib.importFanatical([order])
    // banco antigo (ordem da resposta): "pdf" era o f2, ja baixado
    try await lib.db.write { d in
        try d.execute(sql: "UPDATE downloads SET format = 'tmp' WHERE format = 'pdf'")
        try d.execute(sql: "UPDATE downloads SET format = 'pdf', local_path = 'f2.pdf' WHERE format = 'pdf 2'")
        try d.execute(sql: "UPDATE downloads SET format = 'pdf 2' WHERE format = 'tmp'")
    }
    try await lib.importFanatical([order])
    let rows = try await lib.db.read { d in
        try String.fetchAll(d, sql: """
            SELECT format || '|' || url || '|' || md5 || '|' || COALESCE(local_path, '-')
            FROM downloads ORDER BY format
            """)
    }
    #expect(rows == ["pdf|fanatical:o1/f2|m2|f2.pdf", "pdf 2|fanatical:o1/f1|m1|-"])

    // banco vindo do CSV (sem links): o sync completa as linhas, nao cria "pdf 3"
    try await lib.db.write { d in try d.execute(sql: "UPDATE downloads SET url = NULL") }
    try await lib.importFanatical([order])
    let fmts = try await lib.db.read { d in
        try String.fetchAll(d, sql: "SELECT format FROM downloads WHERE url IS NOT NULL ORDER BY format")
    }
    #expect(fmts == ["pdf", "pdf 2"])
}

@Test func authorMergeKeepsProvenanceRow() async throws {
    let lib = try LibraryDatabase()
    try await lib.db.write { d in
        try d.execute(sql: "INSERT INTO works(id, title) VALUES (1,'A')")
        try d.execute(sql: "INSERT INTO authors(id, name) VALUES (10,'Mikko Hypponen'),(11,'Mikko Hyppönen')")
        try d.execute(sql: "INSERT INTO work_authors(work_id, author_id, position) VALUES (1,10,0)")
        try d.execute(sql: """
            UPDATE field_sources SET source = 'manual', at = '2026-01-01'
            WHERE subject = 'work' AND subject_id = 1 AND field = 'autor'
            """)
    }
    let before = try await lib.db.read { d in
        try Int64.fetchOne(d, sql: "SELECT rowid FROM field_sources WHERE subject_id = 1 AND field = 'autor'")
    }
    #expect(try await lib.mergeFoldedAuthors() == 1)
    let after = try await lib.db.read { d in
        try String.fetchOne(d, sql: """
            SELECT rowid || '|' || source || '|' || at FROM field_sources
            WHERE subject_id = 1 AND field = 'autor'
            """)
    }
    #expect(after == "\(before ?? -1)|manual|2026-01-01") // desfazer casa por rowid
}

@Test func appleOneWordTitleDoesNotCountAsAsked() async throws {
    await #expect(throws: BrasilAPI.NotApplicable.self) {
        _ = try await AppleBooks.search(title: "Rust")
    }
    let apple: MetadataSources.Source = { try await AppleBooks.search(title: $0) }
    await #expect(throws: MetadataSources.Unreachable.self) {
        _ = try await MetadataSources.first([("apple", apple)], "Rust") { _ in true }
    }
}

/// Banco antigo: avulsos da Fanatical num "pedido de <data>" e capa so com
/// nome de arquivo. A migracao separa (como no Humble) sem perder arquivo.
@Test func fanaticalOrderPurchaseMigratesToOnePerProduct() throws {
    let q = try DatabaseQueue()
    try Schema.migrator.migrate(q, upTo: "v20-download-md5-trigger-no-conflict")
    try q.write { d in
        try d.execute(sql: """
            INSERT INTO stores(id, name) VALUES (1, 'fanatical'), (2, 'humble');
            INSERT INTO purchases(id, store_id, remote_key, title, purchased_at) VALUES
              (1, 1, 'fanatical:o1', 'Fanatical — pedido de 2024-11-25', '2024-11-25'),
              (2, 1, 'fanatical:o1:b1', 'C++ Bundle', '2024-11-25'),
              (3, 2, 'humblekey', 'Humble X', '2024-01-01');
            INSERT INTO items(id, purchase_id, remote_name, machine_name, extras) VALUES
              (10, 1, 'Advanced Python', 'fanatical:i1', '{"icon":"a.jpeg"}'),
              (11, 1, 'Black Friday Sale Wheel', 'fanatical:i2', '{"icon":"b.jpeg","type":"game"}'),
              (12, 2, 'Modern CMake', 'fanatical:n1', '{"icon":"https://x/c.jpg"}'),
              (13, 3, 'Humble Book', 'hb_book', NULL);
            INSERT INTO downloads(item_id, format, local_path) VALUES (10, 'pdf', '/x/a.pdf');
            """)
    }
    try Schema.migrator.migrate(q)
    let (titles, icons, file) = try q.read { d in
        (try String.fetchAll(d, sql: """
            SELECT p.title || '|' || i.remote_name FROM items i JOIN purchases p ON p.id = i.purchase_id
            ORDER BY i.id
            """),
         try String.fetchAll(d, sql: "SELECT json_extract(extras,'$.icon') FROM items WHERE extras IS NOT NULL ORDER BY id"),
         try String.fetchOne(d, sql: "SELECT local_path FROM downloads WHERE item_id = 10"))
    }
    #expect(titles == ["Advanced Python|Advanced Python", "Black Friday Sale Wheel|Black Friday Sale Wheel",
                       "C++ Bundle|Modern CMake", "Humble X|Humble Book"])
    #expect(icons == ["https://fanatical.imgix.net/product/original/a.jpeg",
                      "https://fanatical.imgix.net/product/original/b.jpeg", "https://x/c.jpg"])
    #expect(file == "/x/a.pdf")
    let old = try q.read { d in try Int.fetchOne(d, sql: "SELECT COUNT(*) FROM purchases WHERE remote_key = 'fanatical:o1'") }
    #expect(old == 0)
}

/// v22: a capa da EDICAO (a que a tela mostra) ganha a URL do CDN; v21 nao
/// aborta quando o item ja existe na compra nova (banco vindo de CSV).
@Test func fanaticalMigrationsFixEditionCoverAndSurviveCSVCollision() throws {
    let q = try DatabaseQueue()
    try Schema.migrator.migrate(q, upTo: "v20-download-md5-trigger-no-conflict")
    try q.write { d in
        try d.execute(sql: """
            INSERT INTO stores(id, name) VALUES (1, 'fanatical');
            INSERT INTO works(id, title) VALUES (1, 'W');
            INSERT INTO editions(id, work_id, extras) VALUES (5, 1, '{"cover":"a.jpeg"}');
            INSERT INTO edition_covers(edition_id, source, url) VALUES (5, 'store', 'a.jpeg');
            INSERT INTO purchases(id, store_id, remote_key, title) VALUES
              (1, 1, 'fanatical:o1', 'Fanatical — pedido'), (2, 1, 'fanatical:o1:i1', 'Livro');
            INSERT INTO items(id, purchase_id, edition_id, remote_name, machine_name) VALUES
              (10, 1, 5, 'Livro', 'fanatical:i1'), (11, 2, 5, 'Livro', 'fanatical:i1');
            INSERT INTO downloads(item_id, format, local_path) VALUES (10, 'pdf', '/x/a.pdf');
            """)
    }
    try Schema.migrator.migrate(q) // nao lanca
    let (cover, alt, file) = try q.read { d in
        (try String.fetchOne(d, sql: "SELECT json_extract(extras,'$.cover') FROM editions WHERE id = 5"),
         try String.fetchOne(d, sql: "SELECT url FROM edition_covers WHERE edition_id = 5"),
         try String.fetchOne(d, sql: "SELECT local_path FROM downloads WHERE item_id = 10"))
    }
    let cdn = "https://fanatical.imgix.net/product/original/a.jpeg"
    #expect(cover == cdn)
    #expect(alt == cdn)
    #expect(file == "/x/a.pdf") // item em conflito fica onde estava, com o arquivo
}

/// Item da Fanatical vindo de CSV (machine_name pelo titulo, na compra
/// antiga "pedido de"): o sync adota em vez de duplicar, e a compra antiga some.
@Test func fanaticalSyncAdoptsCSVItem() async throws {
    let lib = try LibraryDatabase()
    try await lib.db.write { d in
        try d.execute(sql: """
            INSERT INTO stores(id, name) VALUES (1, 'fanatical');
            INSERT INTO purchases(id, store_id, remote_key, title) VALUES (1, 1, 'fanatical:o1', 'Fanatical — pedido');
            INSERT INTO items(id, purchase_id, remote_name, machine_name) VALUES (10, 1, 'Livro', 'livro-csv');
            INSERT INTO downloads(item_id, format, local_path) VALUES (10, 'pdf', '/x/l.pdf');
            """)
    }
    let json = #"{"_id":"o1","date":"2024-01-01","items":[{"_id":"i1","name":"Livro","type":"book","downloads":[{"files":[{"_id":"f1","format":"pdf","md5":"m"}]}]}]}"#
    try await lib.importFanatical([try Fanatical.decodeOrder(Data(json.utf8))])
    let rows = try await lib.db.read { d in
        try String.fetchAll(d, sql: """
            SELECT i.id || '|' || p.title || '|' || dl.url || '|' || dl.local_path
            FROM items i JOIN purchases p ON p.id = i.purchase_id JOIN downloads dl ON dl.item_id = i.id
            """)
    }
    #expect(rows == ["10|Livro|fanatical:o1/f1|/x/l.pdf"])
    let legacy = try await lib.db.read { d in try Int.fetchOne(d, sql: "SELECT COUNT(*) FROM purchases WHERE remote_key = 'fanatical:o1'") }
    #expect(legacy == 0)
}

/// ⌘F "procurar na página": todas as ocorrências, sem acento nem caixa.
@Test func findInPageFindsEveryOccurrence() {
    let text = "Python e PYTHON; Pythön de novo"
    let hits = FindInPage.ranges(of: "python", in: text).map { String(text[$0]) }
    #expect(hits == ["Python", "PYTHON", "Pythön"])
    #expect(FindInPage.ranges(of: "  ", in: text).isEmpty)
    #expect(FindInPage.ranges(of: "rust", in: text).isEmpty)
}

/// Autor gravado com entidade HTML: decodifica, e junta com o nome certo.
@Test func authorWithHTMLEntitiesIsDecodedAndMerged() async throws {
    let lib = try LibraryDatabase()
    try await lib.db.write { d in
        try d.execute(sql: "INSERT INTO works(id, title) VALUES (1,'A'),(2,'B')")
        try d.execute(sql: """
            INSERT INTO authors(id, name) VALUES
              (10,'Rafał Świdziński'),(11,'Rafa&#322; &#346;widzi&#324;ski'),(12,'Tom O&#39;Neil')
            """)
        try d.execute(sql: "INSERT INTO work_authors(work_id, author_id, position) VALUES (1,10,0),(1,11,1),(2,12,0)")
        // livro da obra 2 no indice com o nome ainda errado
        try d.execute(sql: """
            INSERT INTO stores(id, name) VALUES (1, 'humble');
            INSERT INTO purchases(id, store_id, remote_key, title) VALUES (1, 1, 'k', 'B');
            INSERT INTO editions(id, work_id) VALUES (7, 2);
            INSERT INTO items(id, purchase_id, edition_id, remote_name, machine_name) VALUES (70, 1, 7, 'B', 'b');
            """)
    }
    try await lib.rebuildFTS()
    #expect(try await lib.mergeFoldedAuthors() == 1)
    let names = try await lib.db.read { d in
        try String.fetchAll(d, sql: "SELECT name FROM authors ORDER BY name")
    }
    #expect(names == ["Rafał Świdziński", "Tom O'Neil"])
    // o indice de busca acompanha o nome corrigido
    let hits = try await lib.db.read { d in
        try Int.fetchOne(d, sql: "SELECT COUNT(*) FROM books_fts WHERE author MATCH ?", arguments: ["\"O'Neil\""])
    }
    #expect(hits == 1) // antes da reindexacao o indice so tinha "O&#39;Neil"
}

/// Link assinado da Fanatical pedido na hora de cada transferencia: com 3
/// em paralelo, o 4o arquivo so e assinado depois que um terminou.
@Test func fanaticalLinkIsSignedWhenItsTransferStarts() async throws {
    final class Events: @unchecked Sendable {
        let lock = NSLock(); var all: [String] = []
        func add(_ s: String) { lock.lock(); all.append(s); lock.unlock() }
    }
    let json = #"{"_id":"o1","date":"2024-01-01","items":["#
        + (1...5).map { #"{"_id":"i\#($0)","name":"Livro \#($0)","type":"book","downloads":[{"files":[{"_id":"f\#($0)","format":"pdf","size":1}]}]}"# }
            .joined(separator: ",") + "]}"
    let lib = try LibraryDatabase()
    try await lib.importFanatical([try Fanatical.decodeOrder(Data(json.utf8))])
    let root = try tempDir()
    defer { try? FileManager.default.removeItem(at: root) }
    let ev = Events()
    _ = try await lib.downloadBooks(
        DownloadSettings(root: root.path, formats: ["pdf"]),
        fetch: { url in
            try await Task.sleep(for: .milliseconds(80))
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try Data("x".utf8).write(to: tmp)
            ev.add("done")
            return (tmp, HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        },
        refresh: { _ in },
        sign: { o, f in ev.add("sign"); return URL(string: "https://fan-dl.test/\(o)/\(f).pdf")! })
    let signs = ev.all.indices.filter { ev.all[$0] == "sign" }
    let firstDone = ev.all.firstIndex(of: "done") ?? -1
    #expect(signs.count >= 5)
    #expect(signs[3] > firstDone) // 4o assinado so depois de uma transferencia acabar
}

/// Revisao 16/10: edicao com a capa crua E a versao com CDN — a v22 colidia
/// no UNIQUE(edition_id,url) e o banco nao abria.
@Test func v22SurvivesCoverAlreadyOnCDN() throws {
    let q = try DatabaseQueue()
    try Schema.migrator.migrate(q, upTo: "v21-fanatical-like-humble")
    let cdn = "https://fanatical.imgix.net/product/original/a.jpeg"
    try q.write { d in
        try d.execute(sql: """
            INSERT INTO stores(id, name) VALUES (1, 'fanatical');
            INSERT INTO works(id, title) VALUES (1, 'W');
            INSERT INTO editions(id, work_id, extras) VALUES (5, 1, '{"cover":"a.jpeg"}');
            INSERT INTO edition_covers(edition_id, source, url, selected) VALUES (5, 'store', 'a.jpeg', 1);
            INSERT INTO edition_covers(edition_id, source, url, selected) VALUES (5, 'store', '\(cdn)', 0);
            INSERT INTO purchases(id, store_id, remote_key, title) VALUES (2, 1, 'fanatical:o1:i1', 'Livro');
            INSERT INTO items(id, purchase_id, edition_id, remote_name, machine_name) VALUES (11, 2, 5, 'Livro', 'fanatical:i1');
            """)
    }
    try Schema.migrator.migrate(q)
    let rows = try q.read { try Row.fetchAll($0, sql: "SELECT url, selected FROM edition_covers WHERE edition_id = 5") }
    #expect(rows.count == 1)
    #expect(rows.first?["url"] == cdn)
    #expect(rows.first?["selected"] == 1)
}

/// Red team 16/10: CSV nao troca o link de um download que ja tem link (o
/// download seguinte traria o arquivo de outro servidor); link vazio sim.
@Test func csvDoesNotReplaceExistingDownloadURL() async throws {
    let lib = try LibraryDatabase()
    let first = "store,remote_key,title,remote_name,machine_name,format,url\nhumble,k1,Livro,Livro,livro,pdf,https://cdn.humble.com/a.pdf\nhumble,k1,Livro,Livro,livro,epub,\n"
    try await lib.importCSV(Data(first.utf8))
    let evil = "store,remote_key,title,remote_name,machine_name,format,url\nhumble,k1,Livro,Livro,livro,pdf,https://evil.example/x.pdf\nhumble,k1,Livro,Livro,livro,epub,https://cdn.humble.com/a.epub\n"
    try await lib.importCSV(Data(evil.utf8))
    let urls = try await lib.db.read {
        try String.fetchAll($0, sql: "SELECT format || '=' || COALESCE(url,'nil') FROM downloads ORDER BY format")
    }
    #expect(urls == ["epub=https://cdn.humble.com/a.epub", "pdf=https://cdn.humble.com/a.pdf"])
}

/// Red team 16/10: upsert de compra sem data/valor/JSON (CSV) mantinha so o
/// titulo e apagava o resto que o sync tinha guardado.
@Test func purchaseUpsertKeepsSyncedFields() async throws {
    let lib = try LibraryDatabase()
    let s = try await lib.upsertStore(name: "humble")
    _ = try await lib.upsertPurchase(Purchase(storeId: s, remoteKey: "k", title: "B", purchasedAt: "2024-01-02",
                                              totalCents: 1500, currency: "USD", remotePayload: "{\"x\":1}"))
    _ = try await lib.upsertPurchase(Purchase(storeId: s, remoteKey: "k", title: "B novo"))
    let r = try await lib.db.read {
        try String.fetchOne($0, sql: "SELECT title||'|'||purchased_at||'|'||total_cents||'|'||currency||'|'||remote_payload FROM purchases")
    }
    #expect(r == "B novo|2024-01-02|1500|USD|{\"x\":1}")
}

/// Red team 16/10: buscas automaticas (pagina da editora, capa) nao vao a
/// rede local nem ao proprio Mac, nem por redirecionamento.
@Test func networkOnlyPublicHTTPS() {
    // formas alternativas de IP que o sistema aceita como loopback/privado
    for bad in ["https://127.1/", "https://2130706433/", "https://0x7f000001/", "https://0x7f.0.0.1/",
                "https://[::ffff:127.0.0.1]/", "https://[::ffff:10.0.0.1]/", "https://[fd00::1]/", "https://0.0.0.0/"] {
        #expect(!RateGate.isPublicHTTPS(URL(string: bad)!), "\(bad)")
    }
    for ok in ["https://covers.openlibrary.org/b/id/1-L.jpg", "https://www.packtpub.com/x", "https://8.8.8.8/",
               "https://abc1.de/", "https://cafe.de/", "https://1e100.net/", "https://[2606:4700::1111]/"] {
        #expect(RateGate.isPublicHTTPS(URL(string: ok)!), "\(ok)")
    }
    for bad in ["http://www.packtpub.com/x", "https://localhost/x", "https://127.0.0.1:8080/", "https://10.0.0.5/",
                "https://192.168.1.1/", "https://172.20.0.1/", "https://169.254.1.1/", "https://[::1]/",
                "https://printer.local/", "file:///etc/passwd"] {
        #expect(!RateGate.isPublicHTTPS(URL(string: bad)!), "\(bad)")
    }
}

/// Aba COMPRAS: os bundles de um pedido da Fanatical viram uma compra so;
/// na Humble cada compra e o proprio bundle. Lojas A→Z e Z→A.
@Test func ordersGroupBundlesAndStoresSortBothWays() async throws {
    let lib = try LibraryDatabase()
    let f = try await lib.upsertStore(name: "fanatical")
    let h = try await lib.upsertStore(name: "humble")
    for (k, t) in [("fanatical:o1:a", "Bundle A"), ("fanatical:o1:b", "Bundle B"), ("fanatical:o2:c", "Solo")] {
        _ = try await lib.upsertPurchase(Purchase(storeId: f, remoteKey: k, title: t, purchasedAt: "2024-11-25T10:00:00Z"))
    }
    _ = try await lib.upsertPurchase(Purchase(storeId: h, remoteKey: "gk1", title: "Humble X", purchasedAt: "2024-01-01"))

    let rows = try await lib.purchaseRows(sort: .store)
    let orders = OrderRow.group(rows)
    #expect(orders.count == 3)
    let o1 = try #require(orders.first { $0.id == "fanatical:o1" })
    #expect(o1.purchaseIds.count == 2 && o1.title == "Pedido de 2024-11-25")
    #expect(orders.first { $0.id == "fanatical:o2" }?.title == "Solo")
    #expect(orders.contains { $0.title == "Humble X" && $0.purchaseIds.count == 1 })
    // mesma chave em duas lojas (CSV) continua sendo duas compras
    let c1 = try await lib.upsertStore(name: "lojaA"), c2 = try await lib.upsertStore(name: "lojaB")
    _ = try await lib.upsertPurchase(Purchase(storeId: c1, remoteKey: "1", title: "A1"))
    _ = try await lib.upsertPurchase(Purchase(storeId: c2, remoteKey: "1", title: "B1"))
    #expect(OrderRow.group(try await lib.purchaseRows()).filter { $0.title == "A1" || $0.title == "B1" }.count == 2)

    #expect(try await lib.purchaseRows(sort: .store).first?.store == "fanatical")
    // lojas: fanatical, humble, lojaA, lojaB → Z→A comeca pela lojaB
    #expect(try await lib.purchaseRows(sort: .store, storesReversed: true).first?.store == "lojaB")
}


/// "pdf 2" e o 2o PDF do livro (chave interna), nao um formato; arquivo
/// repetido ganha o numero colado antes da extensao: livro2.pdf.
@Test func numberedFormatAndFileNames() {
    #expect(LibraryDatabase.baseFormat("pdf 2") == "pdf")
    #expect(LibraryDatabase.baseFormat("epub") == "epub")
    #expect(LibraryDatabase.baseFormat("pdf (hq)") == "pdf (hq)")
    #expect(LibraryDatabase.numbered("Livro Original.pdf", 2) == "Livro Original2.pdf")
    #expect(LibraryDatabase.numbered("semext", 3) == "semext3")
}


/// Red team 16/10 (3a): FQDN com ponto final nao escapa do filtro.
@Test func networkFilterTrailingDot() {
    #expect(!RateGate.isPublicHTTPS(URL(string: "https://localhost./x")!))
    #expect(!RateGate.isPublicHTTPS(URL(string: "https://printer.local./")!))
    #expect(RateGate.isPublicHTTPS(URL(string: "https://openlibrary.org./b")!))
}
