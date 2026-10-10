import Foundation
import GRDB

/// Pesquisa avancada: regras campo/operador/valor combinadas por E ou OU.
/// Avaliada em Swift sobre uma linha por livro — a biblioteca tem ~1k
/// livros, e regex/"nao contem"/sem-diferenciar-maiusculas ficam
/// triviais e iguais em todos os campos (em SQL cada um seria um caso).
public enum SearchField: String, CaseIterable, Codable, Sendable {
    case title, author, publisher, pubYear, purchaseYear, format
    case bundle, store, isbn, description, language

    public var label: String {
        switch self {
        case .title: "Título"
        case .author: "Autor"
        case .publisher: "Editora"
        case .pubYear: "Ano de publicação"
        case .purchaseYear: "Ano de compra"
        case .format: "Formato"
        case .bundle: "Bundle"
        case .store: "Loja"
        case .isbn: "ISBN"
        case .description: "Sinopse"
        case .language: "Idioma"
        }
    }

    /// Campos numericos aceitam maior/menor que.
    public var isNumeric: Bool { self == .pubYear || self == .purchaseYear }
}

public enum SearchOp: String, CaseIterable, Codable, Sendable {
    case contains, notContains, equals, notEquals, startsWith, endsWith
    case regex, notRegex, isEmpty, isNotEmpty, greater, less

    public var label: String {
        switch self {
        case .contains: "contém"
        case .notContains: "não contém"
        case .equals: "é igual a"
        case .notEquals: "é diferente de"
        case .startsWith: "começa com"
        case .endsWith: "termina com"
        case .regex: "casa regex"
        case .notRegex: "não casa regex"
        case .isEmpty: "está vazio"
        case .isNotEmpty: "não está vazio"
        case .greater: "maior que"
        case .less: "menor que"
        }
    }

    /// Operadores que nao usam o campo de valor.
    public var needsValue: Bool { self != .isEmpty && self != .isNotEmpty }

    /// Negativos valem para TODOS os valores do campo (livro com 2
    /// autores "nao contem X" so se nenhum dos dois contem X).
    var isNegative: Bool { self == .notContains || self == .notEquals || self == .notRegex }
}

public struct SearchRule: Codable, Sendable, Equatable, Identifiable {
    public var id = UUID()
    public var field: SearchField
    public var op: SearchOp
    public var value: String
    public var caseSensitive: Bool

    public init(field: SearchField = .title, op: SearchOp = .contains,
                value: String = "", caseSensitive: Bool = false) {
        self.field = field; self.op = op; self.value = value
        self.caseSensitive = caseSensitive
    }
}

public struct SearchQuery: Codable, Sendable, Equatable {
    public var rules: [SearchRule]
    /// true = todas as regras (E); false = qualquer uma (OU).
    public var matchAll: Bool
    public init(rules: [SearchRule] = [SearchRule()], matchAll: Bool = true) {
        self.rules = rules; self.matchAll = matchAll
    }
}

public enum SearchError: Error, LocalizedError, Equatable {
    case badRegex(String)
    case notNumber(String)
    public var errorDescription: String? {
        switch self {
        case .badRegex(let p): "Regex inválida: \(p)"
        case .notNumber(let v): "\"\(v)\" não é número"
        }
    }
}

/// Uma linha por livro com tudo que a pesquisa olha.
public struct SearchBook: Sendable, Identifiable, Equatable {
    public var id: Int64
    /// Obra (mesmo livro em dois bundles = mesma obra); nil sem edicao.
    public var workId: Int64?
    public var title: String
    public var authors: [String]
    public var publisher: String?
    public var pubYear: String?
    public var purchaseYear: String?
    public var formats: [String]
    public var bundle: String
    public var store: String?
    public var isbns: [String]
    public var description: String?
    public var language: String?

    public init(id: Int64, workId: Int64? = nil, title: String, authors: [String] = [],
                publisher: String? = nil, pubYear: String? = nil,
                purchaseYear: String? = nil, formats: [String] = [],
                bundle: String = "", store: String? = nil,
                isbns: [String] = [], description: String? = nil,
                language: String? = nil) {
        self.id = id; self.workId = workId; self.title = title; self.authors = authors
        self.publisher = publisher; self.pubYear = pubYear
        self.purchaseYear = purchaseYear; self.formats = formats
        self.bundle = bundle; self.store = store; self.isbns = isbns
        self.description = description; self.language = language
    }

    /// Valores do campo (vazios fora). Editora vale pelo nome cru E pelo
    /// canonico — "igual a O'Reilly" acha "O'Reilly Media, Inc.".
    func values(_ f: SearchField) -> [String] {
        let raw: [String?]
        switch f {
        case .title: raw = [title]
        case .author: raw = authors
        case .publisher: raw = [publisher, publisher.map(canonicalPublisher)]
        case .pubYear: raw = [pubYear]
        case .purchaseYear: raw = [purchaseYear]
        case .format: raw = formats
        case .bundle: raw = [bundle]
        case .store: raw = [store]
        case .isbn: raw = isbns
        case .description: raw = [description]
        case .language: raw = [language]
        }
        return raw.compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }
}

public enum AdvancedSearch {
    /// Livros que satisfazem a consulta. Regra sem valor (e que precisa
    /// de valor) e ignorada — linha recem-adicionada nao zera o resultado.
    public static func filter(_ books: [SearchBook], _ q: SearchQuery) throws -> [SearchBook] {
        let active = q.rules.filter { !$0.op.needsValue || !$0.value.isEmpty }
        guard !active.isEmpty else { return books }
        let tests = try active.map(compile)
        return books.filter { b in
            q.matchAll ? tests.allSatisfy { $0(b) } : tests.contains { $0(b) }
        }
    }

    /// Uma linha por obra, com o numero de copias que casaram — o mesmo
    /// livro em dois bundles nao aparece duas vezes. Ordem preservada.
    public static func distinctWorks(_ hits: [SearchBook]) -> [(book: SearchBook, copies: Int)] {
        var order: [(book: SearchBook, copies: Int)] = []
        var index: [Int64: Int] = [:]
        for b in hits {
            if let w = b.workId, let k = index[w] {
                order[k].copies += 1
            } else {
                if let w = b.workId { index[w] = order.count }
                order.append((b, 1))
            }
        }
        return order
    }

    /// Regra → predicado; regex e numero validados uma vez, antes do laco.
    static func compile(_ r: SearchRule) throws -> (SearchBook) -> Bool {
        let field = r.field
        switch r.op {
        case .isEmpty: return { $0.values(field).isEmpty }
        case .isNotEmpty: return { !$0.values(field).isEmpty }
        case .greater, .less:
            guard let n = Double(r.value.replacingOccurrences(of: ",", with: ".")) else {
                throw SearchError.notNumber(r.value)
            }
            let gt = r.op == .greater
            return { b in
                b.values(field).contains { v in
                    guard let x = Double(v.prefix(4)) else { return false }
                    return gt ? x > n : x < n
                }
            }
        case .regex, .notRegex:
            let re: NSRegularExpression
            do {
                re = try NSRegularExpression(
                    pattern: r.value, options: r.caseSensitive ? [] : [.caseInsensitive])
            } catch { throw SearchError.badRegex(r.value) }
            let one: (String) -> Bool = {
                re.firstMatch(in: $0, range: NSRange($0.startIndex..., in: $0)) != nil
            }
            return predicate(field, negative: r.op.isNegative, one)
        default:
            let needle = norm(r.value, r.caseSensitive)
            let one: (String) -> Bool
            switch r.op {
            case .contains, .notContains: one = { norm($0, r.caseSensitive).contains(needle) }
            case .equals, .notEquals: one = { norm($0, r.caseSensitive) == needle }
            case .startsWith: one = { norm($0, r.caseSensitive).hasPrefix(needle) }
            case .endsWith: one = { norm($0, r.caseSensitive).hasSuffix(needle) }
            default: one = { _ in false }
            }
            return predicate(field, negative: r.op.isNegative, one)
        }
    }

    /// Positivo: algum valor casa. Negativo: nenhum casa (campo vazio
    /// "nao contem" qualquer coisa — verdadeiro).
    private static func predicate(_ f: SearchField, negative: Bool,
                                  _ one: @escaping (String) -> Bool) -> (SearchBook) -> Bool {
        negative ? { !$0.values(f).contains(where: one) }
                 : { $0.values(f).contains(where: one) }
    }

    /// Sem diferenciar: ignora caixa, acento e o apostrofo tipografico
    /// (O’Reilly = O'Reilly) — o usuario digita o reto, a fonte grava o curvo.
    static func norm(_ s: String, _ caseSensitive: Bool) -> String {
        let t = s.replacingOccurrences(of: "\u{2019}", with: "'")
            .trimmingCharacters(in: .whitespaces)
        return caseSensitive ? t
            : t.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }
}

extension LibraryDatabase {
    /// Todos os livros com os campos da pesquisa — uma consulta só.
    public func searchBooks() throws -> [SearchBook] {
        try db.read { d in
            try Row.fetchAll(d, sql: """
                SELECT i.id, e.work_id, COALESCE(NULLIF(TRIM(w.title),''), i.remote_name) AS title,
                       (SELECT GROUP_CONCAT(a.name, char(31)) FROM work_authors wa
                          JOIN authors a ON a.id = wa.author_id
                          WHERE wa.work_id = w.id) AS authors,
                       COALESCE(NULLIF(TRIM(e.publisher),''),
                                json_extract(i.extras,'$.payee')) AS publisher,
                       substr(e.pub_date,1,4) AS pub_year,
                       substr(p.purchased_at,1,4) AS purchase_year,
                       (SELECT GROUP_CONCAT(dl.format, char(31)) FROM downloads dl
                          WHERE dl.item_id = i.id) AS formats,
                       p.title AS bundle, s.name AS store,
                       e.isbn13, e.isbn10, w.description, w.language
                FROM items i
                JOIN purchases p ON p.id = i.purchase_id
                LEFT JOIN stores s ON s.id = p.store_id
                LEFT JOIN editions e ON e.id = i.edition_id
                LEFT JOIN works w ON w.id = e.work_id
                ORDER BY title COLLATE NOCASE, i.id
                """)
            .map { r in
                func list(_ k: String) -> [String] {
                    (r[k] as String?)?.split(separator: "\u{1F}").map(String.init) ?? []
                }
                return SearchBook(
                    id: r["id"], workId: r["work_id"], title: r["title"], authors: list("authors"),
                    publisher: r["publisher"], pubYear: r["pub_year"],
                    purchaseYear: r["purchase_year"], formats: list("formats"),
                    bundle: r["bundle"], store: r["store"],
                    isbns: [r["isbn13"], r["isbn10"]].compactMap { $0 },
                    description: r["description"], language: r["language"])
            }
        }
    }
}
