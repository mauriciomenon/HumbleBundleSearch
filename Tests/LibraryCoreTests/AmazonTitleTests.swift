import Foundation
import Testing
@testable import LibraryCore

/// Trecho da pagina de busca da Amazon (layout 2024/25): um patrocinado,
/// o Kindle, o impresso e um homonimo de outro autor.
private let searchHTML = """
<div data-asin="B000SPONS1" data-index="1" data-component-type="s-search-result" class="s-result-item AdHolder">
  <h2 class="a-size-medium"><span>Fluent Python Sponsored Clone</span></h2>
</div>
<div data-asin="B0B4KZ8ZXX" data-index="2" data-uuid="x" data-component-type="s-search-result" class="s-result-item">
  <h2 aria-label="Fluent Python" class="a-size-medium a-text-normal"><span>Fluent Python: Clear, Concise, and Effective Programming</span></h2>
  <div class="a-row a-size-base a-color-secondary"><span class="a-size-base">by </span><a class="a-size-base a-link-normal" href="/s?k=Luciano">Luciano Ramalho</a><span class="a-size-base"> | </span><span class="a-size-base">Mar 31, 2022</span></div>
  <a class="a-link-normal" href="/dp/B0B4KZ8ZXX">Kindle</a>
</div>
<div data-asin="1492056359" data-index="3" data-component-type="s-search-result">
  <h2 class="a-size-medium"><a href="/dp/1492056359"><span>Fluent Python &amp; More</span></a></h2>
  <div class="a-row"><span class="a-size-base">by </span><span class="a-size-base">Ann Smith</span><span class="a-size-base"> and </span><a href="/x">Bob Jones</a></div>
</div>
<div data-asin="0000000000" data-index="4" data-component-type="s-search-result">
  <h2><span>Learning Go</span></h2>
</div>
"""

@Test func amazonSearchParsesOrganicResults() {
    let hits = AmazonBooks.parseSearch(searchHTML)
    #expect(hits.map(\.asin) == ["B0B4KZ8ZXX", "1492056359", "0000000000"]) // patrocinado fora
    #expect(hits[0].title == "Fluent Python: Clear, Concise, and Effective Programming")
    #expect(hits[0].authors == ["Luciano Ramalho"])
    #expect(hits[0].kindle)
    #expect(hits[1].title == "Fluent Python & More")
    #expect(hits[1].authors == ["Ann Smith", "Bob Jones"])
    #expect(!hits[1].kindle) // ASIN = ISBN-10 → impresso
    #expect(hits[2].authors.isEmpty)
}

@Test func amazonSearchPicksMatchByTitleAndAuthor() {
    let hits = AmazonBooks.parseSearch(searchHTML)
    #expect(AmazonBooks.best(hits, title: "Fluent Python", author: "Luciano Ramalho")?.asin == "B0B4KZ8ZXX")
    #expect(AmazonBooks.best(hits, title: "Fluent Python", author: "Bob Jones") == nil)
    #expect(AmazonBooks.best(hits, title: "Learning Go", author: nil)?.asin == "0000000000")
    #expect(AmazonBooks.best(hits, title: "Rust in Action", author: nil) == nil)
    // dois homonimos de autores diferentes, sem autor pra desempatar: nao chuta
    let twins = [AmazonBooks.SearchHit(asin: "B000000001", title: "Clean Code", authors: ["Robert Martin"]),
                 AmazonBooks.SearchHit(asin: "B000000002", title: "Clean Code", authors: ["Jane Doe"])]
    #expect(AmazonBooks.best(twins, title: "Clean Code", author: nil) == nil)
    #expect(AmazonBooks.best(twins, title: "Clean Code", author: "Jane Doe")?.asin == "B000000002")
}

@Test func amazonKindleProductKeepsASINAsSourceId() async throws {
    // pagina de produto Kindle: sem cartao de ISBN, so paginas
    let html = """
    <span id="productTitle" class="a-size-extra-large">Fluent Python</span>
    <div id="rpi-attribute-book_details-fiona_pages"><div class="rpi-attribute-value"> <span>1,014 pages</span></div></div>
    """
    var d = try #require(AmazonBooks.parseProduct(html))
    #expect(d.isbn13 == nil)
    #expect(d.pages == 1014)
    d.sourceId = "B0B4KZ8ZXX"
    // extras.source_id = ASIN e o link "Fonte" aponta pra Amazon
    let lib = try LibraryDatabase()
    let s = try await lib.upsertStore(name: "humble")
    let p = try await lib.upsertPurchase(Purchase(storeId: s, remoteKey: "k", title: "B"))
    var it = Item(purchaseId: p, remoteName: "Fluent Python", machineName: "fp")
    it.id = try await lib.upsertItem(it)
    try await lib.apply(d, to: it)
    let info = try #require(try await lib.editionInfo(itemId: it.id!))
    #expect(info.extras?.contains(#""source_id":"B0B4KZ8ZXX""#) == true)
    #expect(info.sourceURL?.absoluteString == "https://www.amazon.com/dp/B0B4KZ8ZXX")
}

@Test func amazonTitleSearchOffSkipsNetwork() async throws {
    // PrefStore.shared sem banco nos testes: so memoria
    defer { PrefStore.shared.set(AmazonBooks.titleSearchKey, true) }
    PrefStore.shared.set(AmazonBooks.titleSearchKey, false)
    #expect(try await AmazonBooks.search(title: "Fluent Python") == nil)
    #expect(MetadataSources.titleChain.map(\.name).last == "amazon")
}
