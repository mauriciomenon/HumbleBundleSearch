import Foundation
import GRDB

/// Um ISBN achado no proprio arquivo (pagina de creditos, metadados do
/// PDF, OPF, EXTH, nome do arquivo). Ferramenta de conferencia: guarda
/// tambem os invalidos, pra apontar erro de impressao/extracao.
public struct ISBNCandidate: Sendable, Equatable {
    public enum Kind: String, Sendable { case ebook, print, unknown }
    /// 13 digitos (ISBN-10 convertido); invalido fica com os digitos crus.
    public var isbn13: String
    /// Como veio, sem separadores: 10 ou 13 caracteres.
    public var original: String
    /// Rotulo perto do numero, minusculo e sem hifen: "ebook", "pbk", "epub"...
    public var label: String?
    public var kind: Kind
    /// "ISBN" ou rotulo perto; numero solto e confianca baixa.
    public var labeled: Bool
    public var valid: Bool
    /// Offset UTF-16 no texto lido (-1 = fora do texto).
    public var position: Int
}

/// Escolha do ISBN DESTA edicao entre os candidatos do arquivo.
public struct ISBNChoice: Sendable, Equatable {
    public enum Verdict: String, Sendable { case chosen, conflict, invalid, none }
    public enum Confidence: Int, Sendable, Comparable {
        case low, medium, high
        public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
    }
    public var isbn13: String?
    public var verdict: Verdict
    public var confidence: Confidence
    public var reason: String
    public var candidates: [ISBNCandidate]
}

extension LocalMetadata {
    // Packt renderiza digitos com fonte propria: o texto extraido traz
    // simbolos no lugar ("@>?" = "978"). Mapa do renamepdfepub
    // (PacktBookProcessor.packt_char_fixes + isbn_ocr_replacements).
    static let mangledDigits: [Character: Character] = ["@": "9", ">": "7", "?": "8", "+": "7"]

    private static let candidateRE: NSRegularExpression = {
        let d = #"[0-9@>?+]"#, s = #"(?:[ \t]?-[ \t]?|[ \t])?"#
        let run13 = #"[9@][7>+][89?](?:"# + s + d + "){10}"
        let run10 = d + "(?:" + s + d + "){8}" + s + #"[0-9Xx@>?+]"#
        return try! NSRegularExpression(pattern: #"(?<![0-9])(?<![0-9]-)(?:("# + run13 + ")|(" + run10 + #"))(?![0-9])"#)
    }()

    private static let labelRE = try! NSRegularExpression(
        pattern: #"\b(e-?books?|ebk|e-?isbn|e-?pub|e-?pdf|pdf|kindle|mobi|digital|electronic|online|print|paperback|pbk|hardcover|hardback|hbk|softcover|softback|cloth)\b"#,
        options: .caseInsensitive)
    private static let parenRE = try! NSRegularExpression(pattern: #"^[ \t]*[\(\[]([^\)\]\n]{1,30})[\)\]]"#)

    /// Todos os ISBNs do texto (13 com 978/979 mesmo sem rotulo; 10 so com
    /// rotulo), com rotulo, checksum e posicao. `assumeLabeled`: o texto
    /// inteiro ja e um campo de ISBN (OPF, EXTH, metadados do PDF).
    public static func candidates(inText text: String, assumeLabeled: Bool = false) -> [ISBNCandidate] {
        // tracos tipograficos e espacos finos viram ASCII — 1:1 em UTF-16,
        // as posicoes continuam valendo pro texto original
        let dashes: Set<Character> = ["\u{2010}", "\u{2011}", "\u{2012}", "\u{2013}", "\u{2014}", "\u{2212}"]
        let spaces: Set<Character> = ["\u{00A0}", "\u{2009}", "\u{202F}"]
        // teto: texto vem do arquivo (PDF/EXTH podem declarar qualquer coisa)
        let t = String(text.prefix(200_000).map { dashes.contains($0) ? "-" : spaces.contains($0) ? " " : $0 })
        let ns = t as NSString
        var out: [ISBNCandidate] = []
        var prevEnd = 0
        for m in candidateRE.matches(in: t, range: NSRange(location: 0, length: ns.length)) {
            let is13 = m.range(at: 1).location != NSNotFound
            let digits = String(ns.substring(with: m.range).compactMap { c -> Character? in
                if let r = mangledDigits[c] { return r }
                return c.isASCII && (c.isNumber || c == "X" || c == "x") ? Character(c.uppercased()) : nil
            })
            // rotulo depois: "978-1-119-80553-9 (ebk)"
            var end = m.range.location + m.range.length
            let after = NSRange(location: end, length: min(40, ns.length - end))
            var label: String?
            if let p = parenRE.firstMatch(in: t, range: after) {
                label = lastLabel(ns.substring(with: p.range(at: 1)))
                end = p.range.location + p.range.length
            }
            // rotulo antes: da linha (ou da anterior, se a linha so tem o
            // numero), sem passar do candidato anterior
            let lineStart = ns.lineRange(for: NSRange(location: m.range.location, length: 0)).location
            // o rotulo "depois" do anterior pode ter engolido este numero
            // ("ISBN X (Y)"): prevEnd passa do inicio — clamp, senao o
            // recorte tinha comprimento negativo e derrubava o processo
            let floor = min(prevEnd, m.range.location)
            var from = max(lineStart, floor)
            var before = ns.substring(with: NSRange(location: from, length: m.range.location - from))
            if before.rangeOfCharacter(from: .letters) == nil, from == lineStart, lineStart > floor {
                let prevLine = ns.lineRange(for: NSRange(location: lineStart - 1, length: 0)).location
                from = max(prevLine, floor)
                before = ns.substring(with: NSRange(location: from, length: m.range.location - from))
            }
            label = label ?? lastLabel(before)
            prevEnd = end
            let labeled = assumeLabeled || label != nil || before.range(of: "isbn", options: .caseInsensitive) != nil
            guard is13 || labeled else { continue }   // 10 digitos soltos: telefone, codigo...
            let valid = is13 ? LibraryDatabase.isValidISBN13(digits) : LibraryDatabase.isValidISBN10(digits)
            out.append(ISBNCandidate(
                isbn13: is13 ? digits : (LibraryDatabase.isbn13Of10(digits) ?? digits),
                original: digits, label: label, kind: kind(of: label), labeled: labeled,
                valid: valid, position: m.range.location))
        }
        return out
    }

    private static func lastLabel(_ s: String) -> String? {
        let ns = s as NSString
        guard let m = labelRE.matches(in: s, range: NSRange(location: 0, length: ns.length)).last else { return nil }
        let l = ns.substring(with: m.range).lowercased().replacingOccurrences(of: "-", with: "")
        return l == "ebooks" ? "ebook" : l
    }

    private static func kind(of label: String?) -> ISBNCandidate.Kind {
        guard let label else { return .unknown }
        return ["print", "paperback", "pbk", "hardcover", "hardback", "hbk", "softcover", "softback", "cloth"]
            .contains(label) ? .print : .ebook
    }

    /// Peso de um candidato pra um arquivo deste formato: rotulo do proprio
    /// formato > ebook generico > outro formato digital > so "ISBN" >
    /// impresso > numero solto.
    static func weight(_ c: ISBNCandidate, format: String) -> Int {
        guard c.labeled else { return 0 }
        switch c.kind {
        case .print: return 1
        case .unknown: return 2
        case .ebook:
            let own: [String: Set<String>] = ["pdf": ["pdf", "epdf"], "epub": ["epub"],
                                              "mobi": ["mobi", "kindle"], "azw3": ["mobi", "kindle"],
                                              "azw": ["mobi", "kindle"], "prc": ["mobi", "kindle"]]
            if own[format.lowercased()]?.contains(c.label ?? "") == true { return 5 }
            return ["epub", "epdf", "pdf", "mobi", "kindle"].contains(c.label ?? "") ? 3 : 4
        }
    }

    /// Escolhe o ISBN desta edicao. Checksum invalido nunca e escolhido;
    /// 10 e 13 do mesmo livro contam como um; dois livros validos com o
    /// mesmo peso = conflito (nao chuta).
    public static func chooseISBN(_ cands: [ISBNCandidate], format: String) -> ISBNChoice {
        var r = ISBNChoice(isbn13: nil, verdict: .none, confidence: .low, reason: "nenhum ISBN no arquivo",
                           candidates: cands)
        let valid = cands.filter(\.valid)
        guard !valid.isEmpty else {
            if !cands.isEmpty {
                r.verdict = .invalid
                r.reason = "só ISBNs com dígito verificador inválido: " + cands.map(\.original).joined(separator: ", ")
            }
            return r
        }
        var best: [String: Int] = [:]
        for c in valid { best[c.isbn13] = max(best[c.isbn13] ?? -1, weight(c, format: format)) }
        let top = best.values.max()!
        let tied = best.filter { $0.value == top }.keys.sorted()
        r.confidence = top >= 4 ? .high : top >= 1 ? .medium : .low
        guard tied.count == 1 else {
            r.verdict = .conflict
            r.reason = "livros diferentes com o mesmo peso: " + tied.joined(separator: ", ")
            return r
        }
        r.isbn13 = tied[0]
        r.verdict = .chosen
        let c = valid.filter { $0.isbn13 == tied[0] }.max { weight($0, format: format) < weight($1, format: format) }!
        r.reason = c.labeled ? "rótulo \(c.label ?? "ISBN")" + (best.count > 1 ? " entre \(best.count) ISBNs" : "")
                             : "número 978/979 sem rótulo"
        return r
    }
}

/// Conferencia do ISBN do arquivo baixado contra o da edicao no banco.
public struct FileISBNCheck: Sendable, Equatable {
    public enum Status: String, Sendable {
        /// escolhido = ISBN da edicao
        case match
        /// ISBN da edicao aparece no arquivo, mas nao e o escolhido (ex.: impresso)
        case listed
        /// arquivo aponta outro livro
        case mismatch
        /// edicao sem ISBN; o arquivo tem
        case missingInEdition
        case conflict, invalid, notFound
    }
    public var itemId: Int64
    public var editionId: Int64?
    public var path: String
    public var format: String
    public var editionISBN13: String?
    public var status: Status
    public var choice: ISBNChoice
}

extension LibraryDatabase {
    /// Confere os arquivos baixados de um item. Le o banco e os arquivos
    /// fora do actor (nonisolated): chamavel de background sem travar a UI.
    /// So leitura — nunca troca o ISBN gravado.
    public nonisolated func fileISBNCheck(itemId: Int64) throws -> [FileISBNCheck] {
        try fileISBNChecks(filter: "AND i.id = \(itemId)")
    }

    /// Todos os arquivos baixados; devolve so o que merece olhar (tudo
    /// menos match/listed/notFound) e resume no log.
    public nonisolated func auditFileISBNs() throws -> [FileISBNCheck] {
        let all = try fileISBNChecks(filter: "")
        let bad = all.filter { ![.match, .listed, .notFound].contains($0.status) }
        Log.write("isbn", "conferência de ISBN dos arquivos: \(all.count) lidos, \(bad.count) a revisar")
        for c in bad {
            Log.write("isbn", "\(c.status.rawValue) item \(c.itemId): banco \(c.editionISBN13 ?? "-"), "
                      + "arquivo \(c.choice.isbn13 ?? "-") (\(c.choice.reason)) — \(c.path)")
        }
        return bad
    }

    nonisolated func fileISBNChecks(filter: String) throws -> [FileISBNCheck] {
        let rows: [(Int64, Int64?, String, String, String?, String?)] = try db.read { d in
            try Row.fetchAll(d, sql: """
                SELECT i.id AS iid, e.id AS eid, dl.local_path AS path, lower(dl.format) AS fmt,
                       NULLIF(e.isbn13,'') AS i13, NULLIF(e.isbn10,'') AS i10
                FROM items i JOIN downloads dl ON dl.item_id = i.id
                LEFT JOIN editions e ON e.id = i.edition_id
                WHERE dl.local_path IS NOT NULL
                  AND lower(dl.format) IN ('epub','pdf','mobi','azw','azw3','prc') \(filter)
                ORDER BY i.id
                """).map { ($0["iid"], $0["eid"], $0["path"], $0["fmt"], $0["i13"], $0["i10"]) }
        }
        return rows.map { iid, eid, path, fmt, i13, i10 in
            let m = autoreleasepool { LocalMetadata.read(path: path, format: fmt) }
            let choice = m?.isbnChoice ?? LocalMetadata.chooseISBN([], format: fmt)
            let ed = i13.flatMap(LibraryDatabase.normalizeISBN) ?? i10.flatMap(LibraryDatabase.normalizeISBN)
                .flatMap(LibraryDatabase.isbn13Of10)
            let status: FileISBNCheck.Status
            switch choice.verdict {
            case .none: status = .notFound
            case .invalid: status = .invalid
            case .conflict, .chosen:
                if ed != nil, choice.isbn13 == ed { status = .match }
                else if let ed, choice.candidates.contains(where: { $0.valid && $0.isbn13 == ed }) { status = .listed }
                else if choice.verdict == .conflict { status = .conflict }
                else { status = ed == nil ? .missingInEdition : .mismatch }
            }
            return FileISBNCheck(itemId: iid, editionId: eid, path: path, format: fmt,
                                 editionISBN13: ed, status: status, choice: choice)
        }
    }
}
