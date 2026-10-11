import Foundation
import Testing
@testable import LibraryCore

private let books = [
    SearchBook(id: 1, title: "Learning Go", authors: [], publisher: "O’Reilly Media",
               pubYear: "2022", formats: ["pdf", "epub"]),
    SearchBook(id: 2, title: "Fluent Python", authors: ["Luciano Ramalho"],
               publisher: "O'Reilly", pubYear: "2022", formats: ["pdf"]),
    SearchBook(id: 3, title: "Rust in Action", authors: [], publisher: "Manning",
               pubYear: "2021", formats: ["epub"]),
    SearchBook(id: 4, title: "Python Crash Course", authors: ["Eric Matthes"],
               publisher: "No Starch", pubYear: nil, formats: ["mobi"]),
]

private func hits(_ text: String) throws -> [Int64] {
    guard let g = try DirectSearch.parse(text) else { return books.map(\.id) }
    return try AdvancedSearch.filter(books, SearchQuery(root: g)).map(\.id)
}

@Test func directSearchOperators() throws {
    #expect(try hits("python") == [2, 4])                       // titulo/autor/editora
    #expect(try hits("python && !editora:\"no starch\"") == [2])
    #expect(try hits("python AND NOT editora:reilly") == [4])
    #expect(try hits("go || rust") == [1, 3])
    #expect(try hits("go OR rust") == [1, 3])
    #expect(try hits("python -fluent") == [4])                  // lado a lado = E; - = NAO
    #expect(try hits("(go || rust) && autor:vazio") == [1, 3])
    #expect(try hits("autor:vazio NAND editora:reilly") == [2, 3, 4])
    #expect(try hits("autor:vazio NOR formato:mobi") == [2])
    #expect(try hits("ano:>2021") == [1, 2])
    #expect(try hits("ano:=2021") == [3])
    #expect(try hits("titulo:/^(learning|rust)/") == [1, 3])
    #expect(try hits("autor:\"Luciano Ramalho\"") == [2])
    // precedencia: NAO > E > OU
    #expect(try hits("rust || python && autor:vazio") == [3])
    #expect(try hits("") == [1, 2, 3, 4])
    // "e"/"ou" sao palavras, nao operadores
    #expect(try hits("python e") == [2, 4]) // "e" e termo (como operador daria erro)
}

@Test func directSearchErrors() {
    for (text, msg) in [("(python", "parêntese sem fechar"), ("python)", "sobrou"),
                        ("&& go", "operador sem termo"), ("go ||", "sem termo à direita"),
                        ("autor:\"x", "aspas sem fechar"), ("titulo:/x", "regex sem a barra"),
                        ("cor:azul", "campo desconhecido")] {
        do {
            _ = try DirectSearch.parse(text)
            Issue.record("\(text) deveria falhar")
        } catch let SearchError.parse(m) {
            #expect(m.contains(msg), "\(text): \(m)")
        } catch {
            Issue.record("\(text): erro inesperado \(error)")
        }
    }
}

@Test func describeReadsTheTree() throws {
    let g = try #require(try DirectSearch.parse("(autor:vazio || formato:mobi) && !editora:packt"))
    #expect(AdvancedSearch.describe(g, rule: AdvancedSearch.phrase)
            == "(autor está vazio OR formato contém “mobi”) AND NOT editora contém “packt”")
}

/// Achados da auditoria: cadeias NOR/NAND n-arias, operadores colados,
/// palavras de titulo que nao sao operador, ano:> com espaco, titulo
/// colado com ":", regex sem acento e valor so com espacos.
@Test func directSearchAuditFixes() throws {
    // a NOR b NOR c = nenhuma das tres (Learning Go so tem "go")
    #expect(try hits("python NOR rust NOR go") == [])
    #expect(try hits("python NOR rust NOR fluent") == [1])
    // a NAND b NAND c = nem todas (Fluent Python casa as tres → fora)
    #expect(try hits("python NAND fluent NAND editora:reilly") == [1, 3, 4])
    // operadores colados
    #expect(try hits("python&&crash") == [4])
    #expect(try hits("go||rust") == [1, 3])
    #expect(try hits("python editora:!reilly") == [4])
    // minusculas e "-" solto sao texto
    #expect(try hits("crash not") == [])        // "not" e termo: nenhum titulo tem
    #expect(try hits("python - crash") == [])   // "-" sozinho e termo
    // ano:> com espaco: erro claro, nao texto solto
    #expect(throws: SearchError.self) { try hits("ano:> 2020") }
    // titulo colado com ":" (campo desconhecido) e texto
    #expect(try hits("Python Crash Course: A") == [])
    #expect(try hits("Course:") == []) // termo com ":", sem erro
}

@Test func regexIgnoresAccentsAndBlankValueDoesNotFilter() throws {
    let b = [SearchBook(id: 9, title: "Casa do Código", authors: [], publisher: "O’Reilly",
                        pubYear: nil, formats: [])]
    func n(_ r: SearchRule) throws -> Int { try AdvancedSearch.filter(b, SearchQuery(rules: [r])).count }
    #expect(try n(SearchRule(field: .title, op: .regex, value: "codigo")) == 1)
    #expect(try n(SearchRule(field: .publisher, op: .regex, value: "^o'reilly")) == 1)
    #expect(try n(SearchRule(field: .title, op: .regex, value: "codigo", caseSensitive: true)) == 0)
    // so espacos = sem valor: nao filtra (antes "comeca com \" \"" casava tudo e
    // "nao contem" zerava)
    #expect(try n(SearchRule(field: .title, op: .notContains, value: "  ")) == 1)
    #expect(try AdvancedSearch.count(b, SearchRule(field: .title, op: .startsWith, value: " ")) == nil)
}
