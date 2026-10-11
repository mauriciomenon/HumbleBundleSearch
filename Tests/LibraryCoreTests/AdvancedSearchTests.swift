import Foundation
import Testing
@testable import LibraryCore

private let books = [
    SearchBook(id: 1, title: "Learning Go", authors: [], publisher: "O’Reilly Media, Inc.",
               pubYear: "2022", formats: ["pdf", "epub"]),
    SearchBook(id: 2, title: "Fluent Python", authors: ["Luciano Ramalho"],
               publisher: "O'Reilly", pubYear: "2022", formats: ["pdf"]),
    SearchBook(id: 3, title: "Rust in Action", authors: [], publisher: "Manning",
               pubYear: "2021", formats: ["epub"]),
    SearchBook(id: 4, title: "Café com Código", authors: ["Ana"], publisher: nil,
               pubYear: nil, formats: ["mobi"]),
]

private func ids(_ q: SearchQuery) throws -> [Int64] {
    try AdvancedSearch.filter(books, q).map(\.id)
}

/// O caso pedido: sem autor, da O'Reilly, de 2022 — com apostrofo curvo
/// na fonte e reto na busca.
@Test func searchNoAuthorOReilly2022() throws {
    let q = SearchQuery(rules: [
        SearchRule(field: .author, op: .isEmpty),
        SearchRule(field: .publisher, op: .contains, value: "o'reilly"),
        SearchRule(field: .pubYear, op: .equals, value: "2022"),
    ])
    #expect(try ids(q) == [1])
}

@Test func searchOperators() throws {
    // igual pelo nome canonico da editora
    #expect(try ids(SearchQuery(rules: [SearchRule(field: .publisher, op: .equals, value: "O'Reilly")])) == [1, 2])
    // nao contem: livro sem editora tambem "nao contem"
    #expect(try ids(SearchQuery(rules: [SearchRule(field: .publisher, op: .notContains, value: "reilly")])) == [3, 4])
    // diferente de, em campo multivalorado: nenhum formato e pdf
    #expect(try ids(SearchQuery(rules: [SearchRule(field: .format, op: .notEquals, value: "PDF")])) == [3, 4])
    // acento ignorado sem diferenciar; respeitado com
    #expect(try ids(SearchQuery(rules: [SearchRule(field: .title, op: .startsWith, value: "cafe")])) == [4])
    #expect(try ids(SearchQuery(rules: [SearchRule(field: .title, op: .startsWith, value: "cafe", caseSensitive: true)])) == [])
    // regex, com e sem caixa
    #expect(try ids(SearchQuery(rules: [SearchRule(field: .title, op: .regex, value: "^(learning|rust)\\b")])) == [1, 3])
    #expect(try ids(SearchQuery(rules: [SearchRule(field: .title, op: .regex, value: "^learning", caseSensitive: true)])) == [])
    #expect(try ids(SearchQuery(rules: [SearchRule(field: .title, op: .notRegex, value: "python|\\bgo$")])) == [3, 4]) // "Código" termina em "go"
    // numerico
    #expect(try ids(SearchQuery(rules: [SearchRule(field: .pubYear, op: .less, value: "2022")])) == [3])
    // OU
    #expect(try ids(SearchQuery(rules: [
        SearchRule(field: .format, op: .equals, value: "mobi"),
        SearchRule(field: .publisher, op: .equals, value: "manning"),
    ], matchAll: false)) == [3, 4])
    // regra sem valor nao filtra
    #expect(try ids(SearchQuery(rules: [SearchRule(field: .title, op: .contains, value: "")])) == [1, 2, 3, 4])
}

/// Pesquisas salvas vao pra UserDefaults como JSON — ida e volta exata.
@Test func savedSearchesRoundTrip() throws {
    let saved = ["O'Reilly sem autor": SearchQuery(rules: [
        SearchRule(field: .author, op: .isEmpty),
        SearchRule(field: .publisher, op: .regex, value: "reilly", caseSensitive: true),
    ], matchAll: false)]
    let back = try JSONDecoder().decode([String: SearchQuery].self,
                                        from: JSONEncoder().encode(saved))
    #expect(back == saved)
}

@Test func searchRejectsBadInput() {
    #expect(throws: SearchError.badRegex("(")) {
        try ids(SearchQuery(rules: [SearchRule(field: .title, op: .regex, value: "(")]))
    }
    #expect(throws: SearchError.notNumber("abc")) {
        try ids(SearchQuery(rules: [SearchRule(field: .pubYear, op: .greater, value: "abc")]))
    }
}

@Test func searchCollapsesCopiesOfSameWork() {
    let hits = [SearchBook(id: 1, workId: 7, title: "A"), SearchBook(id: 2, workId: 8, title: "B"),
                SearchBook(id: 3, workId: 7, title: "A"), SearchBook(id: 4, title: "sem obra"),
                SearchBook(id: 5, title: "sem obra")]
    let d = AdvancedSearch.distinctWorks(hits)
    #expect(d.map(\.book.id) == [1, 2, 4, 5]) // sem obra nunca funde
    #expect(d.map(\.copies) == [2, 1, 1, 1])
}

/// Os campos saem do banco: autores multiplos, formatos, editora do payee.
@Test func searchBooksLoadsFieldsFromDatabase() async throws {
    let lib = try LibraryDatabase()
    let s = try await lib.upsertStore(name: "humble")
    let p = try await lib.upsertPurchase(Purchase(storeId: s, remoteKey: "k", title: "Bundle X",
                                                  purchasedAt: "2024-05-01"))
    var it = Item(purchaseId: p, remoteName: "Two Authors", machineName: "t",
                  extras: #"{"payee":"No Starch Press"}"#)
    it.id = try await lib.upsertItem(it)
    _ = try await lib.upsertDownload(Download(itemId: it.id!, format: "pdf"))
    _ = try await lib.upsertDownload(Download(itemId: it.id!, format: "epub"))
    var d = EditionDraft(); d.title = "Two Authors"; d.authors = ["A One", "B Two"]
    d.pubDate = "2019-03"
    try await lib.apply(d, to: it)
    let b = try #require(try await lib.searchBooks().first)
    #expect(b.authors.sorted() == ["A One", "B Two"])
    #expect(Set(b.formats) == ["pdf", "epub"])
    #expect(b.publisher == "No Starch Press")
    #expect(b.pubYear == "2019" && b.purchaseYear == "2024")
    #expect(b.bundle == "Bundle X")
}
