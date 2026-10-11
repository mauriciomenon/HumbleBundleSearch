import Foundation

/// Pesquisa direta: uma linha com operadores, traduzida para a mesma
/// arvore de grupos da pesquisa avancada.
///
///     python && !editora:packt
///     (rust || go) AND NOT autor:vazio
///     titulo:/^learn/ ano:>2020          (lado a lado = E)
///
/// Operadores: `&&` `AND`, `||` `OR`, `!` `NOT` `-` (prefixo), `NAND`, `NOR`.
/// Precedencia: NOT > AND/NAND > OR/NOR; parenteses agrupam.
/// Termo solto procura em titulo, autor e editora. `campo:valor` contem,
/// `campo:=valor` igual, `campo:/re/` regex, `campo:>N` `campo:<N`,
/// `campo:vazio` sem valor. Aspas pra espaco: `autor:"Zed Shaw"`.
public enum DirectSearch {
    public static let fields: [String: SearchField] = [
        "titulo": .title, "título": .title, "title": .title,
        "autor": .author, "author": .author,
        "editora": .publisher, "publisher": .publisher,
        "ano": .pubYear, "year": .pubYear, "publicacao": .pubYear, "publicação": .pubYear,
        "compra": .purchaseYear, "comprado": .purchaseYear,
        "formato": .format, "format": .format,
        "bundle": .bundle, "loja": .store, "store": .store,
        "isbn": .isbn, "sinopse": .description, "idioma": .language, "lang": .language,
    ]

    /// nil = linha vazia (nao filtra).
    public static func parse(_ text: String) throws -> SearchGroup? {
        var p = Parser(tokens: try lex(text))
        guard !p.atEnd else { return nil }
        let node = try p.orExpr()
        guard p.atEnd else { throw SearchError.parse("sobrou \"\(p.peekText)\" — falta operador ou parêntese") }
        if case .group(let g) = node { return g }
        return SearchGroup(logic: .and, items: [node])
    }

    // MARK: - lexer

    enum Tok: Equatable {
        case lparen, rparen, and, or, nand, nor, not
        /// campo (opcional) + valor cru; `quoted`/`regex` dizem como veio
        case term(field: String?, value: String, quoted: Bool, regex: Bool)
    }

    static func lex(_ text: String) throws -> [Tok] {
        var out: [Tok] = []
        var i = text.startIndex
        func peek(_ s: String) -> Bool { text[i...].hasPrefix(s) }
        while i < text.endIndex {
            let c = text[i]
            if c.isWhitespace { i = text.index(after: i); continue }
            if c == "(" { out.append(.lparen); i = text.index(after: i); continue }
            if c == ")" { out.append(.rparen); i = text.index(after: i); continue }
            if peek("&&") { out.append(.and); i = text.index(i, offsetBy: 2); continue }
            if peek("||") { out.append(.or); i = text.index(i, offsetBy: 2); continue }
            if c == "!" || c == "-" { out.append(.not); i = text.index(after: i); continue }
            // termo: [campo:]valor
            var field: String?
            var j = i
            while j < text.endIndex, text[j].isLetter { j = text.index(after: j) }
            if j < text.endIndex, j > i, text[j] == ":" {
                field = String(text[i..<j]).lowercased()
                i = text.index(after: j)
            }
            let (value, quoted, regex, next) = try readValue(text, from: i)
            i = next
            if field == nil, !quoted, !regex {
                switch value.uppercased() {
                // so os operadores em ingles: "e"/"ou" sao palavras comuns
                // em titulos ("Python e Dados") e nao podem virar operador
                case "AND": out.append(.and); continue
                case "OR": out.append(.or); continue
                case "NOT": out.append(.not); continue
                case "NAND": out.append(.nand); continue
                case "NOR": out.append(.nor); continue
                default: break
                }
            }
            guard !value.isEmpty || quoted else {
                throw SearchError.parse(field.map { "campo \($0): sem valor" } ?? "termo vazio")
            }
            out.append(.term(field: field, value: value, quoted: quoted, regex: regex))
        }
        return out
    }

    /// "texto com espaco", /regex/ ou palavra ate espaco/parentese.
    static func readValue(_ text: String, from start: String.Index) throws
        -> (String, Bool, Bool, String.Index) {
        guard start < text.endIndex else { return ("", false, false, start) }
        let c = text[start]
        if c == "\"" || c == "/" {
            var j = text.index(after: start)
            var v = ""
            while j < text.endIndex, text[j] != c {
                // \/ dentro da regex e \" dentro das aspas
                if text[j] == "\\", text.index(after: j) < text.endIndex,
                   text[text.index(after: j)] == c {
                    v.append(c); j = text.index(j, offsetBy: 2); continue
                }
                v.append(text[j]); j = text.index(after: j)
            }
            guard j < text.endIndex else {
                throw SearchError.parse(c == "\"" ? "aspas sem fechar" : "regex sem a barra final /")
            }
            return (v, c == "\"", c == "/", text.index(after: j))
        }
        var j = start
        while j < text.endIndex, !text[j].isWhitespace, text[j] != "(", text[j] != ")" {
            j = text.index(after: j)
        }
        return (String(text[start..<j]), false, false, j)
    }

    // MARK: - parser (descida recursiva)

    struct Parser {
        let tokens: [Tok]
        var pos = 0
        var atEnd: Bool { pos >= tokens.count }
        var peekText: String {
            guard !atEnd else { return "" }
            if case .term(_, let v, _, _) = tokens[pos] { return v }
            return "\(tokens[pos])"
        }

        mutating func orExpr() throws -> SearchItem {
            var left = try andExpr()
            while !atEnd, tokens[pos] == .or || tokens[pos] == .nor {
                let nor = tokens[pos] == .nor
                pos += 1
                guard !atEnd else { throw SearchError.parse("\(nor ? "NOR" : "OR") sem termo à direita") }
                let right = try andExpr()
                left = nor ? .group(SearchGroup(logic: .nor, items: [left, right]))
                           : join(.or, left, right)
            }
            return left
        }

        mutating func andExpr() throws -> SearchItem {
            var left = try unary()
            while !atEnd {
                let t = tokens[pos]
                if t == .and || t == .nand {
                    pos += 1
                    guard !atEnd else { throw SearchError.parse("\(t == .nand ? "NAND" : "AND") sem termo à direita") }
                    let right = try unary()
                    left = t == .nand ? .group(SearchGroup(logic: .nand, items: [left, right]))
                                      : join(.and, left, right)
                } else if t == .rparen || t == .or || t == .nor {
                    break
                } else {
                    // lado a lado = E
                    left = join(.and, left, try unary())
                }
            }
            return left
        }

        mutating func unary() throws -> SearchItem {
            guard !atEnd else { throw SearchError.parse("faltou um termo") }
            if tokens[pos] == .not {
                pos += 1
                return .group(SearchGroup(logic: .nor, items: [try unary()]))
            }
            return try primary()
        }

        mutating func primary() throws -> SearchItem {
            guard !atEnd else { throw SearchError.parse("faltou um termo") }
            switch tokens[pos] {
            case .lparen:
                pos += 1
                let inner = try orExpr()
                guard !atEnd, tokens[pos] == .rparen else { throw SearchError.parse("parêntese sem fechar") }
                pos += 1
                return inner
            case .term(let f, let v, let q, let re):
                pos += 1
                return try DirectSearch.term(field: f, value: v, quoted: q, regex: re)
            case .rparen: throw SearchError.parse("parêntese fechando sem abrir")
            default: throw SearchError.parse("operador sem termo à esquerda")
            }
        }

        /// A E (B E C) vira um grupo so — arvore mais rasa, leitura melhor.
        func join(_ logic: SearchLogic, _ l: SearchItem, _ r: SearchItem) -> SearchItem {
            var items: [SearchItem] = []
            for x in [l, r] {
                if case .group(let g) = x, g.logic == logic { items += g.items } else { items.append(x) }
            }
            return .group(SearchGroup(logic: logic, items: items))
        }
    }

    /// Termo → condicao (ou grupo OU nos campos principais, se sem campo).
    static func term(field: String?, value: String, quoted: Bool, regex: Bool) throws -> SearchItem {
        guard let field else {
            let op: SearchOp = regex ? .regex : .contains
            return .group(SearchGroup(logic: .or, items: [SearchField.title, .author, .publisher].map {
                .rule(SearchRule(field: $0, op: op, value: value))
            }))
        }
        guard let f = fields[field] else {
            throw SearchError.parse("campo desconhecido \"\(field):\" — use titulo:, autor:, editora:, ano:, compra:, formato:, bundle:, loja:, isbn:, sinopse:, idioma:")
        }
        if regex { return .rule(SearchRule(field: f, op: .regex, value: value)) }
        if !quoted, ["vazio", "empty"].contains(value.lowercased()) {
            return .rule(SearchRule(field: f, op: .isEmpty))
        }
        if !quoted, let first = value.first, "><=".contains(first) {
            let rest = String(value.dropFirst())
            switch first {
            case ">": return .rule(SearchRule(field: f, op: .greater, value: rest))
            case "<": return .rule(SearchRule(field: f, op: .less, value: rest))
            default: return .rule(SearchRule(field: f, op: .equals, value: rest))
            }
        }
        return .rule(SearchRule(field: f, op: .contains, value: value))
    }
}

/// Leitura humana de uma arvore — "como a pesquisa foi entendida" e a
/// linha de construcao do editor avancado.
extension AdvancedSearch {
    public static func describe(_ g: SearchGroup, rule: (SearchRule) -> String) -> String {
        describe(g, top: true, rule: rule)
    }

    static func describe(_ g: SearchGroup, top: Bool, rule: (SearchRule) -> String) -> String {
        let parts = g.items.map { item -> String in
            switch item {
            case .rule(let r): rule(r)
            case .group(let sub): describe(sub, top: false, rule: rule)
            }
        }
        let joiner = (g.logic == .and || g.logic == .nand) ? " AND " : " OR "
        let body = parts.count == 1 ? parts[0] : parts.joined(separator: joiner)
        switch g.logic {
        case .and, .or: return top || parts.count == 1 ? body : "(\(body))"
        case .nand, .nor: return parts.count == 1 ? "NOT \(body)" : "NOT (\(body))"
        }
    }

    /// "título contém “python”" — texto de uma condicao.
    public static func phrase(_ r: SearchRule) -> String {
        let f = r.field.label.lowercased()
        return r.op.needsValue ? "\(f) \(r.op.label) “\(r.value)”" : "\(f) \(r.op.label)"
    }
}
