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

/// Como um grupo combina o que tem dentro.
public enum SearchLogic: String, Codable, Sendable, CaseIterable {
    case and, or, nand, nor

    public var label: String {
        switch self {
        case .and: "AND — todas"
        case .or: "OR — qualquer uma"
        case .nand: "NAND — nem todas"
        case .nor: "NOR — nenhuma"
        }
    }

    func combine(_ results: [Bool]) -> Bool {
        switch self {
        case .and: results.allSatisfy { $0 }
        case .or: results.contains(true)
        case .nand: !results.allSatisfy { $0 }
        case .nor: !results.contains(true)
        }
    }
}

/// Item de um grupo: uma condicao ou outro grupo (aninhamento livre:
/// "(A E B) OU NENHUMA(C, D)").
public indirect enum SearchItem: Codable, Sendable, Equatable, Identifiable {
    case rule(SearchRule)
    case group(SearchGroup)

    public var id: UUID {
        switch self {
        case .rule(let r): r.id
        case .group(let g): g.id
        }
    }
}

/// Bloco de itens com UMA OPERACAO POR LIGACAO: `links[i]` liga items[i] a
/// items[i+1] — "A AND B OR C" e nao uma operacao so para o bloco todo.
/// Precedencia (como na barra direta): AND/NAND antes de OR/NOR; NAND/NOR
/// seguidos acumulam (nem todas / nenhuma). `logic`: operacao das ligacoes
/// que ainda nao tem uma propria (formato antigo, ligacao nova) e, com um
/// item so, NAND/NOR negam esse item.
public struct SearchGroup: Codable, Sendable, Equatable, Identifiable {
    public var id = UUID()
    public var logic: SearchLogic
    public var items: [SearchItem]
    public var links: [SearchLogic] = []
    public init(logic: SearchLogic = .and, items: [SearchItem] = [.rule(SearchRule())],
                links: [SearchLogic] = []) {
        self.logic = logic; self.items = items; self.links = links
    }

    private enum Keys: String, CodingKey { case id, logic, items, links }

    /// Grupo salvo antes das ligacoes (sem `links`) le igual: todas as
    /// ligacoes com a operacao do bloco.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        logic = try c.decode(SearchLogic.self, forKey: .logic)
        items = try c.decode([SearchItem].self, forKey: .items)
        links = try c.decodeIfPresent([SearchLogic].self, forKey: .links) ?? []
    }

    /// Operacao entre items[i] e items[i+1].
    public func link(_ i: Int) -> SearchLogic { i < links.count ? links[i] : logic }

    public mutating func setLink(_ i: Int, _ l: SearchLogic) {
        while links.count <= i { links.append(link(links.count)) }
        links[i] = l
    }

    /// Item novo no fim; a ligacao ate ele repete a ultima (ou a do bloco).
    public mutating func append(_ item: SearchItem) {
        if !items.isEmpty { setLink(items.count - 1, items.count > 1 ? link(items.count - 2) : logic) }
        items.append(item)
    }

    /// Remove o item e a ligacao que o prendia ao anterior (ou ao
    /// seguinte, se era o primeiro) — as outras ligacoes ficam onde estao.
    public mutating func remove(id: UUID) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        let full = (0..<max(items.count - 1, 0)).map(link)
        items.remove(at: i)
        var l = full
        if !l.isEmpty { l.remove(at: max(i - 1, 0)) }
        links = l
    }

    /// Condicoes ATIVAS (com valor) em todos os niveis (chip do Filtrar):
    /// linha vazia nao filtra, entao nao conta.
    public var ruleCount: Int {
        items.reduce(0) {
            switch $1 {
            case .rule(let r): $0 + (r.isActive ? 1 : 0)
            case .group(let g): $0 + g.ruleCount
            }
        }
    }
}

public struct SearchQuery: Codable, Sendable, Equatable {
    public var root: SearchGroup

    public init(root: SearchGroup = SearchGroup()) { self.root = root }

    /// Atalho: um grupo so, E (matchAll) ou OU.
    public init(rules: [SearchRule], matchAll: Bool = true) {
        root = SearchGroup(logic: matchAll ? .and : .or, items: rules.map { .rule($0) })
    }

    private enum Keys: String, CodingKey { case root, rules, matchAll }

    /// Formato antigo (rules + matchAll, antes dos grupos) continua lendo:
    /// pesquisa salva antes da mudanca nao se perde.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        if let root = try c.decodeIfPresent(SearchGroup.self, forKey: .root) {
            self.root = root
        } else {
            let rules = try c.decode([SearchRule].self, forKey: .rules)
            let all = try c.decodeIfPresent(Bool.self, forKey: .matchAll) ?? true
            root = SearchGroup(logic: all ? .and : .or, items: rules.map { .rule($0) })
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        try c.encode(root, forKey: .root)
    }
}

public enum SearchError: Error, LocalizedError, Equatable {
    case badRegex(String)
    case notNumber(String)
    /// Pesquisa direta com sintaxe invalida.
    case parse(String)
    public var errorDescription: String? {
        switch self {
        case .badRegex(let p): "Regex inválida: \(p)"
        case .notNumber(let v): "\"\(v)\" não é número"
        case .parse(let m): "Pesquisa direta: \(m)"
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
        guard let test = try compile(q.root) else { return books }
        return books.filter(test)
    }

    /// Quantos livros saem de um grupo (indicador de saida no editor).
    /// nil = grupo sem nada ativo (nao filtra) — distinto de 0.
    public static func count(_ books: [SearchBook], _ g: SearchGroup, distinct: Bool = true) throws -> Int? {
        guard let test = try compile(g) else { return nil }
        let hits = books.filter(test)
        return distinct ? distinctCount(hits) : hits.count
    }

    /// Livros distintos (copias da mesma obra contam uma vez) — o mesmo
    /// numero que a lista de resultados mostra.
    static func distinctCount(_ hits: [SearchBook]) -> Int {
        Set(hits.map { $0.workId ?? -$0.id }).count
    }

    /// Idem, uma condicao sozinha; nil quando falta valor.
    public static func count(_ books: [SearchBook], _ r: SearchRule, distinct: Bool = true) throws -> Int? {
        guard r.isActive else { return nil }
        let hits = books.filter(try compile(r))
        return distinct ? distinctCount(hits) : hits.count
    }

    /// Grupo → predicado; nil quando nao tem nada ativo (regra sem valor
    /// ou grupo vazio nao conta — linha recem-adicionada nao zera nem
    /// inverte o resultado de um NÃO).
    static func compile(_ g: SearchGroup) throws -> ((SearchBook) -> Bool)? {
        var tests: [(SearchBook) -> Bool] = []
        var ops: [SearchLogic] = []
        var lastActive = -1
        for (i, item) in g.items.enumerated() {
            let t: ((SearchBook) -> Bool)?
            switch item {
            case .rule(let r): t = r.isActive ? try compile(r) : nil
            case .group(let sub): t = try compile(sub)
            }
            guard let t else { continue }
            // item(ns) inativo(s) no meio: das ligacoes puladas vale a de
            // MENOR precedencia — "A OR (B vazio) AND C" e "A OR C" como a
            // tela mostra A OR (B AND C); antes valia o AND e virava A AND C
            if lastActive >= 0 {
                let span = (lastActive..<i).map(g.link)
                // (OR/NOR primeiro, depois NAND; so AND se todas forem AND)
                ops.append(span.first { $0 == .or || $0 == .nor } ?? span.first { $0 == .nand } ?? .and)
            }
            tests.append(t)
            lastActive = i
        }
        guard !tests.isEmpty else { return nil }
        if tests.count == 1 {
            let logic = g.logic, t = tests[0]
            return { b in logic.combine([t(b)]) }
        }
        return evaluate(precedence(tests, ops))
    }

    /// Arvore de uma sequencia "x0 op0 x1 op1 x2…": AND/NAND ligam antes de
    /// OR/NOR; AND/OR seguidos achatam, NAND/NOR seguidos acumulam (a NOR b
    /// NOR c = nenhuma). Mesma regra da barra direta.
    indirect enum Expr<T> {
        case leaf(T)
        case node(SearchLogic, [Expr<T>])
    }

    static func precedence<T>(_ xs: [T], _ ops: [SearchLogic]) -> Expr<T> {
        func join(_ l: SearchLogic, _ a: Expr<T>, _ b: Expr<T>, chaining: Bool) -> Expr<T> {
            if case .node(let la, var items) = a, la == l, l == .and || l == .or || chaining {
                items.append(b)
                return .node(l, items)
            }
            return .node(l, [a, b])
        }
        var segs: [Expr<T>] = [], segOps: [SearchLogic] = []
        var cur = Expr.leaf(xs[0])
        var prev: SearchLogic?
        for (k, op) in ops.enumerated() {
            let next = Expr.leaf(xs[k + 1])
            switch op {
            case .and, .nand:
                cur = join(op, cur, next, chaining: prev == op)
                prev = op
            case .or, .nor:
                segs.append(cur); segOps.append(op)
                cur = next; prev = nil
            }
        }
        segs.append(cur)
        var res = segs[0]
        var prevOr: SearchLogic?
        for (k, op) in segOps.enumerated() {
            res = join(op, res, segs[k + 1], chaining: prevOr == op)
            prevOr = op
        }
        return res
    }

    static func evaluate(_ e: Expr<(SearchBook) -> Bool>) -> (SearchBook) -> Bool {
        switch e {
        case .leaf(let t): return t
        case .node(let l, let xs):
            let fs = xs.map(evaluate)
            return { b in l.combine(fs.map { $0(b) }) }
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
            // sem diferenciar = como os outros operadores: caixa, acento e
            // ’/' — acento sai do texto E do padrao; caixa fica com a opcao
            // da regex (dobrar caixa no padrao viraria \D em \d)
            let fold: (String) -> String = r.caseSensitive ? { $0 } : {
                $0.replacingOccurrences(of: "\u{2019}", with: "'")
                    .folding(options: .diacriticInsensitive, locale: nil)
            }
            let re: NSRegularExpression
            do {
                re = try NSRegularExpression(
                    pattern: fold(r.value), options: r.caseSensitive ? [] : [.caseInsensitive])
            } catch { throw SearchError.badRegex(r.value) }
            let one: (String) -> Bool = {
                let s = fold($0)
                return re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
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
    /// `includeExtras: false` so na tela Pesquisa, que conta livros como o
    /// resto do app; condicoes da lista (inclusive na secao Extras) e a
    /// escolha do que baixar precisam dos extras.
    public func searchBooks(includeExtras: Bool = true) throws -> [SearchBook] {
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
                       e.isbn13, e.isbn10, w.description, w.language,
                       (SELECT GROUP_CONCAT(x.isbn13 || COALESCE(char(31) || x.isbn10, ''), char(31))
                          FROM edition_isbns x WHERE x.edition_id = e.id) AS more_isbns
                FROM items i
                JOIN purchases p ON p.id = i.purchase_id
                LEFT JOIN stores s ON s.id = p.store_id
                LEFT JOIN editions e ON e.id = i.edition_id
                LEFT JOIN works w ON w.id = e.work_id
                \(includeExtras ? "" : "WHERE NOT \(LibraryDatabase.extrasSQL(item: "i"))")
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
                    isbns: [r["isbn13"], r["isbn10"]].compactMap { $0 } + list("more_isbns"),
                    description: r["description"], language: r["language"])
            }
        }
    }
}

extension SearchRule {
    /// Regra que filtra: sem valor (ou so espacos — que viravam "" e
    /// casavam com tudo) nao conta. Na regex o espaco e padrao valido.
    var isActive: Bool {
        guard op.needsValue else { return true }
        return op == .regex || op == .notRegex
            ? !value.isEmpty : !value.trimmingCharacters(in: .whitespaces).isEmpty
    }
}
