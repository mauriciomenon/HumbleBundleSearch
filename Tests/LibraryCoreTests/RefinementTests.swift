import Foundation
import Testing
import GRDB
@testable import LibraryCore

private func c(_ s: String, _ v: String) -> Refinement.Candidate { .init(source: s, value: v) }

/// Fonte com erro alto nao decide sozinha: o titulo de TRABALHO do
/// OpenLibrary perde para a loja + catalogo; concordando, o texto vem do
/// catalogo; manual sempre vence; CAIXA ALTA nunca e o texto exibido.
@Test func refinementChoosesByAgreementAndReliability() {
    let w = Refinement.choose(.title, [c("openlibrary", "Unlocking Creativity with Azure OpenAI"),
                                       c("humble", "Azure OpenAI Essentials")])
    #expect(w?.value == "Azure OpenAI Essentials")
    // mesmo livro: texto do catalogo (Google), nao o "…, 3E" da loja
    let w2 = Refinement.choose(.title, [c("humble", "Python Cookbook, 3E"),
                                        c("google_books", "Python Cookbook"),
                                        c("openlibrary", "Python cookbook")])
    #expect(w2?.value == "Python Cookbook")
    #expect(w2?.sources.count == 3)
    // editora: OL sozinho (edicao holandesa) perde para Amazon + CBL
    let p = Refinement.choose(.publisher, [c("openlibrary", "De Arbeiderspers"),
                                           c("amazon", "Companhia das Letras"),
                                           c("brasilapi:cbl", "Companhia das Letras")])
    #expect(p?.value == "Companhia das Letras")
    // manual vence qualquer consenso
    let m = Refinement.choose(.year, [c("google_books", "2021"), c("amazon", "2021"), c("manual", "2019")])
    #expect(m?.value == "2019")
    // caixa alta da loja nao e exibida quando ha outro texto no grupo
    let s = Refinement.choose(.title, [c("humble", "HIGH-PERFORMANCE WEB APPS WITH FASTAPI"),
                                       c("openlibrary", "High Performance Web Apps with FastAPI")])
    #expect(s?.value == "High Performance Web Apps with FastAPI")
    // autores: Amazon so com papel Autor; CBL lista tradutores — concordam
    let a = Refinement.choose(.authors, [c("amazon", #"["George Orwell"]"#),
                                         c("brasilapi:cbl", #"["George Orwell","Alexandre Hubner"]"#)])
    #expect(Refinement.authorList(a?.value ?? "") == ["George Orwell"])
}

@Test func amazonProductPageParses() {
    let html = """
        <span id="productTitle" class="a-size-large">  1984 - Tradução de Alexandre Hubner e Heloisa Jahn </span>
        <span class="author notFaded" data-width=""><a class="a-link-normal" href="/x">George Orwell</a>
        <span class="contribution" spacing="none"><span class="a-color-secondary">(Autor),</span></span></span>
        <span class="author notFaded" data-width=""><a class="a-link-normal" href="/y">Heloisa Jahn</a>
        <span class="contribution" spacing="none"><span class="a-color-secondary">(Tradutor)</span></span></span>
        <div id="rpi-attribute-book_details-isbn13" class="x"><div class="a-section rpi-attribute-value"> <span>978-8535914849</span></div></div>
        <div id="rpi-attribute-book_details-publisher" class="x"><div class="a-section rpi-attribute-value"> <span>Companhia das Letras</span></div></div>
        <div id="rpi-attribute-book_details-publication_date" class="x"><div class="a-section rpi-attribute-value"> <span>21 julho 2009</span></div></div>
        <div id="rpi-attribute-book_details-fiona_pages" class="x"><div class="a-section rpi-attribute-value"> <span>416 páginas</span></div></div>
        """
    let d = AmazonBooks.parseProduct(html)
    #expect(d?.title == "1984")
    #expect(d?.authors == ["George Orwell"])
    #expect(d?.isbn13 == "9788535914849")
    #expect(d?.publisher == "Companhia das Letras")
    #expect(d?.pubDate == "2009")
    #expect(d?.pages == 416)
    #expect(d?.source == "amazon")
    #expect(AmazonBooks.splitTitle("Azure OpenAI Essentials: A practical guide").0 == "Azure OpenAI Essentials")
}

@Test func brasilAPIParses() {
    let json = #"{"isbn":"9788535914849","title":"1984","subtitle":null,"authors":["George Orwell"],"publisher":"Companhia das Letras","synopsis":"Distopia.","year":2009,"page_count":416,"location":"São Paulo, SP","provider":"cbl"}"#
    let d = BrasilAPI.parse(Data(json.utf8))
    #expect(d?.source == "brasilapi:cbl")
    #expect(d?.publisher == "Companhia das Letras")
    #expect(d?.pubDate == "2009")
    #expect(d?.pages == 416)
    // CBL: subtitulo junto do titulo e 0 = paginas desconhecidas
    let cbl = #"{"title":"Entendendo algoritmos: um guia ilustrado","authors":[],"publisher":"Novatec Editora","page_count":0,"provider":"cbl"}"#
    let e = BrasilAPI.parse(Data(cbl.utf8))
    #expect(e?.title == "Entendendo algoritmos")
    #expect(e?.subtitle == "um guia ilustrado")
    #expect(e?.pages == nil)
    // livro brasileiro: OL devolve o original ingles; Amazon + CBL concordam
    let pub = Refinement.choose(.publisher, [c("openlibrary", "O'Reilly"), c("amazon", "Novatec"),
                                             c("brasilapi:cbl", "Novatec Editora")])
    #expect(pub?.value.hasPrefix("Novatec") == true)
    let t = Refinement.choose(.title, [c("openlibrary", "Fluent Python"), c("amazon", "Python Fluente"),
                                       c("brasilapi:cbl", "Python fluente")])
    #expect(t?.value.lowercased() == "python fluente")
}

/// Amazon (15 s por chamada) tem teto por rodada: passado o teto, a fonte
/// e pulada e o livro segue corroborado pelas outras.
@Test func corroborateCapsAmazonPerRun() async throws {
    let lib = try LibraryDatabase()
    let s = try await lib.upsertStore(name: "humble")
    for i in 0..<3 {
        let p = try await lib.upsertPurchase(Purchase(storeId: s, remoteKey: "k\(i)", title: "B\(i)"))
        var it = Item(purchaseId: p, remoteName: "Livro \(i)", machineName: "l\(i)")
        it.id = try await lib.upsertItem(it)
        var d = EditionDraft(); d.title = "Livro \(i)"; d.source = "openlibrary"
        d.isbn13 = ["9781805125068", "9781492077213", "9781098101602"][i]
        try await lib.apply(d, to: it)
    }
    final class Count: @unchecked Sendable { var n = 0 }
    let amazon = Count(), other = Count()
    let n = try await lib.corroborate(limit: 5, sources: [
        ("amazon", { _ in amazon.n += 1; return nil }),
        ("openlibrary", { _ in other.n += 1; return nil }),
    ], budget: ["amazon": 1])
    #expect(n == 3)
    #expect(amazon.n == 1)
    #expect(other.n == 3)
}

/// Fluxo inteiro sem rede: livro com titulo de trabalho do OpenLibrary e
/// editora errada; a corroboracao (fontes falsas) e o refinamento corrigem;
/// edicao manual depois nao e desfeita por nova rodada.
@Test func corroborateAndRefineFixVisibleData() async throws {
    let lib = try LibraryDatabase()
    let s = try await lib.upsertStore(name: "humble")
    let p = try await lib.upsertPurchase(Purchase(storeId: s, remoteKey: "k", title: "B"))
    var it = Item(purchaseId: p, remoteName: "Azure OpenAI Essentials", machineName: "az",
                  extras: #"{"payee":"Packt"}"#)
    it.id = try await lib.upsertItem(it)
    var d = EditionDraft(); d.title = "Unlocking Creativity with Azure OpenAI"
    d.isbn13 = "9781805125068"; d.publisher = "Packt Publishing, Limited"; d.pubDate = "2025"
    d.source = "openlibrary"
    try await lib.apply(d, to: it)
    // so local: a loja (Humble) vence o titulo de trabalho do OL
    _ = try await lib.refineAll()
    #expect(try await lib.editionInfo(itemId: it.id!)?.workTitle == "Azure OpenAI Essentials")

    // rede (falsa): Amazon e Google concordam em ano e paginas
    func src(_ name: String, _ year: String, _ pages: Int) -> (name: String, fetch: LibraryDatabase.ISBNSource) {
        (name, { isbn in
            var x = EditionDraft(); x.title = "Azure OpenAI Essentials"; x.isbn13 = isbn
            x.pubDate = year; x.pages = pages; x.source = name; x.authors = ["Amit Mukherjee"]
            return x
        })
    }
    let n = try await lib.corroborate(limit: 5, sources: [src("amazon", "2024", 368), src("google_books", "2024", 370)])
    #expect(n == 1)
    let info = try #require(try await lib.editionInfo(itemId: it.id!))
    #expect(info.pubDate?.hasPrefix("2024") == true, "\(info.pubDate ?? "-")")
    #expect(info.pages == 370 || info.pages == 368)
    #expect(info.authors == "Amit Mukherjee")
    // nao corrobora de novo antes do prazo
    #expect(try await lib.corroborate(limit: 5, sources: [src("amazon", "2024", 368)]) == 0)

    // edicao manual vence as fontes na proxima rodada
    let eid = try #require(info.id)
    try await lib.updateEdition(eid, publisher: "Packt Publishing", pubDate: "2023", isbn13: "",
                                isbn10: "", pages: nil, place: "", language: "", kind: "digital")
    _ = try await lib.refineAll()
    #expect(try await lib.editionInfo(itemId: it.id!)?.pubDate == "2023")
}

/// "Tentar de novo" num livro corrigido a mao nao troca a edicao (antes a
/// poda apagava a edicao com as correcoes).
@Test func retryKeepsManuallyCorrectedEdition() async throws {
    let lib = try LibraryDatabase()
    let s = try await lib.upsertStore(name: "humble")
    let p = try await lib.upsertPurchase(Purchase(storeId: s, remoteKey: "k", title: "B"))
    var it = Item(purchaseId: p, remoteName: "Learning Go", machineName: "lg")
    it.id = try await lib.upsertItem(it)
    _ = try await lib.upsertDownload(Download(itemId: it.id!, format: "pdf"))
    var d = EditionDraft(); d.title = "Learning Go"; d.isbn13 = "9781492077213"; d.source = "openlibrary"
    try await lib.apply(d, to: it)
    let eid = try #require(try await lib.editionInfo(itemId: it.id!)?.id)
    try await lib.updateEdition(eid, publisher: "O Reilly", pubDate: "2021", isbn13: "", isbn10: "",
                                pages: 375, place: "Sebastopol", language: "", kind: "digital")
    _ = try await lib.enrichItemCore(it.id!, fetch: { _, _ in
        var x = EditionDraft(); x.title = "Learning Go"; x.isbn13 = "9781098139292"
        x.pubDate = "2024"; x.source = "google_books"; return x
    }, isbnFetch: { _ in nil }, olFetch: { _ in nil }, pubFetch: { _ in PublisherMeta.Result() })
    let info = try #require(try await lib.editionInfo(itemId: it.id!))
    #expect(info.id == eid, "edicao corrigida a mao continua a mesma")
    #expect(info.pages == 375 && info.place == "Sebastopol" && info.pubDate == "2021")
}

/// Fundir o esqueleto na edicao com o mesmo ISBN leva a capa oficial e a
/// editora que so ele tinha (antes iam embora no DELETE em cascata).
@Test func relinkKeepsSkeletonCoverAndPublisher() async throws {
    let lib = try LibraryDatabase()
    let w = try await lib.upsertWork(title: "Livro", subtitle: nil, language: nil, description: nil)
    let skel = try await lib.insertEdition(Edition(workId: w, publisher: "Packt", pubDate: nil, isbn10: nil,
        isbn13: nil, pages: nil, place: nil, kind: "digital", language: nil,
        extras: #"{"skeleton":1,"cover":"https://hb.imgix.net/c.png"}"#))
    let dup = try await lib.insertEdition(Edition(workId: w, publisher: nil, pubDate: "2024", isbn10: nil,
        isbn13: "9781805125068", pages: nil, place: nil, kind: "digital", language: nil, extras: nil))
    try await lib.db.write { d in
        try d.execute(sql: "INSERT INTO edition_covers(edition_id, source, url, selected) VALUES(?,?,?,1)",
                      arguments: [skel, "humble", "https://hb.imgix.net/c.png"])
    }
    let s = try await lib.upsertStore(name: "humble")
    let p = try await lib.upsertPurchase(Purchase(storeId: s, remoteKey: "k", title: "B"))
    let item = try await lib.upsertItem(Item(purchaseId: p, remoteName: "Livro", machineName: "l"))
    try await lib.db.write { try $0.execute(sql: "UPDATE items SET edition_id=? WHERE id=?", arguments: [skel, item]) }
    try await lib.relinkItems(fromEdition: skel, to: dup)
    let (pub, cover, regs) = try await lib.db.read { d in
        (try String.fetchOne(d, sql: "SELECT publisher FROM editions WHERE id=?", arguments: [dup]),
         try String.fetchOne(d, sql: "SELECT json_extract(extras,?) FROM editions WHERE id=?", arguments: ["$.cover", dup]),
         try Int.fetchOne(d, sql: "SELECT count(*) FROM edition_covers WHERE edition_id=?", arguments: [dup]))
    }
    #expect(pub == "Packt")
    #expect(cover == "https://hb.imgix.net/c.png")
    #expect(regs == 1)
}
