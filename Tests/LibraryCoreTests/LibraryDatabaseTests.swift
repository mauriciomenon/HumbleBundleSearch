import Foundation
import CryptoKit
import Testing
import GRDB
@testable import LibraryCore

@Test func migrationsAndUpsertsAreIdempotent() async throws {
    let lib = try LibraryDatabase()

    let storeA = try await lib.upsertStore(name: "humble")
    #expect(storeA == (try await lib.upsertStore(name: "humble")))

    let purchase = Purchase(storeId: storeA, remoteKey: "gk1",
                            title: "Humble Tech Book Bundle: X",
                            purchasedAt: "2026-08-08", totalCents: 2000,
                            currency: "USD", remotePayload: "{}")
    let pid1 = try await lib.upsertPurchase(purchase)

    var renamed = purchase
    renamed.title = "Humble Tech Book Bundle: X (renamed)"
    #expect(pid1 == (try await lib.upsertPurchase(renamed)))

    let purchases = try await lib.purchases()
    #expect(purchases.count == 1)
    #expect(purchases[0].title == "Humble Tech Book Bundle: X (renamed)")
    #expect(purchases[0].syncedAt != nil)

    let item = Item(purchaseId: pid1, remoteName: "Some Book", machineName: "some_book")
    let itemId = try await lib.upsertItem(item)
    #expect(itemId == (try await lib.upsertItem(item)))
    #expect(try await lib.items(purchaseId: pid1).count == 1)

    let dl = Download(itemId: itemId, format: "pdf", sizeBytes: 1024, url: "https://x")
    #expect(try await lib.upsertDownload(dl) == (try await lib.upsertDownload(dl)))
    #expect(try await lib.downloads(itemId: itemId).count == 1)

    _ = try await lib.recordSync(source: "test", purchasesSeen: 1)
    let last = try await lib.lastSync()
    #expect(last?.source == "test")
    #expect(last?.purchasesSeen == 1)
}

@Test func humbleImportIsIdempotent() async throws {
    let sample = """
    [{
      "gamekey": "gk1",
      "product": {"human_name": "Humble Tech Book Bundle: Test", "machine_name": "test_bundle"},
      "created": "2026-08-08T00:00:00",
      "amount_spent": 20.0,
      "currency": "USD",
      "subproducts": [
        {
          "machine_name": "hands_on_llm",
          "human_name": "Hands-On Large Language Models",
          "url": "https://...",
          "payee": {"human_name": "O'Reilly Media"},
          "downloads": [{"platform": "ebook", "download_struct": [
            {"name": "PDF", "file_size": 18400000, "md5": "abc", "url": {"web": "https://dl/pdf"}},
            {"name": "EPUB", "file_size": 20400000, "md5": "def", "url": {"web": "https://dl/epub"}}
          ]}]
        }
      ]
    }]
    """.data(using: .utf8)!

    let lib = try LibraryDatabase()
    let r1 = try await lib.importHumbleExport(sample)
    let r2 = try await lib.importHumbleExport(sample)
    #expect(r1.ordersSeen == 1 && r1.itemsUpserted == 1 && r1.downloadsUpserted == 2)
    #expect(r2.ordersSeen == 1)

    let purchases = try await lib.purchases()
    #expect(purchases.count == 1)
    #expect(purchases[0].title == "Humble Tech Book Bundle: Test")
    #expect(purchases[0].totalCents == 2000)
    #expect(purchases[0].remotePayload?.contains("hands_on_llm") == true)

    let items = try await lib.items(purchaseId: purchases[0].id!)
    #expect(items.count == 1)
    #expect(items[0].remoteName == "Hands-On Large Language Models")
    #expect(items[0].extras?.contains("O'Reilly") == true)

    let downloads = try await lib.downloads(itemId: items[0].id!)
    #expect(downloads.count == 2)
    #expect(downloads.map(\.format).sorted() == ["epub", "pdf"])

    #expect(try await lib.lastSync()?.purchasesSeen == 1)

    // FTS + filtros
    #expect(try await lib.itemRows(search: "Language").count == 1)
    #expect(try await lib.itemRows(search: "O'Reilly").count == 1)
    #expect(try await lib.itemRows(search: "zzzz").isEmpty)
    #expect(try await lib.itemRows(format: "pdf").count == 1)
    #expect(try await lib.itemRows(format: "mobi").isEmpty)
    #expect(try await lib.itemRows(publisher: "O'Reilly Media").count == 1)
    #expect(try await lib.itemRows(year: "2026").count == 1)
    #expect(try await lib.itemRows(year: "1999").isEmpty)
    #expect(try await lib.distinctFormats() == ["epub", "pdf"])
    // picker fala o nome canônico ("O'Reilly"), não a variante crua do payee
    #expect(try await lib.distinctPublishers() == ["O'Reilly"])
    // filtro canônico casa o payee cru no extras
    #expect(try await lib.itemRows(publisher: "O'Reilly").count == 1)
    #expect(try await lib.distinctYears() == ["2026"])
}

@Test func enrichmentDedupesAcrossPurchases() async throws {
    let lib = try LibraryDatabase()
    let storeId = try await lib.upsertStore(name: "humble")
    let p1 = try await lib.upsertPurchase(Purchase(storeId: storeId, remoteKey: "a", title: "Bundle A"))
    let p2 = try await lib.upsertPurchase(Purchase(storeId: storeId, remoteKey: "b", title: "Bundle B"))
    let i1 = try await lib.upsertItem(Item(purchaseId: p1, remoteName: "Some Great Book", machineName: "b1"))
    let i2 = try await lib.upsertItem(Item(purchaseId: p2, remoteName: "Some Great Book", machineName: "b2"))

    let draft = {
        var d = EditionDraft()
        d.title = "Some Great Book"
        d.authors = ["Jane Doe", "John Roe"]
        d.publisher = "No Starch Press"
        d.pubDate = "2024-05"
        d.isbn13 = "9781234567897"
        d.isbn10 = "123456789X"
        d.pages = 300
        return d
    }()

    let r = try await lib.enrichMissing { _, _ in draft }
    #expect(r.checked == 2 && r.matched == 2 && r.failed == 0)

    // dedup: mesmo work, mesma edition nos dois items
    let e1 = try await lib.items(purchaseId: p1)[0].editionId
    let e2 = try await lib.items(purchaseId: p2)[0].editionId
    #expect(e1 != nil && e1 == e2)
    #expect(try await lib.itemsMissingEdition().isEmpty)

    let info = try await lib.editionInfo(itemId: i1)
    #expect(info?.isbn13 == "9781234567897")
    #expect(info?.authors == "Jane Doe, John Roe")
    #expect(info?.pages == 300)

    // autor indexado no FTS
    #expect(try await lib.itemRows(search: "Doe").count == 2)
    _ = i2
}

@Test func mergeSeriesAndUnlink() async throws {
    let lib = try LibraryDatabase()
    let storeId = try await lib.upsertStore(name: "humble")
    let p = try await lib.upsertPurchase(Purchase(storeId: storeId, remoteKey: "a", title: "Bundle A"))
    let i1 = try await lib.upsertItem(Item(purchaseId: p, remoteName: "Some Book", machineName: "b1"))
    _ = try await lib.upsertItem(Item(purchaseId: p, remoteName: "Some Book: Alt Title", machineName: "b2"))

    // títulos normalizados diferentes → 2 works
    let r = try await lib.enrichMissing { title, _ in
        var d = EditionDraft()
        d.title = title
        d.isbn13 = title == "Some Book" ? "9780000000019" : "9780000000002"
        return d
    }
    #expect(r.matched == 2)
    var works = try await lib.workRows()
    #expect(works.count == 2)

    // série manual + merge do segundo work no primeiro
    let keep = works.first { $0.title == "Some Book" }!
    let drop = works.first { $0.title != "Some Book" }!
    try await lib.assignSeries(workId: keep.id, name: "Penguin Classics", volume: "1")
    try await lib.mergeWork(from: drop.id, into: keep.id)

    works = try await lib.workRows()
    #expect(works.count == 1)
    #expect(works[0].copies == 2)
    #expect(works[0].series == "Penguin Classics")

    // desvincular volta para a fila de enriquecimento — e a edição
    // esvaziada é podada (antes sobrava edição/obra morta)
    try await lib.unlinkItem(i1)
    #expect(try await lib.itemsMissingEdition().count == 1)
    works = try await lib.workRows()
    #expect(works.count == 1 && works[0].copies == 1)
}

@Test func mergeWorkPreservesSourceFields() async throws {
    let lib = try LibraryDatabase()
    let s = try await lib.upsertStore(name: "humble")
    let p = try await lib.upsertPurchase(Purchase(storeId: s, remoteKey: "a", title: "B"))
    var i1 = Item(purchaseId: p, remoteName: "Book A", machineName: "a")
    var i2 = Item(purchaseId: p, remoteName: "Book B", machineName: "b")
    i1.id = try await lib.upsertItem(i1)
    i2.id = try await lib.upsertItem(i2)
    var dA = EditionDraft(); dA.title = "Obra Rica"
    dA.description = "Sinopse que só existe na obra absorvida."
    dA.subtitle = "Sub da origem"
    var dB = EditionDraft(); dB.title = "Obra Pelada"
    try await lib.apply(dA, to: i1)
    try await lib.apply(dB, to: i2)
    let rich = try await lib.workRows().first { $0.title == "Obra Rica" }!
    let bare = try await lib.workRows().first { $0.title == "Obra Pelada" }!

    try await lib.mergeWork(from: rich.id, into: bare.id)

    // descrição/subtítulo da origem migram — merge não perde metadados
    let info = try await lib.editionInfo(itemId: i2.id!)
    #expect(info?.description == "Sinopse que só existe na obra absorvida.")
    #expect(info?.subtitle == "Sub da origem")
}

@Test func upsertWorkSeparatesHomonymsByAuthor() async throws {
    let lib = try LibraryDatabase()
    let s = try await lib.upsertStore(name: "humble")
    let p = try await lib.upsertPurchase(Purchase(storeId: s, remoteKey: "a", title: "B"))
    var i1 = Item(purchaseId: p, remoteName: "Democracy", machineName: "a")
    var i2 = Item(purchaseId: p, remoteName: "Democracy", machineName: "b")
    i1.id = try await lib.upsertItem(i1)
    i2.id = try await lib.upsertItem(i2)
    var d1 = EditionDraft(); d1.title = "Democracy"; d1.authors = ["Achille Mbembe"]
    var d2 = EditionDraft(); d2.title = "Democracy"; d2.authors = ["David Held"]
    try await lib.apply(d1, to: i1)
    try await lib.apply(d2, to: i2)

    // mesmo título + autores disjuntos → livros diferentes, não funde
    #expect(try await lib.workRows().count == 2)
    // um dos lados sem autor → homônimo continua separado do outro
    var i3 = Item(purchaseId: p, remoteName: "Democracy", machineName: "c")
    i3.id = try await lib.upsertItem(i3)
    var d3 = EditionDraft(); d3.title = "Democracy"; d3.authors = ["Achille Mbembe"]
    d3.isbn13 = "9781234567897"
    try await lib.apply(d3, to: i3)
    #expect(try await lib.workRows().count == 2) // Mbembe funde com i1
    #expect(try await lib.workRows().map(\.copies).sorted() == [1, 2])
}

@Test func publisherPickerIsCanonical() async throws {
    let lib = try LibraryDatabase()
    let s = try await lib.upsertStore(name: "humble")
    let p = try await lib.upsertPurchase(Purchase(storeId: s, remoteKey: "a", title: "B"))
    // uma com payee cru, uma com editora enriquecida, uma sem nada
    var i1 = Item(purchaseId: p, remoteName: "Book A", machineName: "a",
                  extras: #"{"payee":"O'Reilly Media, Inc."}"#)
    i1.id = try await lib.upsertItem(i1)
    var i2 = Item(purchaseId: p, remoteName: "Book B", machineName: "b")
    i2.id = try await lib.upsertItem(i2)
    _ = try await lib.upsertItem(Item(purchaseId: p, remoteName: "Book C",
                                      machineName: "c"))
    var dB = EditionDraft(); dB.title = "Book B"; dB.publisher = "O'Reilly Media"
    try await lib.apply(dB, to: i2)

    // picker mostra o nome canônico, não cada variante crua
    let pubs = try await lib.distinctPublishers()
    #expect(pubs.contains("O'Reilly"))
    #expect(!pubs.contains("O'Reilly Media, Inc."))
    #expect(pubs.contains(LibraryDatabase.noPublisherLabel))
    // filtro canônico casa as duas variantes (payee cru + publisher da edição)
    #expect(try await lib.itemRows(publisher: "O'Reilly").count == 2)
    // sentinel pega só quem não tem editora
    #expect(try await lib.itemRows(
        publisher: LibraryDatabase.noPublisherLabel).count == 1)
}

@Test func csvRejectsDuplicateHeaderAndSplitsFormats() async throws {
    let lib = try LibraryDatabase()
    // cabeçalho duplicado virava crash em Dictionary(uniqueKeysWithValues:)
    let bad = "title,title\nA,B".data(using: .utf8)!
    await #expect(throws: ImportError.self) {
        try await lib.importCSV(bad)
    }
    // "pdf;epub" exportado numa coluna reimporta como DOIS formatos
    let csv = """
        title,format
        Meu Livro,pdf;epub
        """.data(using: .utf8)!
    let r = try await lib.importCSV(csv)
    #expect(r.downloadsUpserted == 2)
    let item = try await lib.itemRows().first!
    let dls = try await lib.downloads(itemId: item.id)
    #expect(dls.map(\.format).sorted() == ["epub", "pdf"])
}

@Test func pendingIncludesEditionsWithoutDescription() async throws {
    let lib = try LibraryDatabase()
    let s = try await lib.upsertStore(name: "humble")
    let p = try await lib.upsertPurchase(Purchase(storeId: s, remoteKey: "a", title: "B"))
    var item = Item(purchaseId: p, remoteName: "Book", machineName: "x")
    item.id = try await lib.upsertItem(item)
    // livro do Humble sempre tem arquivo — sem ele vira "nao e livro"
    _ = try await lib.upsertDownload(Download(itemId: item.id!, format: "pdf"))
    var d = EditionDraft(); d.title = "Book"; d.isbn13 = "9781234567897"
    try await lib.apply(d, to: item)

    // edição completa mas sem sinopse e sem flag desc → conta como pendente
    #expect(try await lib.pendingItemIds() == [item.id!])
    #expect(try await lib.pendingCount() == 1)
    // edição sem isbn + sem desc → não tem como buscar → não pende
    var i2 = Item(purchaseId: p, remoteName: "No ISBN Book", machineName: "y")
    i2.id = try await lib.upsertItem(i2)
    var d2 = EditionDraft(); d2.title = "No ISBN Book"
    try await lib.apply(d2, to: i2)
    #expect(try await lib.pendingItemIds() == [item.id!])
}

@Test func logRotatesAtLimitKeepingLineBoundaryAndSurvivesConcurrentWriters() async throws {
    let tmp = FileManager.default.temporaryDirectory
        .appendingPathComponent("hbs-log-\(UUID().uuidString).log")
    defer { try? FileManager.default.removeItem(at: tmp) }

    // 2 writers concorrentes — app + agente de sync usam o mesmo arquivo
    await withTaskGroup(of: Void.self) { g in
        for w in 0..<2 {
            g.addTask {
                for i in 0..<60 {
                    Log.writeLine(to: tmp, maxBytes: 4096, category: "w\(w)",
                                  message: "linha \(i) "
                                      + String(repeating: "x", count: 40))
                }
            }
        }
    }
    let data = try Data(contentsOf: tmp)
    #expect(data.count <= 4096)
    // corte em limite de linha: o primeiro byte é início de linha válida
    let text = String(decoding: data, as: UTF8.self)
    #expect(text.first?.isNumber == true) // timestamp
    #expect(!text.contains("�"))
    // as linhas mais novas sobrevivem (metade final do arquivo)
    #expect(text.contains("linha 5"))
}

@Test func publisherLabelsRejectJunkAndKeepRealYearNames() {
    // junk que passou antes: números soltos, "c2019", ano no fim do nome
    #expect(!publisherLabelIsValid("2023"))
    #expect(!publisherLabelIsValid("2019-03"))
    #expect(!publisherLabelIsValid("c2019"))
    #expect(!publisherLabelIsValid("(2020)"))
    #expect(!publisherLabelIsValid("O'Reilly 2020"))
    // ano no INÍCIO pode ser nome real — não pode rejeitar
    #expect(publisherLabelIsValid("1984 Publishing"))
    #expect(publisherLabelIsValid("Pragmatic"))
    #expect(publisherLabelIsValid("No Starch Press"))
    // canônico: variante coloquial → nome oficial; strip de sufixo não
    // pode devolver rótulo inválido ("1984 Publishing" → "1984")
    #expect(canonicalPublisher("Pragmatic") == "Pragmatic Bookshelf")
    #expect(canonicalPublisher("Packt Publishing") == "Packt")
    #expect(canonicalPublisher("1984 Publishing") == "1984 Publishing")
    #expect(canonicalPublisher("O'Reilly Media") == "O'Reilly")
}

@Test func isbnValidationRequiresChecksumAndFieldLength() {
    // válidos
    #expect(LibraryDatabase.normalizeISBN("978-85-359-2000-0") == "9788535920000")
    #expect(LibraryDatabase.normalizeISBN("0-306-40615-2") == "0306406152")
    // checksum errado rejeita (era aceito antes)
    #expect(LibraryDatabase.normalizeISBN("9788535920001") == nil)
    #expect(LibraryDatabase.normalizeISBN("0306406153") == nil)
    // X só no check digit do ISBN-10 — em outra posição o checksum
    // podia fechar por acidente ("00000000X2" %11==0)
    #expect(LibraryDatabase.normalizeISBN("0-8044-2957-X") == "080442957X")
    #expect(LibraryDatabase.normalizeISBN("X044295704") == nil)
    #expect(LibraryDatabase.normalizeISBN("00000000X2") == nil)
    // dígito fullwidth e letra solta não passam
    #expect(LibraryDatabase.normalizeISBN("９７８8535920000") == nil)
    #expect(LibraryDatabase.normalizeISBN("lixo") == nil)
    // conversão determinística 978↔10 — mesma edição, dedup cross-format
    #expect(LibraryDatabase.isbn10Of13("9780306406157") == "0306406152")
    #expect(LibraryDatabase.isbn13Of10("0306406152") == "9780306406157")
    #expect(LibraryDatabase.isbn10Of13("9790306406157") == nil) // sem 978
}

@Test func updateEditionNormalizesAndRejectsISBN() async throws {
    let lib = try LibraryDatabase()
    let s = try await lib.upsertStore(name: "humble")
    let p = try await lib.upsertPurchase(Purchase(storeId: s, remoteKey: "a", title: "A"))
    var item = Item(purchaseId: p, remoteName: "Book", machineName: "x")
    item.id = try await lib.upsertItem(item)
    try await lib.apply(EditionDraft(), to: item)
    let ed = try await lib.editionInfo(itemId: item.id!)!

    try await lib.updateEdition(ed.id!, publisher: "", pubDate: "",
                                isbn13: "978-85-359-2000-0", isbn10: "lixo",
                                pages: nil, place: "", language: "", kind: "")
    let ed2 = try await lib.editionInfo(itemId: item.id!)!
    // hífens saem; entrada inválida não vira "lixo" no banco
    #expect(ed2.isbn13 == "9788535920000")
    #expect(ed2.isbn10 == nil)
}

@Test func moveItemToWorkPreservesSoleEdition() async throws {
    let lib = try LibraryDatabase()
    let s = try await lib.upsertStore(name: "humble")
    let p = try await lib.upsertPurchase(Purchase(storeId: s, remoteKey: "a", title: "A"))
    var wrong = Item(purchaseId: p, remoteName: "Livro X", machineName: "x")
    wrong.id = try await lib.upsertItem(wrong)
    var dW = EditionDraft(); dW.title = "Obra Errada"
    dW.publisher = "Editora Rica"; dW.isbn13 = "9781234567897"; dW.pages = 300
    try await lib.apply(dW, to: wrong)
    var right = Item(purchaseId: p, remoteName: "Obra Certa", machineName: "y")
    right.id = try await lib.upsertItem(right)
    var dR = EditionDraft(); dR.title = "Obra Certa"
    try await lib.apply(dR, to: right)
    let rightWork = try await lib.workRows().first { $0.title == "Obra Certa" }!.id

    try await lib.moveItemToWork(wrong.id!, workId: rightWork)

    // edição de uso exclusivo migra INTEIRA — metadados não se perdem
    let info = try await lib.editionInfo(itemId: wrong.id!)
    #expect(info?.publisher == "Editora Rica")
    #expect(info?.isbn13 == "9781234567897")
    #expect(info?.pages == 300)
}

@Test func applyStoresRealSourceNotAlwaysGoogle() async throws {
    let lib = try LibraryDatabase()
    let s = try await lib.upsertStore(name: "humble")
    let p = try await lib.upsertPurchase(Purchase(storeId: s, remoteKey: "a", title: "A"))
    var item = Item(purchaseId: p, remoteName: "Book", machineName: "x")
    item.id = try await lib.upsertItem(item)
    var d = EditionDraft()
    d.title = "Book"; d.source = "openlibrary"; d.sourceId = "/works/OL999W"
    try await lib.apply(d, to: item)

    let info = try await lib.editionInfo(itemId: item.id!)!
    // proveniência real — antes gravava "google_books" pra tudo
    #expect(info.sourceName == "Open Library")
    #expect(info.sourceURL?.absoluteString
        == "https://openlibrary.org/works/OL999W")
}

@Test func olFlagOnlyMarkedWhenDataArrives() async throws {
    let lib = try LibraryDatabase()
    let s = try await lib.upsertStore(name: "humble")
    let p = try await lib.upsertPurchase(Purchase(storeId: s, remoteKey: "a", title: "A"))
    var item = Item(purchaseId: p, remoteName: "Book", machineName: "x")
    item.id = try await lib.upsertItem(item)
    var d = EditionDraft(); d.title = "Book"; d.isbn13 = "9781234567897"
    try await lib.apply(d, to: item)

    // falha de REDE/bloqueio (erro) → nada marcado, retenta na próxima
    #expect(try await lib.enrichOpenLibrary { _ in throw URLError(.timedOut) } == 0)
    final class Counter: @unchecked Sendable { var n = 0 }
    let calls = Counter()
    _ = try await lib.enrichOpenLibrary { _ in
        calls.n += 1 // falha não marcou → chama de novo
        var o = OpenLibraryData(); o.place = "Lisboa"
        return o
    }
    #expect(calls.n == 1)
    let info = try await lib.editionInfo(itemId: item.id!)
    #expect(info?.place == "Lisboa")
    // marcada com dado → não re-busca
    _ = try await lib.enrichOpenLibrary { _ in
        Issue.record("edição já coberta não deve re-buscar")
        return nil
    }
}

/// Casos REAIS da biblioteca (auditoria 2026-10-08), não inventados.
@Test func realWorldWrongLinksAreRejected() {
    let m = LibraryDatabase.titleMatches
    // contido sem ser prefixo = outro livro
    #expect(!m("Web Application Security, 2nd Edition", "Grokking Web Application Security"))
    #expect(!m("Python Machine Learning, Third Edition",
               "Practical Machine Learning with R and Python : Third Edition"))
    #expect(!m("The Book of Kubernetes", "Kubernetes Book"))
    // uma palavra no meio de título longo = mesmo livro
    #expect(m("Certified Kubernetes Security Specialist (CKS) Study Guide",
              "Certified Kubernetes Security Specialist  Study Guide"))
    #expect(m("Build a Frontend Framework from Scratch",
              "Build a Frontend Web Framework (from Scratch)"))
    // homônimo de outra editora
    #expect(LibraryDatabase.publisherConflicts(payee: "No Starch Press", publishers: ["Sams"]))
    #expect(LibraryDatabase.publisherConflicts(payee: "O'Reilly", publishers: ["Anaya Multimedia"]))
    // selo/distribuidor não é conflito
    #expect(!LibraryDatabase.publisherConflicts(payee: "Springer", publishers: ["Apress L. P."]))
    #expect(!LibraryDatabase.publisherConflicts(payee: "Pearson", publishers: ["Addison Wesley Professional"]))
    #expect(!LibraryDatabase.publisherConflicts(payee: "Packt", publishers: ["de Gruyter GmbH, Walter"]))
    // par ISBN coerente: 10 do impresso + 13 do audiobook (Art of Deception)
    var d = EditionDraft(); d.isbn13 = "9781665197052"; d.isbn10 = "076454280X"
    d.normalizeISBNs()
    // o 10 passa a ser o DERIVADO do 13, não o do impresso — par coerente
    #expect(d.isbn10 != "076454280X")
    #expect(d.isbn10.flatMap(LibraryDatabase.isbn13Of10) == d.isbn13)
}

/// Fonte RESPONDEU "não tenho registro" (nil) → não re-consulta por 30
/// dias. Antes re-consultava em toda rodada: 841 chamadas/dia ao OL.
@Test func noRecordAnswerIsNotRetriedEveryRun() async throws {
    let lib = try LibraryDatabase()
    let s = try await lib.upsertStore(name: "humble")
    let p = try await lib.upsertPurchase(Purchase(storeId: s, remoteKey: "a", title: "A"))
    var item = Item(purchaseId: p, remoteName: "Book", machineName: "x")
    item.id = try await lib.upsertItem(item)
    var d = EditionDraft(); d.title = "Book"; d.isbn13 = "9781234567897"
    try await lib.apply(d, to: item)
    _ = try await lib.enrichOpenLibrary { _ in nil }
    _ = try await lib.enrichOpenLibrary { _ in
        Issue.record("respondeu 'sem registro' há pouco — não deve consultar de novo")
        return nil
    }
}

@Test func spendPerYearSplitsCurrencies() async throws {
    let lib = try LibraryDatabase()
    let s = try await lib.upsertStore(name: "humble")
    _ = try await lib.upsertPurchase(Purchase(
        storeId: s, remoteKey: "a", title: "A", purchasedAt: "2024-01-01",
        totalCents: 2000, currency: "USD"))
    _ = try await lib.upsertPurchase(Purchase(
        storeId: s, remoteKey: "b", title: "B", purchasedAt: "2024-02-01",
        totalCents: 10000, currency: "BRL"))

    let spend = try await lib.stats().spendPerYear
    // moedas não somam como se fossem USD — um ponto por moeda
    #expect(spend.count == 2)
    #expect(spend.first { $0.label.contains("USD") }?.value == 20.0)
    #expect(spend.first { $0.label.contains("BRL") }?.value == 100.0)
}

@Test func fuzzyScoreAndStats() async throws {
    // fzf-lite: chars em ordem, normalizado
    #expect(Fuzzy.score("hllm", in: "Hands-On Large Language Models") != nil)
    #expect(Fuzzy.score("hands on", in: "Hands-On Large Language Models") != nil)
    #expect(Fuzzy.score("xyz", in: "Hands-On Large Language Models") == nil)
    // match contíguo pontua melhor que espalhado
    let close = Fuzzy.score("hands", in: "Hands-On Large Language Models")!
    let spread = Fuzzy.score("hands", in: "Hardened And Numerically Dense Strings")!
    #expect(close < spread)

    let lib = try LibraryDatabase()
    let storeId = try await lib.upsertStore(name: "humble")
    let p = try await lib.upsertPurchase(Purchase(
        storeId: storeId, remoteKey: "a", title: "Bundle A",
        purchasedAt: "2026-08-08", totalCents: 2000))
    let itemId = try await lib.upsertItem(Item(purchaseId: p, remoteName: "Some Book"))
    _ = try await lib.upsertDownload(Download(itemId: itemId, format: "pdf", sizeBytes: 2048))
    _ = try await lib.upsertDownload(Download(itemId: itemId, format: "epub", sizeBytes: 1024))

    let s = try await lib.stats()
    #expect(s.totalPurchases == 1 && s.totalItems == 1 && s.totalDownloads == 2)
    #expect(s.totalBytes == 3072)
    #expect(s.purchasesPerYear == [StatPoint(label: "2026", value: 1)])
    #expect(s.spendPerYear.first?.value == 20.0)
    #expect(s.filesPerFormat.map(\.label).sorted() == ["epub", "pdf"])
}

@Test func csvImportGroupsByBundleAndDedupesByISBN() async throws {
    let lib = try LibraryDatabase()
    let csv = """
        title,store,bundle,date,total,currency,format,isbn13,author
        Dom Casmurro,amazon,Promo,2022-01-10,9.90,BRL,epub,9788500608698,Machado de Assis
        The Pragmatic Programmer,amazon,Promo,2022-01-10,9.90,BRL,,9780135957059,David Thomas
        Dom Casmurro,google,Livraria,2023-05-01,5.00,BRL,pdf,9788500608698,Machado de Assis
        """.data(using: .utf8)!
    let r = try await lib.importCSV(csv)
    // linhas amazon/Promo/2022-01-10 agrupam numa compra só → 2 purchases, 3 items
    #expect(r.ordersSeen == 2)
    #expect(r.itemsUpserted == 3)

    var works = try await lib.workRows()
    #expect(works.count == 2)
    // Dom Casmurro em 2 lojas com mesmo ISBN → mesmo work, 2 cópias
    let dc = works.first { $0.title == "Dom Casmurro" }!
    #expect(dc.copies == 2)
    #expect(try await lib.copiesOfWork(dc.id).count == 2)

    // reimport idempotente
    _ = try await lib.importCSV(csv)
    works = try await lib.workRows()
    #expect(works.count == 2)
    #expect(try await lib.copiesOfWork(dc.id).count == 2)
    #expect(try await lib.itemRows(search: "Machado").count == 2)
}

@Test func bundleScraperAndReport() async throws {
    // Humble embute tier_item_data em <script id="webpack-bundle-page-json">
    let html = """
        <html><script id="webpack-bundle-page-json" type="application/json">
        {"tier_item_data":{
          "a":{"human_name":"Some Great Book",
               "publishers":[{"publisher-name":"No Starch Press"}]},
          "b":{"human_name":"Rust for Rustaceans",
               "publishers":[{"publisher-name":"No Starch Press"}]},
          "c":{"human_name":"Some Great Book",
               "publishers":[{"publisher-name":"No Starch Press"}]}
        }}</script></html>
        """
    let entries = BundleScraper.parse(html: html)
    #expect(entries.count == 2) // dedup por título (mesma edição)
    // edições diferentes de mesmo título: as duas ficam
    let twoEds = BundleScraper.parse(html: """
        <script type="application/json">{"tier_item_data":{
          "pythoncookbook2e":{"human_name":"Python Cookbook"},
          "pythoncookbook3e":{"human_name":"Python Cookbook"}}}</script>
        """)
    #expect(twoEds.count == 2)
    #expect(Set(twoEds.compactMap(\.machineName)) == ["pythoncookbook2e", "pythoncookbook3e"])
    #expect(LibraryDatabase.editionInMachine("office365e") == nil)
    // dedup mantém a e ou c (ordem de dicionário) — compara sem a chave
    #expect(entries.contains { $0.title == "Some Great Book"
                               && $0.publisher == "No Starch Press" })
    // C++ ≠ C# ≠ C — antes os três normalizavam pra "c"
    #expect(!LibraryDatabase.titleMatches(
        "C++ and Algorithmic Thinking for the Complete Beginner",
        "C# and Algorithmic Thinking for the Complete Beginner"))
    #expect(!LibraryDatabase.titleMatches(
        "C++ Memory Management", "C pointers and dynamic memory management"))
    #expect(LibraryDatabase.titleMatches(
        "The C++ Programmer's Mindset", "C++ Programmers Mindset"))
    #expect(LibraryDatabase.editionInMachine("moderncplusplusprogrammingcookbook3e") == 3)
    #expect(LibraryDatabase.editionInMachine("learnllvm17secondedition") == 2)
    #expect(LibraryDatabase.editionInMachine("learnllvm17") == nil)

    let lib = try LibraryDatabase()
    let storeId = try await lib.upsertStore(name: "humble")
    let p = try await lib.upsertPurchase(Purchase(storeId: storeId, remoteKey: "a", title: "B"))
    let i1 = try await lib.upsertItem(Item(purchaseId: p, remoteName: "Some Great Book"))
    _ = try await lib.enrichMissing { _, _ in
        var d = EditionDraft()
        d.title = "Some Great Book"
        d.isbn13 = "9781234567897"
        d.pubDate = "2021"
        return d
    }
    // segunda obra com ordinal no título — direção "anterior" por edição
    _ = try await lib.upsertItem(Item(purchaseId: p, remoteName: "Another Book",
                                      machineName: "another"))
    _ = try await lib.enrichMissing { _, _ in
        var d = EditionDraft()
        d.title = "Another Book, Second Edition"
        d.isbn13 = "9781234567804"
        d.pubDate = "2019"
        return d
    }
    // item órfão (não enriquecido) — machine_name distinto pra não colidir no upsert
    _ = try await lib.upsertItem(Item(purchaseId: p, remoteName: "Orphan Title Book",
                                      machineName: "orphan"))

    let rows = try await lib.bundleReport(entries + [
        BundleEntry(title: "Orphan Title Book"),
        BundleEntry(title: "Totally Unrelated Thing"),
    ])
    #expect(rows.count == 4)
    let owned = rows.first { $0.title == "Some Great Book" }!
    #expect(owned.ownedCopies == 1)
    #expect(owned.owned.map(\.year) == ["2021"])
    _ = i1
    // "Rust for Rustaceans" não tenho → parecido ou novo
    let rust = rows.first { $0.title == "Rust for Rustaceans" }!
    #expect(rust.ownedCopies == 0)
    // órfão conta como tenho mesmo sem edição
    #expect(rows.first { $0.title == "Orphan Title Book" }!.ownedCopies == 1)
    let novo = rows.first { $0.title == "Totally Unrelated Thing" }!
    #expect(novo.ownedCopies == 0 && novo.similarTitle == nil)

    let works = try await lib.workRows()
    let wSome = works.first { $0.title == "Some Great Book" }!.id

    // mesma edição → ano clicável aponta pra obra certa
    let same = try await lib.bundleReport([.init(title: "Some Great Book")])
    #expect(same[0].ownedCopies == 1 && !same[0].editionMismatch)
    #expect(same[0].editionDirection == nil)
    #expect(same[0].owned == [OwnedCopy(name: "Some Great Book",
                                        year: "2021", workId: wSome)])

    // minha edição é ANTERIOR à do bundle (ano no título do bundle)
    let older = try await lib.bundleReport(
        [.init(title: "Some Great Book (2025)")])
    #expect(older[0].ownedCopies == 1)
    #expect(older[0].editionMismatch)
    #expect(older[0].editionDirection == "anterior")
    #expect(older[0].owned.first?.year == "2021")
    #expect(older[0].owned.first?.workId == wSome)

    // minha edição é POSTERIOR à do bundle
    let newer = try await lib.bundleReport(
        [.init(title: "Some Great Book (2010)")])
    #expect(newer[0].editionMismatch)
    #expect(newer[0].editionDirection == "posterior")

    // sem ano → ordinal: "Third" do bundle vs minha "Second"
    let ord = try await lib.bundleReport(
        [.init(title: "Another Book, Third Edition")])
    #expect(ord[0].editionMismatch)
    #expect(ord[0].editionDirection == "anterior")
    #expect(ord[0].owned.first?.year == "2019")

    // "Another Book" sem sufixo casa a MESMA obra pela base
    let baseHit = try await lib.bundleReport([.init(title: "Another Book")])
    #expect(baseHit[0].ownedCopies == 1)
    #expect(!baseHit[0].editionMismatch)
}

/// Caso real: o enriquecimento juntou "X 1ed" e "X, 2nd Edition" numa
/// obra "X". O relatório casava só pela obra e dizia "edição diferente"
/// pra 2nd Edition que eu já tinha — e não dizia qual eu tinha.
/// Humble omite a edição no nome; o machine_name diz. A busca por título
/// devolve a obra com o ano da 1ª — precisa virar o ano da edição comprada.
@Test func fitEditionUsesMachineNameEdition() {
    let item = Item(purchaseId: 1, remoteName: "Modern C++ Programming Cookbook",
                    machineName: "moderncplusplusprogrammingcookbook3e")
    var d = EditionDraft()
    d.title = "Modern C++ Programming Cookbook"
    d.pubDate = "2017"
    d.publishYears = [2024, 2020, 2017, 2020]
    #expect(LibraryDatabase.fitEdition(d, to: item)?.pubDate == "2024")
    // obra com menos edições que a comprada → ano desconhecido, não 2017
    d.publishYears = [2017]
    #expect(LibraryDatabase.fitEdition(d, to: item)?.pubDate == nil)
    // mais anos que edições (reimpressões/homônimos) → ambíguo, em branco
    d.publishYears = [2004, 2005, 2011, 2022]
    #expect(LibraryDatabase.fitEdition(d, to: item)?.pubDate == nil)
    // sem lista de anos (Google Books) também não herda o ano da 1ª
    d.publishYears = []
    #expect(LibraryDatabase.fitEdition(d, to: item)?.pubDate == nil)
    // resultado que declara OUTRA edição → descartado
    d.title = "Modern C++ Programming Cookbook, Second Edition"
    #expect(LibraryDatabase.fitEdition(d, to: item) == nil)
    // item sem marca de edição → draft intocado
    let plain = Item(purchaseId: 1, remoteName: "Debunking C++ Myths",
                     machineName: "debunkingcplusplusmyths")
    #expect(LibraryDatabase.fitEdition(d, to: plain)?.pubDate == "2017")
}

/// Suspeitos pro re-enriquecimento: livro trocado (C++ → obra de C#) e
/// 2ª+ edição presa na obra sem número. 1ª edição correta fica de fora.
@Test func itemsNeedingReenrichFindsWrongLinks() async throws {
    let lib = try LibraryDatabase()
    let storeId = try await lib.upsertStore(name: "humble")
    let p = try await lib.upsertPurchase(Purchase(storeId: storeId, remoteKey: "a", title: "B"))
    let titles = ["C++ and Algorithmic Thinking": "C# and Algorithmic Thinking",
                  "Python Cookbook, 3E": "Python Cookbook",
                  "Debunking C++ Myths": "Debunking C++ Myths"]
    for (name, work) in titles {
        _ = try await lib.upsertItem(Item(purchaseId: p, remoteName: name,
                                          machineName: name))
        _ = try await lib.enrichMissing { q, _ in
            guard LibraryDatabase.searchVariants(name).contains(q) else { return nil }
            var d = EditionDraft(); d.title = work; return d
        }
    }
    // só LIVRO errado — edição duvidosa (Python Cookbook 3E na obra sem
    // número) não entra: re-enriquecer em massa destruiu ISBNs certos
    let bad = Set(try await lib.itemsNeedingReenrich().map(\.name))
    #expect(bad == ["C++ and Algorithmic Thinking"])
}

/// ISBN da URL da Humble só vale se for o mesmo livro — casos reais.
@Test func isSameBookGuardsWrongPublisherURLs() {
    func item(_ name: String, _ url: String) -> Item {
        Item(purchaseId: 1, remoteName: name, machineName: "",
             extras: #"{"url":"\#(url)"}"#)
    }
    func draft(_ t: String) -> EditionDraft { var d = EditionDraft(); d.title = t; return d }
    // URL de outro produto
    #expect(!LibraryDatabase.isSameBook(draft("The Docker Workshop"), as: item(
        "Microsoft Azure Fundamentals Certification and Beyond, 1E",
        "https://www.packtpub.com/product/the-docker-workshop/9781838983444")))
    // slug "c-and-…" ambíguo, catálogo diz C#
    #expect(!LibraryDatabase.isSameBook(
        draft("C# and Algorithmic Thinking for the Complete Beginner"), as: item(
        "C++ and Algorithmic Thinking for the Complete Beginner",
        "https://www.packtpub.com/en-us/product/c-and-algorithmic-thinking-for-the-complete-beginner-9781836205623")))
    // retitulação: resultado com o ISBN da URL + slug confirma o item
    let azure = item("Azure OpenAI Essentials",
                     "https://www.packtpub.com/product/Azure-OpenAI-Essentials/9781805125068")
    var unlocking = draft("Unlocking Creativity with Azure OpenAI")
    unlocking.isbn13 = "9781805125068"
    #expect(LibraryDatabase.isSameBook(unlocking, as: azure))
    // mesmo slug certo NÃO atesta resultado que não veio da URL (caso
    // real: "C++ Memory Management" x livro de C de 1993 sem ISBN)
    #expect(!LibraryDatabase.isSameBook(draft("C pointers and dynamic memory management"),
        as: item("C++ Memory Management",
                 "https://www.packtpub.com/product/C++-Memory-Management/9781805129806")))
    // dois subtítulos diferentes = livros diferentes
    #expect(!LibraryDatabase.isSameBook(draft("Python: Crash Course"),
                                        as: item("Python: The Complete Reference", "")))
    // catálogo sem subtítulo / sem sufixo de edição
    #expect(LibraryDatabase.isSameBook(draft("Blockchain Security from the Bottom Up"), as: item(
        "Blockchain Security from the Bottom Up: Securing and Preventing Attacks on Cryptocurrencies", "")))
    #expect(LibraryDatabase.isSameBook(draft("Hacking"), as: item("Hacking, 2nd edition", "")))
    // Wiley ?pq=ISBN (sem slug): ISBN da URL atesta, título é de trabalho
    var ds = draft("Data Sanitization"); ds.isbn13 = "9781119866169"
    let wiley = item("Net Zeros and Ones: How Data Erasure Promotes Sustainability",
                     "http://www.wiley.com/en-us/search?pq=1119866162")
    #expect(LibraryDatabase.isSameBook(ds, as: wiley))
    ds.isbn13 = "9781119866176" // outro ISBN → não atesta
    #expect(!LibraryDatabase.isSameBook(ds, as: wiley))
}

@Test func bundleReportMatchesPurchasedName() async throws {
    let lib = try LibraryDatabase()
    let storeId = try await lib.upsertStore(name: "humble")
    let p = try await lib.upsertPurchase(Purchase(storeId: storeId, remoteKey: "a", title: "B"))
    _ = try await lib.upsertItem(Item(purchaseId: p, remoteName: "Handbook 1ed",
                                      machineName: "h1"))
    _ = try await lib.enrichMissing { _, _ in
        var d = EditionDraft()
        d.title = "Handbook"
        d.isbn13 = "9781234567897"
        d.pubDate = "2017-05-01"
        return d
    }
    // só a 1ª: 2nd do bundle é edição diferente, e a minha é anterior
    let r1 = try await lib.bundleReport([.init(title: "Handbook, 2nd Edition")])
    #expect(r1[0].editionMismatch)
    #expect(r1[0].editionDirection == "anterior")
    #expect(r1[0].owned.map(\.name) == ["Handbook 1ed"])
    #expect(r1[0].owned.first?.year == "2017")

    // comprei a 2nd e o enrich jogou na mesma edição → agora é a mesma
    _ = try await lib.upsertItem(Item(purchaseId: p, remoteName: "Handbook, 2nd Edition",
                                      machineName: "h2"))
    _ = try await lib.enrichMissing { _, _ in
        var d = EditionDraft()
        d.title = "Handbook"
        d.isbn13 = "9781234567897"
        return d
    }
    let r2 = try await lib.bundleReport([.init(title: "Handbook, 2nd Edition")])
    #expect(!r2[0].editionMismatch)
    #expect(r2[0].ownedCopies == 2)
    #expect(Set(r2[0].owned.map(\.name))
            == ["Handbook 1ed", "Handbook, 2nd Edition"])
}

@Test func coversAndOpenLibrary() async throws {
    let lib = try LibraryDatabase()
    let storeId = try await lib.upsertStore(name: "humble")
    let p = try await lib.upsertPurchase(Purchase(storeId: storeId, remoteKey: "a", title: "B"))
    let i1 = try await lib.upsertItem(Item(purchaseId: p, remoteName: "Some Great Book"))
    _ = try await lib.enrichMissing { _, _ in
        var d = EditionDraft()
        d.title = "Some Great Book"
        d.isbn13 = "9781234567897"
        d.cover = "https://books.google.com/thumb.jpg"
        return d
    }

    // capa do draft vai pro extras e aparece no ItemRow
    let info = try await lib.editionInfo(itemId: i1)
    #expect(info?.coverURL?.absoluteString == "https://books.google.com/thumb.jpg")
    #expect(try await lib.itemRows().first?.cover == "https://books.google.com/thumb.jpg")

    // OpenLibrary preenche place + sumário na edição existente
    let n = try await lib.enrichOpenLibrary { isbn in
        #expect(isbn == "9781234567897")
        var d = OpenLibraryData()
        d.place = "São Paulo"
        d.toc = ["Parte 1", "Parte 2"]
        return d
    }
    #expect(n == 1)
    let info2 = try await lib.editionInfo(itemId: i1)
    #expect(info2?.place == "São Paulo")
    #expect(info2?.toc == ["Parte 1", "Parte 2"])

    // edição sem capa ganha URL derivada do ISBN (OpenLibrary covers)
    _ = try await lib.upsertItem(Item(purchaseId: p, remoteName: "Other Book",
                                      machineName: "ob"))
    _ = try await lib.enrichMissing { _, _ in
        var d = EditionDraft()
        d.title = "Other Book"
        d.isbn13 = "9788500608698"
        return d
    }
    let covers = try await lib.backfillCovers()
    #expect(covers >= 1)
    let ob = try await lib.items(purchaseId: p).first { $0.remoteName == "Other Book" }!
    #expect(try await lib.editionInfo(itemId: ob.id!)?.coverURL?.absoluteString
        == "https://covers.openlibrary.org/b/isbn/9788500608698-L.jpg")
}

@Test func enrichDescriptionsStoresDescCatsAndSource() async throws {
    let lib = try LibraryDatabase()
    let storeId = try await lib.upsertStore(name: "humble")
    let p = try await lib.upsertPurchase(Purchase(storeId: storeId, remoteKey: "a", title: "B"))
    let i1 = try await lib.upsertItem(Item(purchaseId: p, remoteName: "Some Book"))
    _ = try await lib.enrichMissing { _, _ in
        var d = EditionDraft()
        d.title = "Some Book"
        d.isbn13 = "9781234567897"
        return d
    }

    let n = try await lib.enrichDescriptions(
        isbnFetch: { isbn in
            #expect(isbn == "9781234567897")
            var d = EditionDraft()
            d.description = "Um livro sobre coisas."
            d.categories = ["Computers", "Programming"]
            d.sourceId = "gbVol123"
            return d
        },
        olFetch: { _ in nil })
    #expect(n == 1)
    let info = try await lib.editionInfo(itemId: i1)
    #expect(info?.description == "Um livro sobre coisas.")
    #expect(info?.categories == ["Computers", "Programming"])
    #expect(info?.sourceURL?.absoluteString
        == "https://books.google.com/books?id=gbVol123")

    // edição marcada (desc=1) não re-busca na segunda passada
    let again = try await lib.enrichDescriptions(
        isbnFetch: { _ -> EditionDraft? in
            Issue.record("edição marcada não deve re-buscar")
            return nil
        },
        olFetch: { _ in nil })
    #expect(again == 0)

    // draft sem descrição (GB sem quota / OL search) → o registro de edição
    // do OpenLibrary cobre via description + subjects
    let i2 = try await lib.upsertItem(Item(purchaseId: p, remoteName: "Other",
                                          machineName: "other"))
    _ = try await lib.enrichMissing { _, _ in
        var d = EditionDraft()
        d.title = "Other"
        d.isbn13 = "9788500608698"
        return d
    }
    let pre = try await lib.editionInfo(itemId: i2)
    #expect(pre?.isbn13 == "9788500608698")
    let n2 = try await lib.enrichDescriptions(
        isbnFetch: { _ in
            var d = EditionDraft()
            d.title = "Other"
            d.isbn13 = "9788500608698"
            return d // sem description/categories — GB sem quota
        },
        olFetch: { isbn in
            #expect(isbn == "9788500608698")
            var o = OpenLibraryData()
            o.description = "Sinopse via OpenLibrary."
            o.subjects = ["Technology", "Java"]
            return o
        })
    #expect(n2 == 1)
    let info2 = try await lib.editionInfo(itemId: i2)
    #expect(info2?.description == "Sinopse via OpenLibrary.")
    #expect(info2?.categories == ["Technology", "Java"])
}

@Test func safariCookiesParser() {
    // blob binário sintético no formato Cookies.binarycookies:
    // header "cook" + nº de páginas BE + tamanhos BE; página: 0x00000100,
    // nº cookies LE, offsets LE, rodapé; registro: offsets de strings em
    // +16(url) +20(name) +24(path) +28(value), expiração double em +40.
    func cstr(_ s: String) -> [UInt8] { Array(s.utf8) + [0] }
    func record(domain: String, name: String, path: String, value: String,
                exp: Double) -> [UInt8] {
        let dom = cstr(domain), nm = cstr(name), pt = cstr(path), vl = cstr(value)
        let base = 56
        let uOff = base, nOff = uOff + dom.count, pOff = nOff + nm.count,
            vOff = pOff + pt.count
        var r = [UInt8](repeating: 0, count: base + dom.count + nm.count
                        + pt.count + vl.count)
        func le32(_ v: Int, _ at: Int) {
            r[at] = UInt8(v & 0xff); r[at+1] = UInt8(v >> 8 & 0xff)
            r[at+2] = UInt8(v >> 16 & 0xff); r[at+3] = UInt8(v >> 24 & 0xff)
        }
        le32(r.count, 0); le32(uOff, 16); le32(nOff, 20); le32(pOff, 24)
        le32(vOff, 28)
        var e = exp.bitPattern
        for i in 0..<8 { r[40+i] = UInt8(e & 0xff); e >>= 8 }
        r.replaceSubrange(uOff..<uOff+dom.count, with: dom)
        r.replaceSubrange(nOff..<nOff+nm.count, with: nm)
        r.replaceSubrange(pOff..<pOff+pt.count, with: pt)
        r.replaceSubrange(vOff..<vOff+vl.count, with: vl)
        return r
    }
    let recs = [record(domain: ".humblebundle.com", name: "_simpleauth_sess",
                       path: "/", value: "segredo123", exp: 800_000_000),
                record(domain: ".example.com", name: "other",
                       path: "/", value: "nope", exp: 800_000_000)]
    var page = [UInt8](repeating: 0, count: 8 + 4 * recs.count + 4)
    page[0] = 0; page[1] = 0; page[2] = 1; page[3] = 0 // 0x00000100 BE
    page[4] = UInt8(recs.count)
    var off = 8 + 4 * recs.count + 4
    for (i, r) in recs.enumerated() {
        page[8 + 4 * i] = UInt8(off & 0xff)
        page[9 + 4 * i] = UInt8(off >> 8 & 0xff)
        off += r.count
    }
    for r in recs { page += r }
    var blob = Array("cook".utf8)
    blob += [0, 0, 0, 1]                       // 1 página BE
    blob += [UInt8(page.count >> 24 & 0xff), UInt8(page.count >> 16 & 0xff),
             UInt8(page.count >> 8 & 0xff), UInt8(page.count & 0xff)]
    blob += page
    let data = Data(blob)
    #expect(SafariCookies.parse(data, name: "_simpleauth_sess",
                                domain: "humblebundle") == "segredo123")
    #expect(SafariCookies.parse(data, name: "_simpleauth_sess",
                                domain: "example.com") == nil)
    #expect(SafariCookies.parse(Data("lixo".utf8), name: "x",
                                domain: "y") == nil)
}

@Test func searchVariantsStripEditionSuffix() {
    #expect(LibraryDatabase.searchVariants("Python Cookbook, 3E")
        == ["Python Cookbook, 3E", "Python Cookbook"])
    #expect(LibraryDatabase.searchVariants("Mastering Python Networking - Fourth Edition")
        == ["Mastering Python Networking - Fourth Edition", "Mastering Python Networking"])
    #expect(LibraryDatabase.searchVariants("Hacking, 2nd edition")
        == ["Hacking, 2nd edition", "Hacking"])
    // sem sufixo de edição → uma variante só
    #expect(LibraryDatabase.searchVariants("The GNU Make Book") == ["The GNU Make Book"])
    #expect(LibraryDatabase.searchVariants("PostgreSQL: Up and Running")
        == ["PostgreSQL: Up and Running"])
}

@Test func isbnInExtrasUrl() {
    #expect(LibraryDatabase.isbnInExtras(#"{"url":"https://www.packtpub.com/product/Sustainable-Cloud-Development/9781836208419"}"#) == "9781836208419")
    #expect(LibraryDatabase.isbnInExtras(#"{"url":"https://link.springer.com/book/10.1007/979-8-8688-1513-3"}"#) == "9798868815133")
    #expect(LibraryDatabase.isbnInExtras(#"{"url":"https://www.oreilly.com/library/view/dns-and-bind/0596100574"}"#) == "0596100574")
    // SKU da O'Reilly (0636920…) não é ISBN — check-digit barra
    #expect(LibraryDatabase.isbnInExtras(#"{"url":"http://shop.oreilly.com/product/0636920328810.do"}"#) == nil)
    #expect(LibraryDatabase.isbnInExtras(#"{"url":"https://nostarch.com/"}"#) == nil)
    #expect(LibraryDatabase.isbnInExtras(nil) == nil)
}

@Test func slugVariantsFromExtrasUrl() {
    #expect(LibraryDatabase.slugVariants(#"{"url":"https://nostarch.com/deep-learning-visual-approach"}"#)
        == ["deep learning visual approach"])
    #expect(LibraryDatabase.slugVariants(#"{"url":"https://www.manning.com/books/the-design-of-web-apis"}"#)
        == ["the design of web apis"])
    // Packt: pula "product" e o slug do produto serve; ISBN numérico é ignorado
    #expect(LibraryDatabase.slugVariants(#"{"url":"https://www.packtpub.com/product/LLM-Design-Patterns/9781836207030"}"#)
        == ["llm design patterns"])
    #expect(LibraryDatabase.slugVariants(#"{"url":"https://nostarch.com/"}"#) == [])
    #expect(LibraryDatabase.slugVariants(nil) == [])
}

@Test func skeletalEditionsDedupeOrphansAndUpgrade() async throws {
    let lib = try LibraryDatabase()
    let storeId = try await lib.upsertStore(name: "humble")
    let p1 = try await lib.upsertPurchase(Purchase(storeId: storeId, remoteKey: "a", title: "Bundle A"))
    let p2 = try await lib.upsertPurchase(Purchase(storeId: storeId, remoteKey: "b", title: "Bundle B"))
    let extras = #"{"url":"https://www.packtpub.com/product/Thing-Book/9781836208419","payee":"Packt"}"#
    let i1 = try await lib.upsertItem(Item(purchaseId: p1, remoteName: "Thing Book",
                                           machineName: "x", extras: extras))
    let i2 = try await lib.upsertItem(Item(purchaseId: p2, remoteName: "Thing Book",
                                           machineName: "y", extras: extras))
    for id in [i1, i2] { // livros do Humble tem arquivo
        _ = try await lib.upsertDownload(Download(itemId: id, format: "pdf"))
    }

    // sem match externo, o payload basta pra obra+edição (dedup entre bundles)
    #expect(try await lib.createSkeletalEditions() == 1)
    #expect(try await lib.itemsMissingEdition().isEmpty)
    let e1 = try await lib.items(purchaseId: p1)[0].editionId
    let e2 = try await lib.items(purchaseId: p2)[0].editionId
    #expect(e1 != nil && e1 == e2)

    // ISBN da URL ficou salvo e editora veio do payee
    var info = try await lib.editionInfo(itemId: i1)
    #expect(info?.isbn13 == "9781836208419")
    #expect(info?.publisher == "Packt")

    // quando uma fonte indexa o ISBN, a esquelética vira edição cheia
    let upgraded = try await lib.upgradeSkeletalEditions(
        fetch: { _, _ in nil },
        isbnFetch: { _ in
            var d = EditionDraft()
            d.title = "Thing Book"; d.authors = ["A. Writer"]
            d.publisher = "Packt Publishing"; d.pubDate = "2025"; d.pages = 200
            return d
        })
    #expect(upgraded == 1)
    info = try await lib.editionInfo(itemId: i1)
    #expect(info?.authors == "A. Writer")
    #expect(info?.pubDate == "2025")
    // upgrade é re-rodável: flag skeleton já saiu
    #expect(try await lib.upgradeSkeletalEditions(fetch: { _, _ in nil },
                                                  isbnFetch: { _ in nil }) == 0)
}

/// Esqueleto sem ISBN cai na busca por título: o payee tem que chegar à
/// cadeia, senão o OL devolve homônimo de outra editora e o Apple nem é
/// consultado.
@Test func skeletonUpgradePassesPayeeToTitleChain() async throws {
    let lib = try LibraryDatabase()
    let storeId = try await lib.upsertStore(name: "humble")
    let p = try await lib.upsertPurchase(Purchase(storeId: storeId, remoteKey: "a", title: "B"))
    let i = try await lib.upsertItem(Item(purchaseId: p, remoteName: "The Shape of Data",
                                          machineName: "x", extras: #"{"payee":"No Starch Press"}"#))
    _ = try await lib.upsertDownload(Download(itemId: i, format: "pdf"))
    #expect(try await lib.createSkeletalEditions() == 1)
    let upgraded = try await lib.upgradeSkeletalEditions(
        fetch: { title, payee in
            guard payee == "No Starch Press" else { return nil }
            var d = EditionDraft()
            d.title = title; d.authors = ["G. Pinker"]; d.publisher = "No Starch Press"
            return d
        },
        isbnFetch: { _ in nil })
    #expect(upgraded == 1)
    #expect(try await lib.editionInfo(itemId: i)?.authors == "G. Pinker")
}

@Test func enrichItemRetriesOnlyThatItem() async throws {
    let lib = try LibraryDatabase()
    let storeId = try await lib.upsertStore(name: "humble")
    let p = try await lib.upsertPurchase(Purchase(storeId: storeId, remoteKey: "a", title: "B"))
    let extras = #"{"url":"https://www.packtpub.com/product/Thing-Book/9781836208419","payee":"Packt"}"#
    let i1 = try await lib.upsertItem(Item(purchaseId: p, remoteName: "Thing Book",
                                           machineName: "x", extras: extras))
    let i2 = try await lib.upsertItem(Item(purchaseId: p, remoteName: "Other Book",
                                           machineName: "y"))
    _ = try await lib.createSkeletalEditions()
    #expect(try await lib.editionInfo(itemId: i1)?.isSkeleton == true)

    // re-tenta só i1 via ISBN da URL — i2 fica esquelético.
    // pubFetch stubado: sem ele o teste batia em packtpub.com de verdade
    let ok = try await lib.enrichItem(i1, fetch: { _, _ in nil }, isbnFetch: { _ in
        var d = EditionDraft()
        d.title = "Thing Book"; d.authors = ["A. Writer"]
        d.publisher = "Packt Publishing"; d.pubDate = "2025"
        d.isbn13 = "9781836208419"; d.pages = 200
        return d
    }, pubFetch: { _ in PublisherMeta.Result() })
    #expect(ok)
    let info = try await lib.editionInfo(itemId: i1)
    #expect(info?.isSkeleton == false)
    #expect(info?.authors == "A. Writer")
    // publisher do payee já existia → preservada (não sobrescreve curadoria)
    #expect(info?.publisher == "Packt")
    #expect(try await lib.editionInfo(itemId: i2)?.isSkeleton == true)

    // sem match em nenhuma fonte → false, nada muda
    #expect(try await lib.enrichItem(i2, fetch: { _, _ in nil },
                                    isbnFetch: { _ in nil }) == false)
    // item inexistente → false
    #expect(try await lib.enrichItem(9999, fetch: { _, _ in nil },
                                     isbnFetch: { _ in nil }) == false)
}

@Test func linkLocalFilesMatchesBySizeAndMd5() async throws {
    let lib = try LibraryDatabase()
    let storeId = try await lib.upsertStore(name: "humble")
    let p = try await lib.upsertPurchase(Purchase(storeId: storeId, remoteKey: "a", title: "B"))
    let i = try await lib.upsertItem(Item(purchaseId: p, remoteName: "Book"))

    let payload = Data("conteúdo fake do livro em pdf".utf8)
    let md5 = Insecure.MD5.hash(data: payload)
        .map { String(format: "%02x", $0) }.joined()
    _ = try await lib.upsertDownload(Download(itemId: i, format: "pdf",
                                              sizeBytes: Int64(payload.count),
                                              url: "https://x/y.pdf", md5: md5))

    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("hbs-test-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let file = dir.appendingPathComponent("livro.pdf")
    try payload.write(to: file)
    // isca: tamanho igual mas conteúdo diferente → não deve casar
    try Data(repeating: 0, count: payload.count)
        .write(to: dir.appendingPathComponent("isca.pdf"))

    #expect(try await lib.linkLocalFiles(in: dir) == 1)
    let dls = try await lib.downloads(itemId: i)
    // enumerador resolve symlinks (/var → /private/var) — compara pelo final
    #expect(dls[0].localPath?.hasSuffix("/livro.pdf") == true)
    // re-rodável: já vinculado não muda
    #expect(try await lib.linkLocalFiles(in: dir) == 0)
}

@Test func deletePurchaseCascadesAndPrunesOrphans() async throws {
    let lib = try LibraryDatabase()
    let s = try await lib.upsertStore(name: "humble")
    let p1 = try await lib.upsertPurchase(Purchase(storeId: s, remoteKey: "a", title: "A"))
    let p2 = try await lib.upsertPurchase(Purchase(storeId: s, remoteKey: "b", title: "B"))

    // edição só de p1 — edição e obra devem ser podadas junto
    var solo = Item(purchaseId: p1, remoteName: "Solo Book", machineName: "solo")
    solo.id = try await lib.upsertItem(solo)
    var d1 = EditionDraft(); d1.title = "Solo Book"
    try await lib.apply(d1, to: solo)
    _ = try await lib.upsertDownload(
        Download(itemId: try #require(solo.id), format: "pdf", url: "https://x"))

    // mesma edição dividida entre p1 e p2 — sobrevive à remoção de p1
    var d2 = EditionDraft(); d2.title = "Shared Book"; d2.isbn13 = "9781234567897"
    var i2 = Item(purchaseId: p1, remoteName: "Shared Book", machineName: "sh1")
    i2.id = try await lib.upsertItem(i2)
    try await lib.apply(d2, to: i2)
    var i3 = Item(purchaseId: p2, remoteName: "Shared Book", machineName: "sh2")
    i3.id = try await lib.upsertItem(i3)
    try await lib.apply(d2, to: i3)
    // item do Humble sem arquivo de livro e "extra" (oferta) e nao entra em Obras
    _ = try await lib.upsertDownload(
        Download(itemId: try #require(i3.id), format: "pdf", url: "https://y"))

    try await lib.deletePurchase(p1)

    #expect(try await lib.purchases().count == 1)
    let works = try await lib.workRows()
    #expect(works.count == 1)
    #expect(works[0].title == "Shared Book")
    #expect(works[0].copies == 1)
}

@Test func deleteItemPrunesOrphanEdition() async throws {
    let lib = try LibraryDatabase()
    let s = try await lib.upsertStore(name: "humble")
    let p = try await lib.upsertPurchase(Purchase(storeId: s, remoteKey: "a", title: "A"))

    var solo = Item(purchaseId: p, remoteName: "Solo Book", machineName: "solo")
    solo.id = try await lib.upsertItem(solo)
    var d1 = EditionDraft(); d1.title = "Solo Book"
    try await lib.apply(d1, to: solo)

    var shared = Item(purchaseId: p, remoteName: "Shared Book", machineName: "sh")
    shared.id = try await lib.upsertItem(shared)
    var d2 = EditionDraft(); d2.title = "Shared Book"
    try await lib.apply(d2, to: shared)

    // apagar o solo remove edição e obra órfãs
    try await lib.deleteItems([try #require(solo.id)])
    var works = try await lib.workRows()
    #expect(works.map(\.title) == ["Shared Book"])

    // apagar a última cópia remove a obra também
    try await lib.deleteItems([try #require(shared.id)])
    works = try await lib.workRows()
    #expect(works.isEmpty)
    #expect(try await lib.items(purchaseId: p).isEmpty)
}

@Test func moveItemToWorkRelinksAndPrunes() async throws {
    let lib = try LibraryDatabase()
    let s = try await lib.upsertStore(name: "humble")
    let p = try await lib.upsertPurchase(Purchase(storeId: s, remoteKey: "a", title: "A"))

    var wrong = Item(purchaseId: p, remoteName: "Livro X", machineName: "x")
    wrong.id = try await lib.upsertItem(wrong)
    var dWrong = EditionDraft(); dWrong.title = "Obra Errada"
    try await lib.apply(dWrong, to: wrong)

    var right = Item(purchaseId: p, remoteName: "Obra Certa", machineName: "y")
    right.id = try await lib.upsertItem(right)
    var dRight = EditionDraft(); dRight.title = "Obra Certa"
    try await lib.apply(dRight, to: right)
    let rightWork = try await lib.workRows().first { $0.title == "Obra Certa" }!.id

    try await lib.moveItemToWork(try #require(wrong.id), workId: rightWork)

    let works = try await lib.workRows()
    #expect(works.count == 1)
    #expect(works[0].title == "Obra Certa")
    #expect(works[0].copies == 2)
}

@Test func updateWorkEditsTitleAndAuthors() async throws {
    let lib = try LibraryDatabase()
    let s = try await lib.upsertStore(name: "humble")
    let p = try await lib.upsertPurchase(Purchase(storeId: s, remoteKey: "a", title: "A"))

    var item = Item(purchaseId: p, remoteName: "Titulo Errdo", machineName: "x")
    item.id = try await lib.upsertItem(item)
    var d = EditionDraft(); d.title = "Titulo Errdo"; d.authors = ["Autor A", "Autor B"]
    try await lib.apply(d, to: item)
    let wid = try await lib.workRows()[0].id

    try await lib.updateWork(wid, title: "Título Certo",
                             authors: ["Autor C", "Autor D"])

    let w = try await lib.workRows()[0]
    #expect(w.title == "Título Certo")
    #expect(w.authors == "Autor C; Autor D")
}

@Test func manualBookCreatesOwnPurchaseAndKind() async throws {
    let lib = try LibraryDatabase()
    let iid = try await lib.addManualBook(
        title: "Livro de Papel", authors: ["Autor X"],
        publisher: "Companhia das Letras", isbn13: "9788535920000",
        pubDate: "1999", kind: "print", format: nil)

    let stores = try await lib.distinctStores()
    #expect(stores.contains("manual"))
    let rows = try await lib.itemRows(store: "manual")
    #expect(rows.count == 1)
    #expect(rows[0].displayTitle == "Livro de Papel")
    let ed = try await lib.editionInfo(itemId: iid)
    #expect(ed?.kind == "print")
    #expect(ed?.publisher == "Companhia das Letras")
    // digital com formato cria download sem arquivo
    let iid2 = try await lib.addManualBook(
        title: "Ebook Loose", authors: [], kind: "digital", format: "epub")
    let dls = try await lib.downloads(itemId: iid2)
    #expect(dls.count == 1 && dls[0].format == "epub")
}

@Test func updateEditionRewritesMetadata() async throws {
    let lib = try LibraryDatabase()
    let s = try await lib.upsertStore(name: "humble")
    let p = try await lib.upsertPurchase(Purchase(storeId: s, remoteKey: "a", title: "A"))
    var item = Item(purchaseId: p, remoteName: "Book", machineName: "x")
    item.id = try await lib.upsertItem(item)
    var d = EditionDraft(); d.title = "Book"; d.publisher = "Wrong Pub"
    try await lib.apply(d, to: item)
    let ed = try await lib.editionInfo(itemId: try #require(item.id))!
    #expect(ed.publisher == "Wrong Pub")

    try await lib.updateEdition(try #require(ed.id), publisher: "Right Pub",
                                pubDate: "2020", isbn13: "9780000000002",
                                isbn10: "", pages: 300, place: "",
                                language: "eng", kind: "print")

    let ed2 = try await lib.editionInfo(itemId: try #require(item.id))!
    #expect(ed2.publisher == "Right Pub")
    #expect(ed2.pubDate == "2020")
    // "9780000000002" tem checksum válido — o fake "...1" agora rejeita
    #expect(ed2.isbn13 == "9780000000002")
    #expect(ed2.pages == 300)
    #expect(ed2.kind == "print")
    #expect(ed2.isbn10 == nil && ed2.place == nil)
}

@Test func setEditionCoverStoresCustomImage() async throws {
    let lib = try LibraryDatabase()
    let s = try await lib.upsertStore(name: "humble")
    let p = try await lib.upsertPurchase(Purchase(storeId: s, remoteKey: "a", title: "A"))
    var item = Item(purchaseId: p, remoteName: "Book", machineName: "x")
    item.id = try await lib.upsertItem(item)
    var d = EditionDraft(); d.title = "Book"
    try await lib.apply(d, to: item)
    let eid = try await lib.editionInfo(itemId: try #require(item.id))!.id!

    // bytes que nao sao imagem: recusados, nada muda (validar antes de trocar)
    await #expect(throws: (any Error).self) {
        try await lib.setEditionCover(eid, imageData: Data(repeating: 0xAB, count: 2000))
    }
    #expect(try await lib.editionInfo(itemId: try #require(item.id))?.coverURL == nil)

    // PNG 1x1 real
    let img = Data(base64Encoded:
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==")!
    try await lib.setEditionCover(eid, imageData: img)

    let ed = try await lib.editionInfo(itemId: try #require(item.id))!
    #expect(ed.coverURL?.scheme == "custom")
    // bytes no PROPRIO banco (cover_blobs), nao em arquivo solto
    #expect(try await lib.coverData(ed.coverURL!) == img)
}

/// Pasta antiga covers/ (vizinha do banco) entra no banco ao abrir e
/// vai pro Lixo so quando TODO arquivo virou linha.
@Test func legacyCoverFolderImportsIntoDatabase() async throws {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("hbs-covers-\(UUID().uuidString)", isDirectory: true)
    let covers = dir.appendingPathComponent("covers", isDirectory: true)
    try FileManager.default.createDirectory(at: covers, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let url = URL(string: "https://covers.openlibrary.org/b/isbn/1-L.jpg")!
    let img = Data(repeating: 0xCD, count: 900)
    try img.write(to: covers.appendingPathComponent(CoverStore.key(url)))

    let lib = try LibraryDatabase(path: dir.appendingPathComponent("lib.sqlite").path)
    #expect(try await lib.coverData(url) == img)
    #expect(!FileManager.default.fileExists(atPath: covers.path))
}

@Test func titleMatchRejectsWrongBookAndAcceptsSubtitles() {
    let m = LibraryDatabase.titleMatches
    // o bug real: slug "a functional approach" prefixava livro nada a ver
    #expect(!m("a functional approach",
               "A functional approach to African communication systems"))
    #expect(!m("Net Zeros and Ones: How Data Erasure Promotes Sustainability",
               "Data Sanitization"))
    #expect(!m("RESTful Web API Patterns & Practices Cookbook",
               "RESTful Web APIs: Services for a Changing World"))
    // query curta: todo token importa — "java" sumir = livro errado
    #expect(!m("A Functional Approach to Java",
               "Biology, A Functional Approach"))
    #expect(!m("Hacking, 2nd edition", "Hacking for Dummies"))
    // título de palavra única exato casa; ampliado fica pendente
    #expect(m("Metasploit", "Metasploit") && m("Rust", "Rust"))
    #expect(!m("FastAPI", "FastAPI Cookbook"))
    // legitimos: titulo igual, subtitulo adicionado, sufixo de edicao
    #expect(m("A Functional Approach to Java", "A Functional Approach to Java"))
    #expect(m("Mastering Python Networking - Fourth Edition",
              "Mastering Python Networking"))
    #expect(m("Python Cookbook",
              "Python Cookbook: Recipes for Mastering Python 3"))
    #expect(m("sed and awk Pocket Reference", "sed & awk"))
    // query curta enterrada no meio do resultado: rejeita mesmo sendo o mesmo
    // livro — pendente seguro, recupera por ISBN da URL quando houver
    #expect(!m("Think Java, 2nd Edition",
               "Think Java: How to Think Like a Computer Scientist"))
    // palavra a mais no titulo PRINCIPAL e outro livro; depois do separador
    // e subtitulo, por maior que seja
    #expect(!m("Clean Code", "Clean Code in Python"))
    #expect(!m("Learning Python", "Learning Python Design Patterns"))
    #expect(m("Clean Code", "Clean Code: A Handbook of Agile Software Craftsmanship"))
    #expect(m("Hands-On Concurrency with Rust",
              "Hands-On Concurrency with Rust: Confidently build memory-safe, parallel, and efficient software in Rust"))
    #expect(m("Blockchain Security from the Bottom Up: Securing and Preventing Attacks on Cryptocurrencies, Decentralized Applications, NFTs, and Smart Contracts",
              "Blockchain Security from the Bottom Up"))
    #expect(m("Software Transparency: Supply Chain Security in an Era of a Decade",
              "Software Transparency"))
}

@Test func quarantineReturnsWrongEditionsToQueue() async throws {
    let lib = try LibraryDatabase()
    let s = try await lib.upsertStore(name: "humble")
    let p = try await lib.upsertPurchase(Purchase(storeId: s, remoteKey: "a", title: "B"))
    var good = Item(purchaseId: p, remoteName: "Think Java", machineName: "a")
    var bad = Item(purchaseId: p, remoteName: "A Functional Approach to Java",
                   machineName: "b")
    good.id = try await lib.upsertItem(good)
    bad.id = try await lib.upsertItem(bad)
    for id in [good.id!, bad.id!] { // livros do Humble tem arquivo
        _ = try await lib.upsertDownload(Download(itemId: id, format: "epub"))
    }
    var dg = EditionDraft(); dg.title = "Think Java"
    var db = EditionDraft()
    db.title = "A functional approach to African communication systems"
    try await lib.apply(dg, to: good)
    try await lib.apply(db, to: bad)

    // so lista: nada muda
    #expect(try await lib.quarantineMismatchedEditions().count == 1)
    #expect(try await lib.pendingItemIds().contains(bad.id!) == false)
    let bad2 = try await lib.quarantineMismatchedEditions(apply: true)
    #expect(bad2.count == 1)
    #expect(bad2[0].id == bad.id)
    // item errado volta pra fila; o certo fica
    let pend = try await lib.pendingItemIds()
    #expect(pend.contains(bad.id!) && !pend.contains(good.id!))
    // obra renomeada A MAO deixa de casar com o nome da loja: nao e erro
    let wid = try #require(try await lib.editionInfo(itemId: good.id!)?.workId)
    try await lib.updateWork(wid, title: "Pensando em Java", authors: [])
    #expect(try await lib.quarantineMismatchedEditions().isEmpty)
    #expect(try await lib.editionInfo(itemId: good.id!) != nil)
}

@Test func publisherPassFillsCoverAndDescription() async throws {
    let lib = try LibraryDatabase()
    let s = try await lib.upsertStore(name: "humble")
    let p = try await lib.upsertPurchase(Purchase(storeId: s, remoteKey: "a", title: "B"))
    var item = Item(purchaseId: p, remoteName: "Art of R Programming",
                    machineName: "artofr",
                    extras: #"{"url":"https://nostarch.com/artofrprogramming"}"#)
    item.id = try await lib.upsertItem(item)
    var d = EditionDraft(); d.title = "Art of R Programming"
    try await lib.apply(d, to: item)

    let n = try await lib.publisherPass { url in
        #expect(url == "https://nostarch.com/artofrprogramming")
        var r = PublisherMeta.Result()
        r.cover = "https://nostarch.com/sites/default/files/artofr.jpg"
        r.description = "Sinopse oficial da editora."
        return r
    }
    #expect(n == 1)
    let info = try await lib.editionInfo(itemId: item.id!)
    #expect(info?.coverURL?.absoluteString
        == "https://nostarch.com/sites/default/files/artofr.jpg")
    #expect(info?.description == "Sinopse oficial da editora.")

    // pub_try marcado → segunda passada não re-busca
    let again = try await lib.publisherPass { _ in
        Issue.record("edição marcada não deve re-buscar")
        return PublisherMeta.Result()
    }
    #expect(again == 0)
}

@Test func sortModesCoverAuthorPubYearAndPurchases() async throws {
    let lib = try LibraryDatabase()
    let s = try await lib.upsertStore(name: "humble")
    // bundles com títulos/datas cruzados: Z é o mais antigo, A o mais novo
    let pOld = try await lib.upsertPurchase(Purchase(
        storeId: s, remoteKey: "old", title: "Zulu Bundle",
        purchasedAt: "2020-01-01T00:00:00Z"))
    let pNew = try await lib.upsertPurchase(Purchase(
        storeId: s, remoteKey: "new", title: "Alpha Bundle",
        purchasedAt: "2024-01-01T00:00:00Z"))

    _ = try await lib.upsertItem(Item(purchaseId: pOld, remoteName: "AAA", machineName: "a"))
    _ = try await lib.upsertItem(Item(purchaseId: pNew, remoteName: "ZZZ", machineName: "z"))

    try await lib.enrichMissing { title, _ in
        var d = EditionDraft()
        d.title = title
        if title == "AAA" {
            d.authors = ["Zoe Last"]; d.publisher = "Zed"; d.pubDate = "2024"
        } else {
            d.authors = ["Amy First"]; d.publisher = "Aye"; d.pubDate = "1999"
        }
        return d
    }

    // por autor: Amy antes de Zoe
    let byAuthor = try await lib.itemRows(sort: .author)
    #expect(byAuthor.map(\.remoteName) == ["ZZZ", "AAA"])
    // por ano de publicação: 2024 antes de 1999 (mais recente primeiro)
    let byYear = try await lib.itemRows(sort: .pubYear)
    #expect(byYear.map(\.remoteName) == ["AAA", "ZZZ"])

    // obras seguem as mesmas chaves
    let wAuthor = try await lib.workRows(sort: .author)
    #expect(wAuthor.map(\.title) == ["ZZZ", "AAA"])
    let wYear = try await lib.workRows(sort: .pubYear)
    #expect(wYear.map(\.title) == ["AAA", "ZZZ"])

    // bundles: padrão é compra recente; "nome" ordena por título
    let recent = try await lib.purchaseRows()
    #expect(recent.map(\.title) == ["Alpha Bundle", "Zulu Bundle"])
    let byTitle = try await lib.purchaseRows(sort: .title)
    #expect(byTitle.map(\.title) == ["Alpha Bundle", "Zulu Bundle"])
    // ...e com nomes invertidos ainda é ordem alfabética, não cronológica
    _ = try await lib.upsertPurchase(Purchase(
        storeId: s, remoteKey: "mid", title: "Beta Bundle",
        purchasedAt: "2022-01-01T00:00:00Z"))
    #expect(try await lib.purchaseRows(sort: .title).map(\.title)
        == ["Alpha Bundle", "Beta Bundle", "Zulu Bundle"])
}

/// Versões de capa: toda fonte fica registrada como alternativa —
/// trocar a selecionada nunca perde a anterior.
@Test func coverVersionsAreTracked() async throws {
    let lib = try LibraryDatabase()
    let storeId = try await lib.upsertStore(name: "humble")
    let p = try await lib.upsertPurchase(
        Purchase(storeId: storeId, remoteKey: "a", title: "B"))
    var i1 = Item(purchaseId: p, remoteName: "Book")
    i1.id = try await lib.upsertItem(i1)
    var d = EditionDraft()
    d.title = "Book"; d.isbn13 = "9781234567897"
    d.cover = "https://books.google.com/thumb.jpg"; d.source = "google"
    try await lib.apply(d, to: i1)
    let eid = try #require(try await lib.editionInfo(itemId: i1.id!)?.id)

    // capa do apply entra como versao selecionada
    var vs = try await lib.editionCovers(eid)
    #expect(vs.count == 1)
    #expect(vs[0].selected && vs[0].source == "google")

    // oferta da editora nao rouba a selecao — vira alternativa
    _ = try await lib.addCoverCandidate(eid, url: "https://packt.com/c.png")
    vs = try await lib.editionCovers(eid)
    #expect(vs.count == 2)
    #expect(vs.filter(\.selected).count == 1)
    #expect(vs.first { $0.source == "publisher" }?.selected == false)

    // escolher a alternativa troca extras.cover e os flags
    try await lib.selectEditionCover(eid, url: "https://packt.com/c.png")
    let info = try await lib.editionInfo(itemId: i1.id!)
    #expect(info?.coverURL?.absoluteString == "https://packt.com/c.png")
    vs = try await lib.editionCovers(eid)
    #expect(vs.first { $0.source == "publisher" }?.selected == true)
    #expect(vs.first { $0.source == "google" }?.selected == false)

    // capa extraida do arquivo entra como mais uma versao
    _ = try await lib.addCoverCandidate(eid, url: "book://cover/abc",
                                      source: "book")
    vs = try await lib.editionCovers(eid)
    #expect(vs.count == 3)
    #expect(vs.filter(\.selected).count == 1)
}

/// Extrator de capa: monta um EPUB mínimo de verdade (zip com
/// container.xml + OPF EPUB3 + png) e verifica que sai o arquivo certo.
@Test func epubCoverExtraction() throws {
    let fm = FileManager.default
    let dir = fm.temporaryDirectory
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
    try fm.createDirectory(at: dir.appendingPathComponent("META-INF"),
                           withIntermediateDirectories: true)
    try fm.createDirectory(at: dir.appendingPathComponent("OEBPS"),
                           withIntermediateDirectories: true)
    try """
    <?xml version="1.0"?>
    <container><rootfiles>
      <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
    </rootfiles></container>
    """.write(to: dir.appendingPathComponent("META-INF/container.xml"),
              atomically: true, encoding: .utf8)
    try """
    <?xml version="1.0"?>
    <package><manifest>
      <item id="c" href="cover.png" media-type="image/png" properties="cover-image"/>
    </manifest></package>
    """.write(to: dir.appendingPathComponent("OEBPS/content.opf"),
              atomically: true, encoding: .utf8)
    let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
    try png.write(to: dir.appendingPathComponent("OEBPS/cover.png"))
    let epub = dir.appendingPathComponent("t.epub")
    let p = Process()
    p.executableURL = URL(filePath: "/usr/bin/zip")
    p.arguments = ["-qr", epub.path, "."]
    p.currentDirectoryURL = dir
    try p.run(); p.waitUntilExit()
    #expect(p.terminationStatus == 0)
    #expect(BookCoverExtractor.epubCover(epub.path) == png)
    try? fm.removeItem(at: dir)
}

@Test func downloadCheckStatesAndMd5Repair() async throws {
    let lib = try LibraryDatabase()
    let s = try await lib.upsertStore(name: "humble")
    let p = try await lib.upsertPurchase(Purchase(storeId: s, remoteKey: "gk1", title: "B"))
    let i = try await lib.upsertItem(Item(purchaseId: p, remoteName: "Book"))

    // pdf: vinculado e em disco; epub: vinculo quebrado; zip: sem vinculo
    let fm = FileManager.default
    let dir = fm.temporaryDirectory.appendingPathComponent("hbs-dl-\(UUID().uuidString)")
    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: dir) }
    let payload = Data("livro".utf8)
    let file = dir.appendingPathComponent("b.pdf")
    try payload.write(to: file)
    let md5 = Insecure.MD5.hash(data: payload)
        .map { String(format: "%02x", $0) }.joined()

    _ = try await lib.upsertDownload(Download(itemId: i, format: "pdf",
        sizeBytes: Int64(payload.count), url: "https://x/b.pdf", md5: md5))
    _ = try await lib.upsertDownload(Download(itemId: i, format: "epub",
        url: "https://x/b.epub"))
    _ = try await lib.upsertDownload(Download(itemId: i, format: "zip",
        url: "https://x/b.zip"))
    // vinculos diretos no banco pra simular estados
    try await lib.db.write { d in
        try d.execute(sql: "UPDATE downloads SET local_path=? WHERE format='pdf'",
                      arguments: [file.path])
        try d.execute(sql: "UPDATE downloads SET local_path='/tmp/sumiu.epub' WHERE format='epub'")
    }

    var rows = try await lib.downloadCheck(gamekey: "gk1")
    #expect(rows.count == 1)
    let fmts = Dictionary(uniqueKeysWithValues:
        rows[0].formats.map { ($0.format, $0.state) })
    #expect(fmts["pdf"] == "ok")
    #expect(fmts["epub"] == "sumiu")
    #expect(fmts["zip"] == "falta")
    #expect(rows[0].pending.sorted() == ["epub", "zip"])

    // arquivo movido: linkLocalFiles repara pelo md5 → vira ok
    try await lib.db.write { d in
        try d.execute(sql: "UPDATE downloads SET local_path='/tmp/velho.pdf' WHERE format='pdf'")
    }
    _ = try await lib.linkLocalFiles(in: dir)
    rows = try await lib.downloadCheck(gamekey: "gk1")
    let pdf = rows[0].formats.first { $0.format == "pdf" }
    #expect(pdf?.state == "ok")
    #expect(pdf?.localPath?.hasSuffix("/b.pdf") == true)

    // pedido sem itens com downloads → lista vazia (nao erro)
    _ = try await lib.upsertPurchase(Purchase(storeId: s, remoteKey: "gk2", title: "Vazio"))
    #expect(try await lib.downloadCheck(gamekey: "gk2").isEmpty)
}

@Test func mobiCoverExtraction() throws {
    // PalmDB minimo: rec0 = header MOBI+EXTH(CoverOffset=1),
    // rec1 = "texto", rec2 = imagem jpeg (firstImageIndex=1 + offset 1)
    var d = Data(count: 78 + 3 * 8)
    func w16(_ v: Int, _ o: Int) { d[o] = UInt8(v >> 8); d[o + 1] = UInt8(v & 0xFF) }
    func w32(_ v: Int, _ o: Int) {
        d[o] = UInt8(v >> 24); d[o + 1] = UInt8(v >> 16)
        d[o + 2] = UInt8(v >> 8); d[o + 3] = UInt8(v & 0xFF)
    }
    let nRec = 3
    w16(nRec, 76)
    var recs: [Data] = []
    var r0 = Data(count: 300)
    r0.replaceSubrange(16 ..< 20, with: "MOBI".utf8)
    // mlen=200 -> EXTH em 16+4+200=220; firstImageIndex=1; flags EXTH on
    r0[20] = 0; r0[21] = 0; r0[22] = 0; r0[23] = 200
    r0[111] = 1 // firstImageIndex = 1 (u32 em 108)
    r0[128] = 0; r0[129] = 0; r0[130] = 0; r0[131] = 0x40
    r0.replaceSubrange(220 ..< 224, with: "EXTH".utf8)
    r0[224] = 0; r0[225] = 0; r0[226] = 0; r0[227] = 20  // exth len
    r0[228] = 0; r0[229] = 0; r0[230] = 0; r0[231] = 1  // n tags
    r0[232] = 0; r0[233] = 0; r0[234] = 0; r0[235] = 201 // CoverOffset
    r0[236] = 0; r0[237] = 0; r0[238] = 0; r0[239] = 12  // tag len
    r0[240] = 0; r0[241] = 0; r0[242] = 0; r0[243] = 1   // offset=1
    recs.append(r0)
    recs.append(Data("pagina de texto".utf8))
    let jpeg = Data([0xFF, 0xD8, 0xFF, 0xE0] + Array(repeating: 0xAB, count: 64))
    recs.append(jpeg)
    var off = 78 + nRec * 8
    for i in 0 ..< nRec { w32(off, 78 + i * 8); off += recs[i].count }
    for r in recs { d.append(r) }
    let f = FileManager.default.temporaryDirectory
        .appendingPathComponent("t-\(UUID().uuidString).mobi")
    try d.write(to: f)
    defer { try? FileManager.default.removeItem(at: f) }
    #expect(BookCoverExtractor.mobiCover(f.path) == jpeg)
    // bytes JPEG falsos (sem dimensoes) nao tem forma de capa: extract recusa
    #expect(BookCoverExtractor.extract(from: f.path, format: "mobi") == nil)
    // arquivo truncado / nao-mobi → nil, sem crash
    #expect(BookCoverExtractor.mobiCover("/etc/hosts") == nil)
}

/// Durabilidade: commit com fsync (synchronous=FULL = 2) — WAL+NORMAL
/// podia perder os ultimos commits numa queda de energia.
@Test func databaseCommitsAreFullySynced() async throws {
    let path = FileManager.default.temporaryDirectory
        .appendingPathComponent("hbs-sync-\(UUID().uuidString).sqlite").path
    defer {
        for s in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path + s) }
    }
    let lib = try LibraryDatabase(path: path)
    let mode = try await lib.pragma("synchronous")
    #expect(mode == 2)
    let fk = try await lib.pragma("foreign_keys")
    #expect(fk == 1)
}

/// Automacao visivel: chave nunca gravada = comportamento historico
/// (ligado), menos o cookie do Safari, que nasce DESLIGADO (desencorajado);
/// desligada, o Safari nao e lido por NENHUM caminho.
@Test func automationPrefsDefaultsAndSafariGate() {
    // PrefStore.shared sem banco nos testes: so memoria
    #expect(AutomationPrefs.flag("teste.nunca.gravada"))
    #expect(!AutomationPrefs.flag("teste.nunca.gravada.2", default: false))
    PrefStore.shared.set(AutomationPrefs.readSafariKey, false)
    #expect(!AutomationPrefs.readSafariSession)
    #expect(SafariCookies.humbleSession() == nil)
}

/// Esqueleto com icon do Humble: capa entra em extras E no registro
/// edition_covers (antes so no extras — 26 edicoes "sem capa" no seletor).
@Test func skeletonIconIsRegisteredAsCover() async throws {
    let lib = try LibraryDatabase()
    let s = try await lib.upsertStore(name: "humble")
    let p = try await lib.upsertPurchase(Purchase(storeId: s, remoteKey: "k", title: "B"))
    let icon = "https://hb.imgix.net/abc.png"
    _ = try await lib.upsertItem(Item(purchaseId: p, remoteName: "Some Book",
                                      machineName: "m",
                                      extras: #"{"icon":"\#(icon)","payee":"Packt"}"#))
    _ = try await lib.createSkeletalEditions()
    let eid = try #require(try await lib.items(purchaseId: p)[0].editionId)
    let covers = try await lib.editionCovers(eid)
    #expect(covers.map(\.url) == [icon])
    #expect(covers.first?.selected == true)
}

/// Autor: ISBN primeiro, depois titulo; so grava quando o titulo do
/// resultado bate. Fonte errada nao doa autor; sinopse vazia aproveitada.
@Test func fillMissingWorkDataRequiresTitleMatch() async throws {
    let lib = try LibraryDatabase()
    let s = try await lib.upsertStore(name: "humble")
    let p = try await lib.upsertPurchase(Purchase(storeId: s, remoteKey: "k", title: "B"))
    for (name, isbn) in [("DuckDB: Up and Running", "9781098159689"),
                         ("Linux Basics for Hackers", "9781593278557")] {
        var item = Item(purchaseId: p, remoteName: name, machineName: isbn)
        item.id = try await lib.upsertItem(item)
        _ = try await lib.upsertDownload(Download(itemId: item.id!, format: "pdf"))
        var d = EditionDraft(); d.title = name; d.isbn13 = isbn
        try await lib.apply(d, to: item)
    }
    let n = try await lib.fillMissingWorkData(isbnFetch: { isbn in
        var d = EditionDraft()
        if isbn == "9781098159689" {
            d.title = "DuckDB: Up and Running"; d.authors = ["Wei-Meng Lee"]
            d.description = "Analytics in-process."
        } else {
            d.title = "Cooking for Cats"; d.authors = ["Wrong Person"] // outro livro
        }
        return d
    }, titleFetch: { _, _ in nil })
    #expect(n == 1)
    let rows = try await lib.workRows()
    #expect(rows.first { $0.title.hasPrefix("DuckDB") }?.authors == "Wei-Meng Lee")
    #expect(rows.first { $0.title.hasPrefix("Linux") }?.authors ?? "" == "")
}

/// Jogo (so instalador) e oferta (sem arquivo) do Humble nao sao livros:
/// fora da fila de pendentes. Livro manual sem arquivo continua livro.
@Test func nonBooksAreNotPending() async throws {
    let lib = try LibraryDatabase()
    let humble = try await lib.upsertStore(name: "humble")
    let other = try await lib.upsertStore(name: "fisico")
    let p = try await lib.upsertPurchase(Purchase(storeId: humble, remoteKey: "k", title: "B"))
    let q = try await lib.upsertPurchase(Purchase(storeId: other, remoteKey: "m", title: "M"))
    let game = try await lib.upsertItem(Item(purchaseId: p, remoteName: "BeamNG.drive", machineName: "g"))
    _ = try await lib.upsertDownload(Download(itemId: game, format: "installer"))
    _ = try await lib.upsertItem(Item(purchaseId: p, remoteName: "Suscription Offer", machineName: "o"))
    let book = try await lib.upsertItem(Item(purchaseId: p, remoteName: "Real Book", machineName: "b"))
    _ = try await lib.upsertDownload(Download(itemId: book, format: "pdf"))
    let manual = try await lib.upsertItem(Item(purchaseId: q, remoteName: "Paper Book", machineName: "x"))
    #expect(Set(try await lib.pendingItemIds()) == [book, manual])
}

/// Apple Books: casa por titulo, separa autores "A, B & C", limpa HTML
/// da sinopse, capa em 600px; titulo de outro livro e ignorado.
@Test func appleBooksParsesMatchingResult() throws {
    let json = #"""
    {"resultCount":2,"results":[
     {"trackName":"Cooking for Cats","artistName":"X"},
     {"trackName":"Agile Application Security: Enabling Security in a Continuous Delivery Pipeline",
      "artistName":"Laura Bell, Michael Brunton-Spall & Jim Bird",
      "releaseDate":"2017-09-08T07:00:00Z",
      "description":"<b>Secure</b> agile.<br />Done &amp; dusted.",
      "artworkUrl100":"https://is1.mzstatic.com/a/100x100bb.jpg",
      "genres":["Books","Security"],"trackId":123}]}
    """#
    let d = try #require(AppleBooks.parse(Data(json.utf8), title: "Agile Application Security"))
    #expect(d.title == "Agile Application Security")
    #expect(d.subtitle == "Enabling Security in a Continuous Delivery Pipeline")
    #expect(d.authors == ["Laura Bell", "Michael Brunton-Spall", "Jim Bird"])
    #expect(d.pubDate == "2017")
    #expect(d.description == "Secure agile.\nDone & dusted.")
    #expect(d.cover == "https://is1.mzstatic.com/a/600x600bb.jpg")
    #expect(d.categories == ["Security"])
    #expect(AppleBooks.parse(Data(json.utf8), title: "Linux Basics for Hackers") == nil)
}

/// Obra com autor mas sem sinopse: so a sinopse entra, autor nao muda.
@Test func fillMissingWorkDataFillsOnlyMissingDescription() async throws {
    let lib = try LibraryDatabase()
    let s = try await lib.upsertStore(name: "humble")
    let p = try await lib.upsertPurchase(Purchase(storeId: s, remoteKey: "k", title: "B"))
    var item = Item(purchaseId: p, remoteName: "Dive into Data Science", machineName: "d")
    item.id = try await lib.upsertItem(item)
    _ = try await lib.upsertDownload(Download(itemId: item.id!, format: "epub"))
    var d = EditionDraft(); d.title = "Dive into Data Science"; d.authors = ["Bradford Tuckfield"]
    try await lib.apply(d, to: item)
    let n = try await lib.fillMissingWorkData(isbnFetch: { _ in nil }, titleFetch: { _, _ in
        var r = EditionDraft(); r.title = "Dive into Data Science"
        r.authors = ["Someone Else"]; r.description = "Data science with Python."
        return r
    })
    #expect(n == 1)
    let w = try #require(try await lib.workRows().first)
    #expect(w.authors == "Bradford Tuckfield")
    let info = try #require(try await lib.editionInfo(itemId: item.id!))
    #expect(info.description == "Data science with Python.")
}

/// Apple com dois livros homonimos de autores diferentes: nao chuta.
@Test func appleBooksRejectsAmbiguousHomonyms() {
    let json = #"""
    {"results":[{"trackName":"SQL Pocket Guide","artistName":"Katie Ball"},
                {"trackName":"SQL Pocket Guide","artistName":"Alice Zhao"}]}
    """#
    #expect(AppleBooks.parse(Data(json.utf8), title: "SQL Pocket Guide") == nil)
}

/// Arquivo das respostas: chave sem credencial, so texto, validade,
/// 404 lembrado — e o RateGate responde do arquivo SEM rede (host
/// .invalid nao resolve: se fosse a rede, o teste falharia).
@Test func sourceArchiveServesWithoutNetwork() async throws {
    let path = FileManager.default.temporaryDirectory
        .appendingPathComponent("hbs-arch-\(UUID().uuidString).sqlite").path
    defer { for s in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path + s) } }
    let lib = try LibraryDatabase(path: path)
    SharedDatabase.attach(lib)
    defer { SharedDatabase.set(nil) }

    let u = URL(string: "https://books.example.invalid/v1?q=isbn:1&key=SECRET")!
    #expect(SourceArchive.key(u) == "https://books.example.invalid/v1?q=isbn:1")
    #expect(SourceArchive.isText(Data(" {\"a\":1}".utf8)))
    #expect(!SourceArchive.isText(Data([0xFF, 0xD8, 0xFF]))) // jpeg

    let body = Data(#"{"title":"X"}"#.utf8)
    SourceArchive.store(u, status: 200, body: body)
    let (d, r) = try await RateGate.shared.data(from: u)
    #expect(d == body && r.statusCode == 200)

    let gone = URL(string: "https://books.example.invalid/missing")!
    SourceArchive.store(gone, status: 404, body: Data())
    await #expect(throws: RateGate.HTTPStatus.self) {
        _ = try await RateGate.shared.data(from: gone)
    }
    // vencido nao serve: 200 vale 180 dias
    let old = Date().addingTimeInterval(-200 * 86400)
    SourceArchive.store(u, status: 200, body: body, now: old)
    #expect(SourceArchive.lookup(u) == nil)
    // imagem nao e arquivada
    let img = URL(string: "https://books.example.invalid/c.jpg")!
    SourceArchive.store(img, status: 200, body: Data([0xFF, 0xD8, 0xFF]))
    #expect(SourceArchive.lookup(img) == nil)
    // bloqueio gravado no banco (por outro processo) vale aqui, sem JSON
    try await lib.db.write {
        try $0.execute(sql: "INSERT INTO host_blocks(host, until) VALUES(?,?)",
                       arguments: ["blocked.example.invalid", Date().addingTimeInterval(3600)])
    }
    #expect(await RateGate().isBlocked("blocked.example.invalid"))
    #expect(await !RateGate().isBlocked("free.example.invalid"))
    // espera exponencial: 503 comeca em 1 min, cota em 15 min, dobra, teto 24 h
    #expect(RateGate.cooldown(status: 503, strike: 1) == 60)
    #expect(RateGate.cooldown(status: 503, strike: 3) == 240)
    #expect(RateGate.cooldown(status: 429, strike: 1) == 900)
    #expect(RateGate.cooldown(status: 429, strike: 2) == 1800)
    #expect(RateGate.cooldown(status: 429, strike: 30) == 86_400)
    // chave nova salva: unblock tira do banco — outro processo deixa de ver
    let g = RateGate()
    await g.unblock("blocked.example.invalid")
    #expect(await !g.isBlocked("blocked.example.invalid"))
    #expect(await !RateGate().isBlocked("blocked.example.invalid"))
}

/// Sync incremental: so pula pedido do Humble com payload gravado ha
/// menos de 30 dias; antigo (revisao mensal) e sem payload voltam.
@Test func recentlySyncedKeysSkipsOnlyFreshHumbleOrders() async throws {
    let lib = try LibraryDatabase()
    let h = try await lib.upsertStore(name: "humble")
    _ = try await lib.upsertPurchase(Purchase(storeId: h, remoteKey: "fresh", title: "A",
                                              remotePayload: "{}"))
    _ = try await lib.upsertPurchase(Purchase(storeId: h, remoteKey: "old", title: "B",
                                              remotePayload: "{}"))
    _ = try await lib.upsertPurchase(Purchase(storeId: h, remoteKey: "nopayload", title: "C"))
    try await lib.db.write { d in
        try d.execute(sql: "UPDATE purchases SET synced_at = datetime('now','-40 days') WHERE remote_key='old'")
    }
    #expect(try await lib.recentlySyncedKeys() == ["fresh"])
}

/// Guarda: enriquecimento que perde ISBN e DESFEITO (banco volta ao
/// snapshot); o que so acrescenta e mantido.
@Test func guardedRunRevertsDamageAndKeepsAdditions() async throws {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("hbs-guard-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let lib = try LibraryDatabase(path: dir.appendingPathComponent("lib.sqlite").path)
    let s = try await lib.upsertStore(name: "humble")
    let p = try await lib.upsertPurchase(Purchase(storeId: s, remoteKey: "k", title: "B"))
    var item = Item(purchaseId: p, remoteName: "Some Book", machineName: "m")
    item.id = try await lib.upsertItem(item)
    _ = try await lib.upsertDownload(Download(itemId: item.id!, format: "pdf"))
    var d = EditionDraft(); d.title = "Some Book"; d.isbn13 = "9781593278557"
    try await lib.apply(d, to: item)

    // estraga: apaga o ISBN → guarda desfaz
    let bad = try await lib.guarded(snapshotDir: dir) {
        try await lib.db.write { try $0.execute(sql: "UPDATE editions SET isbn13=NULL, isbn10=NULL") }
        return 1
    }
    #expect(bad.result == nil)
    #expect(bad.damage.isbnLost == 1)
    #expect(try await lib.editionInfo(itemId: item.id!)?.isbn13 == "9781593278557")

    // so acrescenta: autor novo → mantido
    let good = try await lib.guarded(snapshotDir: dir) {
        try await lib.fillMissingWorkData(isbnFetch: { _ in
            var r = EditionDraft(); r.title = "Some Book"; r.authors = ["A. Writer"]; return r
        }, titleFetch: { _, _ in nil })
    }
    #expect(good.damage.isClean)
    #expect(try await lib.workRows().first?.authors == "A. Writer")
    // snapshot temporario some
    #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path)
        .filter { $0.hasPrefix("pre-enrich-run-") }.isEmpty)
}

/// O app escreve no mesmo arquivo enquanto o enriquecimento roda: o guarda
/// desfaz SO o que o enriquecimento estragou, nunca o que o app gravou —
/// e o que o app apaga/edita nao conta como dano do enriquecimento.
@Test func guardRevertsOnlyItsOwnChanges() async throws {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("hbs-guard2-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let path = dir.appendingPathComponent("lib.sqlite").path
    let lib = try LibraryDatabase(path: path)
    let s = try await lib.upsertStore(name: "humble")
    let p = try await lib.upsertPurchase(Purchase(storeId: s, remoteKey: "k", title: "B"))
    var built: [Int64] = []
    for (n, isbn) in [("Book A", "9781593278557"), ("Book B", "9781492077213"), ("Book C", "9781617294136")] {
        var it = Item(purchaseId: p, remoteName: n, machineName: n)
        it.id = try await lib.upsertItem(it)
        var d = EditionDraft(); d.title = n; d.isbn13 = isbn; d.authors = ["Au " + n]
        try await lib.apply(d, to: it)
        built.append(it.id!)
    }
    let ids = built
    // o "app": outra conexao no mesmo arquivo (outro processo, na vida real)
    let app = try DatabaseQueue(path: path)
    let eidA = try #require(try await lib.editionInfo(itemId: ids[0])?.id)

    // 1. enriquecimento estraga o ISBN de A; app no meio muda opcao, troca a
    //    editora de B e apaga C → so o ISBN de A volta
    let bad = try await lib.guarded(snapshotDir: dir) {
        try await lib.db.write { d in
            try d.execute(sql: "UPDATE editions SET isbn13=NULL WHERE id=?", arguments: [eidA])
            try d.execute(sql: "UPDATE editions SET pages=123 WHERE id=?", arguments: [eidA])
        }
        try await app.write { d in
            try d.execute(sql: "INSERT INTO app_prefs(key,value,updated_at) VALUES('x','1',datetime('now'))")
            try d.execute(sql: """
                UPDATE editions SET publisher='Editada no app'
                WHERE id=(SELECT edition_id FROM items WHERE id=?)
                """, arguments: [ids[1]])
            try d.execute(sql: "DELETE FROM items WHERE id=?", arguments: [ids[2]])
        }
        return 1
    }
    #expect(bad.result == nil)
    #expect(bad.damage.isbnLost == 1)
    #expect(bad.damage.itemsGone == 0, "exclusao feita pelo app nao e dano do enriquecimento")
    let a = try #require(try await lib.editionInfo(itemId: ids[0]))
    #expect(a.isbn13 == "9781593278557")
    #expect(a.pages == nil, "mudanca do enriquecimento desfeita junto")
    #expect(try await lib.editionInfo(itemId: ids[1])?.publisher == "Editada no app")
    #expect(try await lib.editionInfo(itemId: ids[2]) == nil, "item apagado pelo app continua apagado")
    #expect(try await app.read { try String.fetchOne($0, sql: "SELECT value FROM app_prefs WHERE key='x'") } == "1")

    // 2. so o app mexe (apaga um livro) → nada e desfeito
    let clean = try await lib.guarded(snapshotDir: dir) {
        try await app.write { try $0.execute(sql: "DELETE FROM items WHERE id=?", arguments: [ids[1]]) }
        return 2
    }
    #expect(clean.result == 2)
    #expect(clean.damage.isClean)

    // 3. enriquecimento lanca erro depois de estragar → confere e desfaz
    struct Boom: Error {}
    await #expect(throws: Boom.self) {
        _ = try await lib.guarded(snapshotDir: dir) {
            try await lib.db.write {
                try $0.execute(sql: "DELETE FROM work_authors WHERE work_id=(SELECT work_id FROM editions WHERE id=?)",
                               arguments: [eidA])
            }
            throw Boom()
        }
    }
    #expect(try await lib.editionInfo(itemId: ids[0])?.authors == "Au Book A")
    // triggers do log saem; proveniencia continua ligada
    let left = try await lib.db.read {
        try String.fetchAll($0, sql: "SELECT name FROM temp.sqlite_master WHERE type='trigger' AND name LIKE 'undo%'")
    }
    #expect(left.isEmpty)
    try await lib.db.write { try $0.execute(sql: "UPDATE editions SET place='X' WHERE id=?", arguments: [eidA]) }
    #expect(try await lib.fieldSources(itemId: ids[0]).contains { $0.field == "local" })
}

/// Copia diaria: uma por dia, mantem as 7 mais recentes.
@Test func dailyBackupOncePerDayKeepsSeven() async throws {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("hbs-bk-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let lib = try LibraryDatabase()
    for day in 0..<10 {
        let when = Date(timeIntervalSince1970: 1_790_000_000 + Double(day) * 86400)
        #expect(try await lib.dailyBackup(dir: dir, now: when) != nil)
        #expect(try await lib.dailyBackup(dir: dir, now: when) == nil) // mesmo dia
    }
    let files = try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted()
    // 7 mais recentes + a primeira do mes (ultima copia antiga nao some)
    #expect(files.count == 8)
    #expect(files.first == "library-2026-09-21.sqlite")
    // 200 dias: 7 diarias + no maximo 6 mensais; nada de arquivo temporario
    for day in 10..<200 {
        _ = try await lib.dailyBackup(dir: dir, now: Date(timeIntervalSince1970: 1_790_000_000 + Double(day) * 86400))
    }
    let all = try FileManager.default.contentsOfDirectory(atPath: dir.path)
    #expect(all.count <= 13 && all.count >= 7 + 5, "\(all.sorted())")
    #expect(!all.contains { $0.hasPrefix(".tmp-") })
}

/// Disco externo desplugado nao e "arquivo sumido".
@Test func localFileStatusSeparatesOfflineVolumeFromMissing() {
    let mounted: Set<String> = ["/Volumes/SSD", "/Users/m/a.pdf"]
    let ex: (String) -> Bool = { mounted.contains($0) }
    #expect(LocalFileStatus.of("/Users/m/a.pdf", exists: ex) == .present)
    #expect(LocalFileStatus.of("/Volumes/Menon1TBSSD/Livros/x.pdf", exists: ex)
            == .volumeOffline("Menon1TBSSD"))
    #expect(LocalFileStatus.of("/Volumes/SSD/gone.pdf", exists: ex) == .missing)
    #expect(LocalFileStatus.of("/Users/m/gone.pdf", exists: ex) == .missing)
}

/// Offline/todas barradas = Unreachable (nao "nao achei"); uma fonte que
/// responde vazio ou 404 = nao achei. Unreachable nao marca "tentado".
@Test func unreachableIsNotNotFound() async throws {
    struct Down: Error {}
    let down: MetadataSources.Source = { _ in throw Down() }
    let empty: MetadataSources.Source = { _ in nil }
    let gone: MetadataSources.Source = { _ in throw RateGate.HTTPStatus(code: 404) }
    await #expect(throws: MetadataSources.Unreachable.self) {
        _ = try await MetadataSources.first([("a", down), ("b", down)], "x") { _ in true }
    }
    // uma caiu + outra vazia: NAO e "nao achei" (a que caiu nunca procurou) —
    // antes isso gravava 30 dias de espera e 341 livros ficaram sem tentativa
    await #expect(throws: MetadataSources.Unreachable.self) {
        _ = try await MetadataSources.first([("a", down), ("b", empty)], "x") { _ in true }
    }
    #expect(try await MetadataSources.first([("a", empty), ("b", empty)], "x") { _ in true } == nil)
    #expect(try await MetadataSources.first([("a", gone)], "x") { _ in true } == nil)

    let lib = try LibraryDatabase()
    let s = try await lib.upsertStore(name: "humble")
    let p = try await lib.upsertPurchase(Purchase(storeId: s, remoteKey: "k", title: "B"))
    var item = Item(purchaseId: p, remoteName: "Offline Book", machineName: "o")
    item.id = try await lib.upsertItem(item)
    _ = try await lib.upsertDownload(Download(itemId: item.id!, format: "pdf"))
    var d = EditionDraft(); d.title = "Offline Book"
    try await lib.apply(d, to: item)
    _ = try await lib.fillMissingWorkData(isbnFetch: { _ in nil },
                                          titleFetch: { _, _ in throw MetadataSources.Unreachable() })
    let tried = try await lib.db.read { db in
        try String.fetchOne(db, sql: "SELECT json_extract(extras,'$.fill_tried') FROM works")
    }
    #expect(tried == nil) // offline nao trava o livro por 30 dias
}

/// Saude: esqueleto sem autor/capa e um jogo aparecem nas contagens.
@Test func statsReportHealthGaps() async throws {
    let lib = try LibraryDatabase()
    let s = try await lib.upsertStore(name: "humble")
    let p = try await lib.upsertPurchase(Purchase(storeId: s, remoteKey: "k", title: "B"))
    let book = try await lib.upsertItem(Item(purchaseId: p, remoteName: "Bare Book", machineName: "b"))
    _ = try await lib.upsertDownload(Download(itemId: book, format: "pdf"))
    let game = try await lib.upsertItem(Item(purchaseId: p, remoteName: "Game", machineName: "g"))
    _ = try await lib.upsertDownload(Download(itemId: game, format: "installer"))
    _ = try await lib.createSkeletalEditions()
    // mesma obra em outro bundle: conta e lista UMA vez
    let p2 = try await lib.upsertPurchase(Purchase(storeId: s, remoteKey: "k2", title: "B2"))
    let copy = try await lib.upsertItem(Item(purchaseId: p2, remoteName: "Bare Book", machineName: "b"))
    _ = try await lib.upsertDownload(Download(itemId: copy, format: "pdf"))
    let full = try await lib.upsertItem(Item(purchaseId: p, remoteName: "Full Book", machineName: "f"))
    _ = try await lib.upsertDownload(Download(itemId: full, format: "epub"))
    var it = Item(purchaseId: p, remoteName: "Full Book", machineName: "f"); it.id = full
    var dr = EditionDraft(); dr.title = "Full Book"; dr.authors = ["A"]
    dr.publisher = "P"; dr.pubDate = "2020"; dr.description = "d"
    try await lib.apply(dr, to: it)
    _ = try await lib.createSkeletalEditions()
    let h = try await lib.stats().health
    // por LIVRO; o jogo só conta como não-livro, o livro completo em nada
    // (exceto capa, que o draft não trouxe)
    #expect(h[.skeleton] == 1)
    #expect(h[.noAuthor] == 1)
    #expect(h[.noYear] == 1)
    #expect(h[.noDescription] == 1)
    #expect(h[.noTitle] == 0)
    #expect(h[.noCover] == 2)
    #expect(h[.nonBook] == 1)
    // a lista é a mesma condição da contagem, paginada
    #expect(try await lib.healthBooks(.noAuthor, limit: 12).map(\.id) == [book])
    #expect(try await lib.healthBooks(.noCover, limit: 1).map(\.title) == ["Bare Book"])
}

/// Homonimo de outra editora: OpenLibrary devolve "The Shape of the Data"
/// (outro livro); a Humble diz No Starch — a cadeia pula e usa o Apple.
@Test func titleChainSkipsHomonymFromAnotherPublisher() async throws {
    let wrong: MetadataSources.Source = { _ in
        var d = EditionDraft(); d.title = "The Shape of Data"
        d.authors = ["Susan Jo Russell"]; d.publishers = ["Dale Seymour Publications"]
        return d
    }
    let right: MetadataSources.Source = { _ in
        var d = EditionDraft(); d.title = "The Shape of Data"
        d.authors = ["Colleen M. Farrelly", "Yaé Ulrich Gaba"]; return d
    }
    let got = try await MetadataSources.first([("ol", wrong), ("apple", right)], "The Shape of Data",
        accept: MetadataSources.titleAccept("The Shape of Data", payee: "No Starch Press"))
    #expect(got?.authors.first == "Colleen M. Farrelly")
}

/// Registro de buscas: espera cresce a cada falha (7 → 30 → 90 → 180),
/// "nunca mais" so com permanent, acerto apaga, clear libera os temporarios.
@Test func lookupLogBacksOffAndClears() async throws {
    let lib = try LibraryDatabase()
    #expect(LibraryDatabase.backoff(attempts: 1) == 7 * 86400)
    #expect(LibraryDatabase.backoff(attempts: 2) == 30 * 86400)
    #expect(LibraryDatabase.backoff(attempts: 9) == 180 * 86400)
    func due(_ id: Int64, _ step: LookupStep) async throws -> Bool {
        try await lib.db.read { d in
            try Bool.fetchOne(d, sql: "SELECT \(LibraryDatabase.dueSQL(subject: "edition", id: String(id), step: step))") ?? false
        }
    }
    #expect(try await due(1, .meta))
    try await lib.db.write { try LibraryDatabase.noteMiss($0, subject: "edition", id: 1, step: .meta) }
    #expect(try await !due(1, .meta))
    #expect(try await due(1, .publisher))           // passo diferente
    try await lib.db.write { try LibraryDatabase.noteMiss($0, subject: "edition", id: 1, step: .meta) }
    let attempts = try await lib.db.read { try Int.fetchOne($0, sql: "SELECT attempts FROM lookups WHERE subject_id=1") }
    #expect(attempts == 2)
    // vencido volta a ser devido
    try await lib.db.write { try LibraryDatabase.noteMiss($0, subject: "edition", id: 2, step: .meta,
                                                         now: Date().addingTimeInterval(-60 * 86400)) }
    #expect(try await due(2, .meta))
    // nunca mais sobrevive ao clear; temporario nao
    try await lib.db.write { try LibraryDatabase.noteMiss($0, subject: "edition", id: 3, step: .publisher, permanent: true) }
    try await lib.clearLookups()
    #expect(try await due(1, .meta))
    #expect(try await !due(3, .publisher))
    // acerto apaga
    try await lib.db.write { try LibraryDatabase.noteHit($0, subject: "edition", id: 3, step: .publisher) }
    #expect(try await due(3, .publisher))
}

/// Apple sem editora: titulo principal igual (fora a edicao) — os 3 erros
/// do ensaio de 2026-10-10 ficam de fora, os acertos continuam.
@Test func appleMainTitleMustBeEqual() {
    #expect(!AppleBooks.sameMainTitle("The Android Malware Book", "Android Malware"))
    #expect(!AppleBooks.sameMainTitle("Microsoft Sentinel", "Microsoft Sentinel in Action"))
    #expect(AppleBooks.sameMainTitle("Web Application Security, 2nd Edition", "Web Application Security"))
    #expect(AppleBooks.sameMainTitle("Linux Basics for Hackers: Getting Started with Networking",
                                     "Linux Basics for Hackers"))
    #expect(AppleBooks.sameMainTitle("HTML and CSS Visual QuickStart Guide, 9/e",
                                     "HTML and CSS: Visual QuickStart Guide") == false) // ":" muda o principal
    #expect(AppleBooks.sameMainTitle("Linux Pocket Guide, 4th Edition", "Linux Pocket Guide"))
}

/// "Threat Modeling" O'Reilly: OL traz Shostack (Wiley) → recusado; o Apple
/// traz o mesmo Shostack sem editora → tambem recusado (mesmo livro errado).
@Test func rejectedHomonymCannotReturnViaSourceWithoutPublisher() async throws {
    let ol: MetadataSources.Source = { _ in
        var d = EditionDraft(); d.title = "Threat Modeling"
        d.authors = ["Adam Shostack"]; d.publishers = ["Wiley"]; return d
    }
    let apple: MetadataSources.Source = { _ in
        var d = EditionDraft(); d.title = "Threat Modeling"; d.authors = ["Adam Shostack"]; return d
    }
    let got = try await MetadataSources.first([("ol", ol), ("apple", apple)], "Threat Modeling",
        accept: MetadataSources.titleAccept("Threat Modeling", payee: "O'Reilly"))
    #expect(got == nil)
}

/// Copia de seguranca e arquivo unico: sem -wal/-shm, journal DELETE,
/// abre so-leitura sozinha (antes nao abria e deixava sobras no backups/).
@Test func snapshotIsStandaloneFile() async throws {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("hbs-snap-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let lib = try LibraryDatabase(path: dir.appendingPathComponent("lib.sqlite").path)
    _ = try await lib.upsertStore(name: "humble")
    let snap = dir.appendingPathComponent("copy.sqlite")
    try await lib.snapshot(to: snap)
    #expect(!FileManager.default.fileExists(atPath: snap.path + "-wal"))
    var cfg = Configuration(); cfg.readonly = true
    let ro = try DatabaseQueue(path: snap.path, configuration: cfg)
    #expect(try await ro.read { try String.fetchOne($0, sql: "PRAGMA journal_mode") } == "delete")
    #expect(try await ro.read { try Int.fetchOne($0, sql: "SELECT count(*) FROM stores") } == 1)
}

/// Todas as copias num lugar: .bak antigo ao lado do banco vai pra
/// backups/, e a copia pre-migracao nasce la como arquivo unico.
@Test func backupsLiveInOneFolder() throws {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("hbs-bkdir-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let dbPath = dir.appendingPathComponent("lib.sqlite").path
    try Data("old".utf8).write(to: URL(fileURLWithPath: dbPath + ".bak-20260101-000000"))
    _ = try LibraryDatabase(path: dbPath)
    let files = try FileManager.default.contentsOfDirectory(
        atPath: dir.appendingPathComponent("backups").path).sorted()
    #expect(files.contains("pre-migracao-20260101-000000.sqlite"))      // .bak adotado
    #expect(files.filter { $0.hasPrefix("pre-migracao-2") }.count == 2, "\(files)") // + a desta abertura
    #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path)
        .allSatisfy { !$0.contains(".bak-") })
    #expect(!files.contains { $0.hasSuffix("-wal") })
}

/// ISBN da URL do Humble que ja pertence a edicao de OUTRA obra nao liga o
/// item a ela (o item ficava preso ao livro errado, fora da fila).
@Test func skeletonIgnoresURLISBNOfAnotherWork() async throws {
    let lib = try LibraryDatabase()
    let s = try await lib.upsertStore(name: "humble")
    let p = try await lib.upsertPurchase(Purchase(storeId: s, remoteKey: "k", title: "B"))
    var docker = Item(purchaseId: p, remoteName: "The Docker Workshop", machineName: "dw")
    docker.id = try await lib.upsertItem(docker)
    var d = EditionDraft(); d.title = "The Docker Workshop"; d.isbn13 = "9781838983444"
    try await lib.apply(d, to: docker)
    let azure = try await lib.upsertItem(Item(purchaseId: p, remoteName: "Microsoft Azure Fundamentals",
        machineName: "az", extras: #"{"url":"https://www.packtpub.com/product/x/9781838983444","payee":"Packt"}"#))
    _ = try await lib.upsertDownload(Download(itemId: azure, format: "pdf")) // e livro
    _ = try await lib.createSkeletalEditions()
    let a = try #require(try await lib.editionInfo(itemId: azure))
    let dk = try #require(try await lib.editionInfo(itemId: docker.id!))
    #expect(a.id != dk.id)
    #expect(a.isbn13 == nil)
    #expect(try await lib.pendingItemIds().contains(azure))
}

/// Copia digital nao funde no livro impresso de mesmo ISBN.
@Test func isbnMergeSkipsPrintEditions() async throws {
    let lib = try LibraryDatabase()
    let w = try await lib.upsertWork(title: "Livro", subtitle: nil, language: nil, description: nil)
    _ = try await lib.insertEdition(Edition(workId: w, publisher: nil, pubDate: nil, isbn10: nil,
        isbn13: "9781593278557", pages: nil, place: nil, kind: "print", language: nil, extras: nil))
    #expect(try await lib.editionIdByISBN(isbn13: "9781593278557", isbn10: nil) == nil)
    let dig = try await lib.insertEdition(Edition(workId: w, publisher: nil, pubDate: nil, isbn10: nil,
        isbn13: "9781593278557", pages: nil, place: nil, kind: "digital", language: nil, extras: nil))
    #expect(try await lib.editionIdByISBN(isbn13: "9781593278557", isbn10: nil) == dig)
}

/// Revisao do guarda: (R1) ISBN mudado pelo app em livro que o enriquecimento
/// nao tocou nao e dano; (R3) na desfeita, coluna mudada pelo app depois fica;
/// (R6) linha criada pelo enriquecimento e usada pelo app nao e apagada.
@Test func guardKeepsAppEditsOnSameRows() async throws {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("hbs-guard3-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let path = dir.appendingPathComponent("lib.sqlite").path
    let lib = try LibraryDatabase(path: path)
    let s = try await lib.upsertStore(name: "humble")
    let p = try await lib.upsertPurchase(Purchase(storeId: s, remoteKey: "k", title: "B"))
    var built: [Int64] = []
    for (n, isbn) in [("Book A", "9781593278557"), ("Book B", "9781492077213"), ("Book C", "9781617294136")] {
        var it = Item(purchaseId: p, remoteName: n, machineName: n)
        it.id = try await lib.upsertItem(it)
        var d = EditionDraft(); d.title = n; d.isbn13 = isbn; d.publisher = "Packt"
        try await lib.apply(d, to: it)
        built.append(it.id!)
    }
    let ids = built
    let app = try DatabaseQueue(path: path)
    let eA = try #require(try await lib.editionInfo(itemId: ids[0])?.id)
    let eB = try #require(try await lib.editionInfo(itemId: ids[1])?.id)

    // R1: enriquecimento so acrescenta em A; app troca o ISBN de B
    let ok = try await lib.guarded(snapshotDir: dir) {
        try await lib.db.write { try $0.execute(sql: "UPDATE editions SET pages=10 WHERE id=?", arguments: [eA]) }
        try await app.write { try $0.execute(sql: "UPDATE editions SET isbn13=? WHERE id=?",
                                              arguments: ["9780134685991", eB]) }
        return 1
    }
    #expect(ok.damage.isClean, "\(ok.damage.summary)")
    #expect(try await lib.editionInfo(itemId: ids[0])?.pages == 10)

    // R3 + R6: enriquecimento apaga o ISBN de A e cria uma edicao nova;
    // o app muda a editora de A e liga o item C a edicao nova
    let bad = try await lib.guarded(snapshotDir: dir) {
        let wA = try #require(try await lib.db.read { try Int64.fetchOne($0, sql: "SELECT work_id FROM editions WHERE id=?", arguments: [eA]) })
        let newE = try await lib.db.write { d -> Int64 in
            try d.execute(sql: "UPDATE editions SET isbn13=NULL, isbn10=NULL WHERE id=?", arguments: [eA])
            try d.execute(sql: "INSERT INTO editions(work_id, kind) VALUES(?, ?)", arguments: [wA, "digital"])
            return d.lastInsertedRowID
        }
        try await app.write { d in
            try d.execute(sql: "UPDATE editions SET publisher=? WHERE id=?", arguments: ["Do app", eA])
            try d.execute(sql: "UPDATE items SET edition_id=? WHERE id=?", arguments: [newE, ids[2]])
        }
        return 2
    }
    #expect(!bad.damage.isClean)
    let a = try #require(try await lib.editionInfo(itemId: ids[0]))
    #expect(a.isbn13 == "9781593278557", "ISBN do enriquecimento desfeito")
    #expect(a.publisher == "Do app", "editora mudada pelo app depois fica")
    #expect(try await lib.editionInfo(itemId: ids[2]) != nil, "edicao em uso pelo app nao e apagada")
}

/// Idem quando o livro da outra obra e IMPRESSO (cadastrado a mao).
@Test func skeletonIgnoresURLISBNOfAnotherWorksPrintBook() async throws {
    let lib = try LibraryDatabase()
    let s = try await lib.upsertStore(name: "humble")
    let p = try await lib.upsertPurchase(Purchase(storeId: s, remoteKey: "k", title: "B"))
    let w = try await lib.upsertWork(title: "The Docker Workshop", subtitle: nil, language: nil, description: nil)
    let printE = try await lib.insertEdition(Edition(workId: w, publisher: nil, pubDate: nil, isbn10: nil,
        isbn13: "9781838983444", pages: nil, place: nil, kind: "print", language: nil, extras: nil))
    let azure = try await lib.upsertItem(Item(purchaseId: p, remoteName: "Microsoft Azure Fundamentals",
        machineName: "az", extras: #"{"url":"https://www.packtpub.com/product/x/9781838983444","payee":"Packt"}"#))
    _ = try await lib.createSkeletalEditions()
    let a = try #require(try await lib.editionInfo(itemId: azure))
    #expect(a.id != printE)
    #expect(a.isbn13 == nil)
}

/// Mover a unica copia de uma obra nao perde o que so ela tinha.
@Test func moveOnlyCopyKeepsSourceWorkMetadata() async throws {
    let lib = try LibraryDatabase()
    let s = try await lib.upsertStore(name: "humble")
    let p = try await lib.upsertPurchase(Purchase(storeId: s, remoteKey: "k", title: "B"))
    var a = Item(purchaseId: p, remoteName: "Python Cookbook", machineName: "a")
    a.id = try await lib.upsertItem(a)
    var d = EditionDraft(); d.title = "Python Cookbook"; d.authors = ["David Beazley"]
    d.description = "receitas"; d.isbn13 = "9781449340377"
    try await lib.apply(d, to: a)
    let target = try await lib.upsertWork(title: "Python Cookbook, 3E", subtitle: nil, language: nil, description: nil)
    _ = try await lib.insertEdition(Edition(workId: target, publisher: nil, pubDate: nil, isbn10: nil,
        isbn13: nil, pages: nil, place: nil, kind: "digital", language: nil, extras: nil))
    try await lib.moveItemToWork(a.id!, workId: target)
    let info = try #require(try await lib.editionInfo(itemId: a.id!))
    #expect(info.authors == "David Beazley")
    let desc = try await lib.db.read { try String.fetchOne($0, sql: "SELECT description FROM works WHERE id=?", arguments: [target]) }
    #expect(desc == "receitas")
}

/// Homonimo de outra editora sem autor para comparar e outra obra: o
/// esqueleto nao entra na obra alheia.
@Test func skeletonHomonymFromOtherPublisherIsOtherWork() async throws {
    let lib = try LibraryDatabase()
    let s = try await lib.upsertStore(name: "humble")
    let p = try await lib.upsertPurchase(Purchase(storeId: s, remoteKey: "k", title: "B"))
    var a = Item(purchaseId: p, remoteName: "Democracy", machineName: "d1", extras: #"{"payee":"Penguin"}"#)
    a.id = try await lib.upsertItem(a)
    var d = EditionDraft(); d.title = "Democracy"; d.authors = ["A. Author"]; d.publisher = "Penguin"
    try await lib.apply(d, to: a)
    let b = try await lib.upsertItem(Item(purchaseId: p, remoteName: "Democracy", machineName: "d2",
                                          extras: #"{"payee":"Manning"}"#))
    let c = try await lib.upsertItem(Item(purchaseId: p, remoteName: "Democracy", machineName: "d3",
                                          extras: #"{"payee":"Penguin"}"#))
    _ = try await lib.createSkeletalEditions()
    func work(_ id: Int64) async throws -> Int64? {
        try await lib.db.read { try Int64.fetchOne($0, sql: "SELECT e.work_id FROM items i JOIN editions e ON e.id=i.edition_id WHERE i.id=?", arguments: [id]) }
    }
    let wa = try await work(a.id!), wb = try await work(b), wc = try await work(c)
    #expect(wb != wa, "outra editora: outra obra")
    #expect(wc == wa, "mesma editora: mesma obra")
}

/// Um livro estragado nao joga fora o que o enriquecimento melhorou nos
/// outros: so as linhas ligadas ao livro danificado voltam.
@Test func guardRevertsOnlyDamagedBooks() async throws {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("hbs-guard4-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let lib = try LibraryDatabase(path: dir.appendingPathComponent("lib.sqlite").path)
    let s = try await lib.upsertStore(name: "humble")
    let p = try await lib.upsertPurchase(Purchase(storeId: s, remoteKey: "k", title: "B"))
    var built: [Int64] = []
    for (n, isbn) in [("Book A", "9781593278557"), ("Book B", "9781492077213")] {
        var it = Item(purchaseId: p, remoteName: n, machineName: n)
        it.id = try await lib.upsertItem(it)
        var d = EditionDraft(); d.title = n; d.isbn13 = isbn; d.authors = ["Au " + n]
        try await lib.apply(d, to: it)
        built.append(it.id!)
    }
    let ids = built
    let eA = try #require(try await lib.editionInfo(itemId: ids[0])?.id)
    let eB = try #require(try await lib.editionInfo(itemId: ids[1])?.id)
    let r = try await lib.guarded(snapshotDir: dir) {
        try await lib.db.write { d in
            try d.execute(sql: "UPDATE editions SET isbn13=NULL, isbn10=NULL WHERE id=?", arguments: [eA])
            try d.execute(sql: "UPDATE editions SET pages=321, place=? WHERE id=?", arguments: ["Recife", eB])
        }
        return 1
    }
    #expect(!r.damage.isClean)
    #expect(try await lib.editionInfo(itemId: ids[0])?.isbn13 == "9781593278557")
    let b = try #require(try await lib.editionInfo(itemId: ids[1]))
    #expect(b.pages == 321, "melhoria no livro B fica")
    #expect(b.place == "Recife")
}

/// Revisao 16/10: edition_isbns estava no undo log mas fora do escopo do
/// desfazer por dano — o ISBN principal voltava e os extras sumiam.
@Test func guardedRevertRestoresEditionISBNs() async throws {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("hbs-guard-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let lib = try LibraryDatabase(path: dir.appendingPathComponent("lib.sqlite").path)
    let s = try await lib.upsertStore(name: "humble")
    let p = try await lib.upsertPurchase(Purchase(storeId: s, remoteKey: "k", title: "B"))
    var item = Item(purchaseId: p, remoteName: "Some Book", machineName: "m")
    item.id = try await lib.upsertItem(item)
    var d = EditionDraft(); d.title = "Some Book"; d.isbn13 = "9781593278557"
    d.isbns = [(isbn: "9780306406157", kind: .print)]
    try await lib.apply(d, to: item)
    func extra() async throws -> [String] {
        try await lib.db.read { try String.fetchAll($0, sql: "SELECT isbn13 FROM edition_isbns ORDER BY 1") }
    }
    let before = try await extra()
    #expect(!before.isEmpty)

    let bad = try await lib.guarded(snapshotDir: dir) {
        try await lib.db.write {
            try $0.execute(sql: "UPDATE editions SET isbn13=NULL, isbn10=NULL")
            try $0.execute(sql: "DELETE FROM edition_isbns")
        }
        return 1
    }
    #expect(bad.result == nil)
    #expect(try await extra() == before)
}
