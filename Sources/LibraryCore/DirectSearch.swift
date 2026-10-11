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
            // "-" so e NAO colado ao termo ("-packt"); sozinho e texto
            // ("Python - Data Science")
            if c == "!" || (c == "-" && text.index(after: i) < text.endIndex
                                     && !text[text.index(after: i)].isWhitespace) {
                out.append(.not); i = text.index(after: i); continue
            }
            // termo: [campo:]valor — so campo conhecido; "Course:" de um
            // titulo colado continua texto
            var field: String?
            var j = i
            while j < text.endIndex, text[j].isLetter { j = text.index(after: j) }
            // campo desconhecido colado ao valor ("cor:azul") segue como
            // campo (e da o erro); seguido de espaco/fim e palavra de titulo
            let afterColon = j < text.endIndex ? text.index(after: j) : j
            if j < text.endIndex, j > i, text[j] == ":",
               fields[String(text[i..<j]).lowercased()] != nil
                || (afterColon < text.endIndex && !text[afterColon].isWhitespace) {
                field = String(text[i..<j]).lowercased()
                i = text.index(after: j)
                // editora:!packt = NAO editora contem packt
                if i < text.endIndex, text[i] == "!" { out.append(.not); i = text.index(after: i) }
            }
            let (value, quoted, regex, next) = try readValue(text, from: i)
            i = next
            if field == nil, !quoted, !regex {
                switch value {
                // so em ingles e MAIUSCULAS: "e"/"ou" e "not"/"or" minusculos
                // sao palavras de titulo ("Things Not Seen")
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
        // para tambem em && e || colados: "python&&rust"
        while j < text.endIndex, !text[j].isWhitespace, text[j] != "(", text[j] != ")",
              !text[j...].hasPrefix("&&"), !text[j...].hasPrefix("||") {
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
            var chainingNor = false
            while !atEnd, tokens[pos] == .or || tokens[pos] == .nor {
                let nor = tokens[pos] == .nor
                pos += 1
                guard !atEnd else { throw SearchError.parse("\(nor ? "NOR" : "OR") sem termo à direita") }
                let right = try andExpr()
                // a NOR b NOR c = nenhuma das tres (como o bloco NOR), nao
                // NOR(NOR(a,b),c)
                left = nor ? chain(.nor, left, right, extend: chainingNor) : join(.or, left, right)
                chainingNor = nor
            }
            return left
        }

        mutating func andExpr() throws -> SearchItem {
            var left = try unary()
            var chainingNand = false
            while !atEnd {
                let t = tokens[pos]
                if t == .and || t == .nand {
                    pos += 1
                    guard !atEnd else { throw SearchError.parse("\(t == .nand ? "NAND" : "AND") sem termo à direita") }
                    let right = try unary()
                    // a NAND b NAND c = nem todas as tres
                    left = t == .nand ? chain(.nand, left, right, extend: chainingNand)
                                      : join(.and, left, right)
                    chainingNand = t == .nand
                } else if t == .rparen || t == .or || t == .nor {
                    break
                } else {
                    // lado a lado = E
                    left = join(.and, left, try unary())
                    chainingNand = false
                }
            }
            return left
        }

        /// NAND/NOR seguidos do mesmo operador acumulam no mesmo grupo.
        func chain(_ logic: SearchLogic, _ l: SearchItem, _ r: SearchItem, extend: Bool) -> SearchItem {
            if extend, case .group(var g) = l, g.logic == logic {
                g.items.append(r)
                return .group(g)
            }
            return .group(SearchGroup(logic: logic, items: [l, r]))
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
            // "ano:> 2020" deixava o 2020 virar texto solto, sem aviso
            guard !rest.isEmpty else {
                throw SearchError.parse("campo \(field): falta o valor depois de \(first) (sem espaço: \(field):\(first)2020)")
            }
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

    /// Com a operacao de CADA ligacao e a mesma precedencia do filtro: o
    /// texto mostra exatamente como a pesquisa e avaliada.
    static func describe(_ g: SearchGroup, top: Bool, rule: (SearchRule) -> String) -> String {
        let parts = g.items.map { item -> String in
            switch item {
            case .rule(let r): rule(r)
            case .group(let sub): describe(sub, top: false, rule: rule)
            }
        }
        guard !parts.isEmpty else { return "" }
        if parts.count == 1 {
            switch g.logic {
            case .and, .or: return parts[0]
            case .nand, .nor: return "NOT \(parts[0])"
            }
        }
        let ops = (0..<parts.count - 1).map(g.link)
        return render(precedence(parts, ops), top: top)
    }

    static func render(_ e: Expr<String>, top: Bool) -> String {
        switch e {
        case .leaf(let s): return s
        case .node(let l, let xs):
            let inner = xs.map { render($0, top: false) }
            let joiner = (l == .and || l == .nand) ? " AND " : " OR "
            let body = inner.joined(separator: joiner)
            switch l {
            case .and, .or: return top ? body : "(\(body))"
            case .nand, .nor: return "NOT (\(body))"
            }
        }
    }

    /// "título contém “python”" — texto de uma condicao.
    public static func phrase(_ r: SearchRule) -> String {
        let f = r.field.label.lowercased()
        return r.op.needsValue ? "\(f) \(r.op.label) “\(r.value)”" : "\(f) \(r.op.label)"
    }
}
