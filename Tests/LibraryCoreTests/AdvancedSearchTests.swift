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

/// E/OU/NÃO E/NÃO OU misturados em grupos aninhados.
@Test func searchMixesLogicInNestedGroups() throws {
    let oreilly = SearchItem.rule(SearchRule(field: .publisher, op: .contains, value: "reilly"))
    let y2022 = SearchItem.rule(SearchRule(field: .pubYear, op: .equals, value: "2022"))
    let noAuthor = SearchItem.rule(SearchRule(field: .author, op: .isEmpty))
    let mobi = SearchItem.rule(SearchRule(field: .format, op: .equals, value: "mobi"))
    func q(_ logic: SearchLogic, _ items: [SearchItem]) -> SearchQuery {
        SearchQuery(root: SearchGroup(logic: logic, items: items))
    }
    // livros: 1 O'Reilly 2022 sem autor pdf/epub; 2 O'Reilly 2022 com autor
    // pdf; 3 Manning 2021 sem autor epub; 4 sem editora/ano, com autor, mobi
    #expect(try ids(q(.and, [oreilly, y2022])) == [1, 2])
    #expect(try ids(q(.nand, [oreilly, y2022])) == [3, 4])
    #expect(try ids(q(.nor, [noAuthor, mobi])) == [2])
    // (O'Reilly E 2022) OU NENHUMA(sem autor, mobi)
    let mixed = q(.or, [.group(SearchGroup(logic: .and, items: [oreilly, y2022])),
                        .group(SearchGroup(logic: .nor, items: [noAuthor, mobi]))])
    #expect(try ids(mixed) == [1, 2])
    // NEM TODAS(O'Reilly, NENHUMA(mobi)) = nao O'Reilly OU mobi
    let deep = q(.nand, [oreilly, .group(SearchGroup(logic: .nor, items: [mobi]))])
    #expect(try ids(deep) == [3, 4])
    // grupo/regra vazios sao neutros: nao invertem um NÃO nem zeram
    let empty = q(.nor, [.group(SearchGroup()), .rule(SearchRule())])
    #expect(try ids(empty) == [1, 2, 3, 4])
    #expect(mixed.root.ruleCount == 4)
    // indicador de saida: por grupo e por condicao; vazio = nil, nao 0
    #expect(try AdvancedSearch.count(books, mixed.root) == 2)
    #expect(try AdvancedSearch.count(books, SearchRule(field: .author, op: .isEmpty)) == 2)
    #expect(try AdvancedSearch.count(books, SearchGroup()) == nil)
    #expect(try AdvancedSearch.count(books, SearchRule(field: .title, op: .contains)) == nil)
}

/// Pesquisa salva no formato antigo (rules + matchAll) continua abrindo.
@Test func searchDecodesOldFormat() throws {
    let old = #"{"rules":[{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","field":"title","op":"regex","value":"^rust","caseSensitive":false}],"matchAll":false}"#
    let q = try JSONDecoder().decode(SearchQuery.self, from: Data(old.utf8))
    #expect(q.root.logic == .or)
    #expect(q.root.ruleCount == 1)
    // e regrava no formato novo
    let again = try JSONDecoder().decode(SearchQuery.self, from: JSONEncoder().encode(q))
    #expect(again == q)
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
    // indicador de saida conta livros, nao copias (bate com a lista)
    #expect(AdvancedSearch.distinctCount(hits) == 4)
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

/// Condicao vazia no meio nao muda a precedencia: "A OR (B vazio) AND C"
/// vale "A OR C" (a tela mostra A OR (B AND C)); antes virava A AND C.
@Test func emptyMiddleConditionKeepsPrecedence() throws {
    var g = SearchGroup(logic: .and, items: [
        .rule(SearchRule(field: .format, op: .equals, value: "mobi")),
        .rule(SearchRule(field: .title, op: .contains, value: "")),
        .rule(SearchRule(field: .publisher, op: .equals, value: "manning")),
    ])
    g.setLink(0, .or); g.setLink(1, .and)
    #expect(try ids(SearchQuery(root: g)) == [3, 4])
    // NAND na ligacao pulada nao vira AND: "A NAND (vazia) AND C" = A NAND C
    var n = SearchGroup(logic: .and, items: [
        .rule(SearchRule(field: .format, op: .equals, value: "pdf")),
        .rule(SearchRule(field: .title, op: .contains, value: "")),
        .rule(SearchRule(field: .publisher, op: .equals, value: "manning")),
    ])
    n.setLink(0, .nand); n.setLink(1, .and)
    // (nenhum livro e pdf E Manning → todos passam; com AND sobrava lista vazia)
    #expect(try ids(SearchQuery(root: n)) == [1, 2, 3, 4])
    // chip conta so as condicoes com valor
    #expect(g.ruleCount == 2)
    #expect(SearchGroup(logic: .and, items: [.rule(SearchRule())]).ruleCount == 0)
}
