import Testing
@testable import LibraryCore

@Test func publisherURLSkipsHomepages() {
    // pagina de produto: como veio
    #expect(PublisherMeta.usableURL("https://nostarch.com/rust-rustaceans", isbn: nil)
            == "https://nostarch.com/rust-rustaceans")
    // Wiley em http:// e recusada pelo fetch: vira https
    #expect(PublisherMeta.usableURL("http://www.wiley.com/en-us/search?pq=1119896290", isbn: nil)
            == "https://www.wiley.com/en-us/search?pq=1119896290")
    // home da InformIT (Pearson): pagina do produto pelo ISBN
    #expect(PublisherMeta.usableURL("https://www.informit.com/", isbn: "9780134855684")
            == "https://www.informit.com/store/product.aspx?isbn=9780134855684")
    // outra home (Apress, O'Reilly): nada a buscar
    #expect(PublisherMeta.usableURL("https://www.apress.com/us", isbn: "9781484291771") == nil)
    #expect(PublisherMeta.usableURL("https://www.oreilly.com/", isbn: "9781098145569") == nil)
    #expect(PublisherMeta.usableURL("https://www.informit.com/", isbn: nil) == nil)
}
