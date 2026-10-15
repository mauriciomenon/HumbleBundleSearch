import Foundation
import Testing
@testable import LibraryCore

/// Trechos salvos de paginas de editora: JSON-LD (O'Reilly com
/// workExample; Packt em @graph) e meta citation_*/book:* (Springer).
private let oreilly = """
<html><head>
<meta property="og:image" content="/covers/9781492056355.jpg">
<meta property="og:description" content="Don&#039;t waste time.">
<script type="application/ld+json">
{"@context":"https://schema.org","@type":"Book","name":"Fluent Python, 2nd Edition",
 "author":[{"@type":"Person","name":"Luciano Ramalho"}],
 "publisher":{"@type":"Organization","name":"O'Reilly Media, Inc."},
 "datePublished":"2022-04-01T00:00:00Z",
 "workExample":[{"@type":"Book","isbn":"9781492056348","bookFormat":"EBook","numberOfPages":"1012"}]}
</script>
</head><body></body></html>
"""

private let packt = """
<head><script type="application/ld+json">
{"@graph":[{"@type":"WebPage","name":"x"},
 {"@type":["Product","Book"],"name":"Mastering Go","isbn":"978-1-80107-931-0",
  "author":"Mihalis Tsoukalos","numberOfPages":682,"datePublished":"2021"}]}
</script></head>
"""

private let springer = """
<head>
<meta name="citation_title" content="Deep Learning">
<meta name="citation_author" content="Ana Silva">
<meta name="citation_author" content="Joao Souza">
<meta name="citation_isbn" content="978-3-030-12345-1">
<meta name="citation_publisher" content="Springer, Cham">
<meta name="citation_publication_date" content="2019/05/02">
<meta property="book:isbn" content="9999999999999">
</head>
"""

private let base = URL(string: "https://www.oreilly.com/library/view/fluent-python/9781492056348/")!

@Test func publisherMetaParsesJSONLDBook() {
    let r = PublisherMeta.parse(oreilly, base: base)
    #expect(r.reached)
    #expect(r.cover == "https://www.oreilly.com/covers/9781492056355.jpg")
    #expect(r.description == "Don't waste time.")
    #expect(r.title == "Fluent Python, 2nd Edition")
    #expect(r.authors == ["Luciano Ramalho"])
    #expect(r.publisher == "O'Reilly Media, Inc.")
    #expect(r.pubDate == "2022-04-01")
    #expect(r.isbn13 == "9781492056348") // do workExample
    #expect(r.pages == 1012)
}

@Test func publisherMetaParsesGraphAndTypeList() {
    let r = PublisherMeta.parse(packt, base: base)
    #expect(r.title == "Mastering Go")
    #expect(r.authors == ["Mihalis Tsoukalos"])
    #expect(r.isbn13 == "9781801079310")
    #expect(r.pages == 682)
    #expect(r.pubDate == "2021")
}

@Test func publisherMetaFallsBackToCitationTags() {
    let r = PublisherMeta.parse(springer, base: base)
    #expect(r.title == "Deep Learning")
    #expect(r.authors == ["Ana Silva", "Joao Souza"])
    // citation_isbn vem antes; "9999…" nem e ISBN valido
    #expect(r.isbn13 == "9783030123451")
    #expect(r.publisher == "Springer, Cham")
    #expect(r.pubDate == "2019")
    #expect(r.cover == nil)
}

/// Pagina da editora so preenche o que falta e marca a fonte.
@Test func publisherPassFillsOnlyMissingEditionData() async throws {
    let lib = try LibraryDatabase()
    let s = try await lib.upsertStore(name: "humble")
    let p = try await lib.upsertPurchase(Purchase(storeId: s, remoteKey: "a", title: "B"))
    var item = Item(purchaseId: p, remoteName: "Fluent Python", machineName: "fp",
                    extras: #"{"url":"https://www.oreilly.com/library/view/fluent-python/9781492056348/"}"#)
    item.id = try await lib.upsertItem(item)
    var d = EditionDraft(); d.title = "Fluent Python"; d.publisher = "O'Reilly"
    try await lib.apply(d, to: item)

    _ = try await lib.publisherPass { _ in PublisherMeta.parse(oreilly, base: base) }
    let info = try #require(try await lib.editionInfo(itemId: item.id!))
    #expect(info.isbn13 == "9781492056348")
    #expect(info.pages == 1012)
    #expect(info.pubDate == "2022-04-01")
    #expect(info.publisher == "O'Reilly") // ja tinha: nao troca
    #expect(info.authors?.contains("Luciano Ramalho") == true)
    let src = Dictionary(uniqueKeysWithValues: try await lib.fieldSources(itemId: item.id!)
        .map { ($0.field, $0.source) })
    #expect(src["isbn13"] == "página da editora")
    #expect(src["páginas"] == "página da editora")
}
