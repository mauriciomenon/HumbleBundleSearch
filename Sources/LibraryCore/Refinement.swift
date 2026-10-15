import Foundation
import GRDB

/// Refinamento por varias fontes.
///
/// Antes: cadeia "a primeira fonte que responde ganha". Uma fonte com erro
/// (OpenLibrary guarda o titulo de TRABALHO de livros da Packt/Wiley:
/// "Azure OpenAI Essentials" la e "Unlocking Creativity with Azure OpenAI")
/// virava o dado visivel, sem nenhuma outra opiniao.
///
/// Agora: cada fonte que fala de um livro deixa o que disse em
/// `field_candidates` (invisivel para o usuario). O valor VISIVEL de cada
/// campo e escolhido entre os candidatos:
///  1. agrupa valores equivalentes (mesmo titulo a menos de subtitulo/edicao,
///     mesma casa editorial, mesmo ano, autores em comum…);
///  2. o grupo com mais peso vence (soma da confiabilidade das fontes que
///     concordam — Google/Amazon/CBL valem mais que OpenLibrary);
///  3. o texto exibido vem da melhor fonte DE CATALOGO dentro do grupo
///     (titulo limpo do Google em vez do "…, 3E" da loja);
///  4. edicao manual sempre vence.
public enum Refinement {
    /// Campos refinados: nome (o mesmo da proveniencia) e onde mora.
    public enum Field: String, CaseIterable, Sendable {
        case title = "título", subtitle = "subtítulo", authors = "autor", description = "sinopse"
        case publisher = "editora", year = "ano", pages = "páginas", language = "idioma"

        var isWork: Bool { [.title, .subtitle, .authors, .description].contains(self) }
        var subject: String { isWork ? "work" : "edition" }
    }

    /// Confiabilidade medida/esperada de cada fonte (0…1); manual vence tudo.
    public static func weight(_ source: String) -> Double {
        let s = source.lowercased()
        if s.hasPrefix("anterior (") {
            // valor gravado antes do registro por fonte: a fonte original,
            // com desconto por nao ter sido conferido campo a campo
            let inner = String(s.dropFirst("anterior (".count).dropLast())
            return min(weight(inner), 0.9) * 0.9
        }
        if s.contains("manual") { return 100 }
        // o proprio arquivo do livro (OPF da editora): sozinho vence 2
        // catalogos fracos (OL+Apple = 1.25), mas 3 fontes concordando
        // contra ele (EPUB com metadado relaxado) ainda ganham
        if s == "arquivo" { return 1.5 }
        if s.hasPrefix("página da editora") { return 0.95 }
        if s.hasPrefix("google") { return 0.9 }
        if s == "amazon" { return 0.9 }
        if s == "brasilapi:cbl" { return 0.9 }
        if s.hasPrefix("brasilapi") { return 0.8 }
        if s == "humble" { return 0.85 }
        if s.hasPrefix("apple") { return 0.75 }
        if s == "csv" { return 0.7 }
        if s.hasPrefix("openlibrary") || s.hasPrefix("ol_") { return 0.5 }
        return 0.3
    }

    /// Ordem para o TEXTO exibido dentro do grupo vencedor: catalogo antes
    /// de loja (o titulo da Humble traz "3E", "- Fourth Edition").
    static func displayRank(_ source: String, _ f: Field = .publisher) -> Int {
        var s = source.lowercased()
        // "anterior (openlibrary)" exibe como a fonte de origem, logo depois dela
        var after = 0
        if s.hasPrefix("anterior (") { s = String(s.dropFirst("anterior (".count)); after = 1 }
        // CBL (agencia brasileira do ISBN) antes da Amazon: texto de registro,
        // sem o que a loja acrescenta ao titulo. Titulo: a loja (Humble) antes
        // do OpenLibrary (caixa certa, titulo comercial); editora: o nome do
        // catalogo antes do rotulo curto da loja
        // autores: Amazon antes do CBL (o CBL lista tradutores como autores;
        // a Amazon separa pelo papel)
        let order: [String] = switch f {
        case .title: ["manual", "arquivo", "página da editora", "google", "brasilapi:cbl", "amazon", "brasilapi",
                      "apple", "humble", "openlibrary", "csv"]
        case .authors: ["manual", "arquivo", "página da editora", "google", "amazon", "brasilapi:cbl", "brasilapi",
                        "apple", "openlibrary", "csv", "humble"]
        default: ["manual", "página da editora", "google", "brasilapi:cbl", "amazon", "brasilapi",
                  "apple", "arquivo", "openlibrary", "csv", "humble"]
        }
        return (order.firstIndex { s.contains($0) } ?? order.count) * 2 + after
    }

    public struct Candidate: Sendable, Equatable {
        public var source: String
        public var value: String
    }

    /// Valores equivalentes? (mesmo grupo de votos)
    static func same(_ f: Field, _ a: String, _ b: String) -> Bool {
        switch f {
        case .title:
            return LibraryDatabase.sigSequence(a) == LibraryDatabase.sigSequence(b)
                || LibraryDatabase.titleMatches(a, b) || LibraryDatabase.titleMatches(b, a)
        case .subtitle, .description:
            return LibraryDatabase.normalizeTitle(a) == LibraryDatabase.normalizeTitle(b)
        case .authors:
            let x = authorKeys(a), y = authorKeys(b)
            return !x.isEmpty && !x.isDisjoint(with: y)
        case .publisher:
            return LibraryDatabase.publishingHouse(a) == LibraryDatabase.publishingHouse(b)
        case .year:
            return a.prefix(4) == b.prefix(4)
        case .pages:
            guard let x = Double(a), let y = Double(b), max(x, y) > 0 else { return a == b }
            return abs(x - y) / max(x, y) <= 0.1
        case .language:
            return languageKey(a) == languageKey(b)
        }
    }

    /// Autores: lista JSON ["A","B"] → sobrenomes normalizados.
    static func authorKeys(_ json: String) -> Set<String> {
        Set(authorList(json).compactMap { name in
            // "Jr."/"Filho"/"Neto" nao e sobrenome: "John Smith Jr." e
            // "Bob Jones Jr." viravam o mesmo autor "jr"
            name.split(separator: " ").map { LibraryDatabase.normalizeTitle(String($0)) }
                .filter { !$0.isEmpty }.last { !nameSuffixes.contains($0) }
        })
    }

    static let nameSuffixes: Set<String> = ["jr", "sr", "filho", "neto", "junior", "sobrinho",
                                            "ii", "iii", "iv"]

    static func authorList(_ json: String) -> [String] {
        (try? JSONDecoder().decode([String].self, from: Data(json.utf8))) ?? []
    }

    static func languageKey(_ s: String) -> String {
        switch s.lowercased().prefix(3) {
        case "eng", "en", "ing", "en-": return "en"
        case "por", "pt", "pt-": return "pt"
        case "spa", "es", "esp": return "es"
        default: return String(s.lowercased().prefix(2))
        }
    }

    /// Vencedor de um campo: (valor exibido, fontes que concordam). nil sem
    /// candidatos. Sinopse nao vota (textos diferentes dizem o mesmo): vence
    /// a fonte mais confiavel.
    public static func choose(_ f: Field, _ cands: [Candidate])
        -> (value: String, sources: [String], shownBy: String)? {
        var cs = cands.filter { !$0.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard !cs.isEmpty else { return nil }
        // "anterior (openlibrary)" e o valor antigo da MESMA fonte: com a
        // resposta nova dela presente, nao vota de novo (OL contava 2 vezes)
        let fresh = Set(cs.map { $0.source.lowercased() }.filter { !$0.hasPrefix("anterior (") })
        cs = cs.filter { c in
            let s = c.source.lowercased()
            guard s.hasPrefix("anterior (") else { return true }
            let inner = String(s.dropFirst("anterior (".count).dropLast())
            return !fresh.contains { $0 == inner || $0.hasPrefix(inner) }
        }
        if let manual = cs.filter({ weight($0.source) >= 100 }).last {
            return (manual.value, [manual.source], manual.source)
        }
        if f == .description {
            let best = cs.max { (weight($0.source), -displayRank($0.source, f)) < (weight($1.source), -displayRank($1.source, f)) }!
            return (best.value, [best.source], best.source)
        }
        // ano implausivel (ISBN so existe desde 1970; livro do ano que vem
        // ainda vale) nao vota quando ha outro: "1920" digitado errado no
        // Google + copiado no OpenLibrary somava mais que a Amazon (2020)
        if f == .year {
            let thisYear = Calendar.current.component(.year, from: Date())
            let ok = cs.filter { (1970...(thisYear + 1)).contains(Int($0.value.prefix(4)) ?? 0) }
            if !ok.isEmpty { cs = ok }
        }
        // grupos de valores equivalentes (cada fonte vota uma vez)
        var groups: [[Candidate]] = []
        for c in cs {
            if let i = groups.firstIndex(where: { g in g.contains { same(f, $0.value, c.value) } }) {
                groups[i].append(c)
            } else {
                groups.append([c])
            }
        }
        func score(_ g: [Candidate]) -> Double {
            var seen = Set<String>()
            return g.reduce(0) { acc, c in seen.insert(c.source).inserted ? acc + weight(c.source) : acc }
        }
        let best = groups.max { a, b in
            (score(a), -a.map { displayRank($0.source, f) }.min()!) < (score(b), -b.map { displayRank($0.source, f) }.min()!)
        }!
        // texto: melhor fonte do grupo, mas nunca CAIXA ALTA se ha outro
        // autores: a lista MAIS COMPLETA do grupo (a Amazon mostra 1 de 3 e
        // o sobrenome em comum ja junta as listas no mesmo grupo)
        // (o CBL lista tradutores como autores: nao entra nessa conta)
        func completeness(_ c: Candidate) -> Int {
            f == .authors && !c.source.lowercased().hasPrefix("brasilapi") ? -authorList(c.value).count : 0
        }
        let shown = best.min {
            (completeness($0), isShouting($0.value) ? 1 : 0, displayRank($0.source, f))
            < (completeness($1), isShouting($1.value) ? 1 : 0, displayRank($1.source, f))
        }!
        return (shown.value, Array(Set(best.map(\.source))).sorted(), shown.source)
    }

    /// "HIGH-PERFORMANCE WEB APPS" — titulo todo em maiusculas (loja).
    static func isShouting(_ s: String) -> Bool {
        let letters = s.filter(\.isLetter)
        return letters.count >= 6 && letters == letters.uppercased()
    }

    /// Fonte de catalogo (pode reescrever o texto mesmo quando as fontes
    /// concordam): editora, Google, Amazon, CBL, Apple — nao a loja nem o
    /// OpenLibrary.
    static func isCatalog(_ source: String) -> Bool {
        let s = source.lowercased()
        return weight(s) >= 0.75 && s != "humble" && !s.hasPrefix("anterior")
    }
}

extension LibraryDatabase {
    // MARK: - registro de candidatos

    /// Grava o que `source` diz de uma edicao (e da obra dela). Uma linha por
    /// (assunto, campo, fonte): a fonte que responder de novo atualiza.
    func recordCandidates(editionId: Int64, workId: Int64, from d: EditionDraft, source: String) throws {
        var values: [(Refinement.Field, String?)] = [
            (.title, d.title), (.subtitle, d.subtitle), (.description, d.description),
            (.publisher, d.publisher), (.year, d.pubDate), (.pages, d.pages.map(String.init)),
            (.language, d.language),
        ]
        if !d.authors.isEmpty {
            values.append((.authors, String(decoding: try JSONEncoder().encode(d.authors), as: UTF8.self)))
        }
        try db.write { db in
            for (f, v) in values {
                guard let v = v?.trimmingCharacters(in: .whitespacesAndNewlines), !v.isEmpty else { continue }
                try Self.putCandidate(db, f, id: f.isWork ? workId : editionId, source: source, value: v)
            }
        }
    }

    static func putCandidate(_ d: Database, _ f: Refinement.Field, id: Int64, source: String,
                             value: String, replace: Bool = true) throws {
        try d.execute(sql: """
            INSERT INTO field_candidates(subject, subject_id, field, source, value, at)
            VALUES(?,?,?,?,?,datetime('now'))
            ON CONFLICT(subject, subject_id, field, source) DO \(replace
                ? "UPDATE SET value = excluded.value, at = excluded.at" : "NOTHING")
            """, arguments: [f.subject, id, f.rawValue, source, value])
    }

    /// Candidatos que vem do proprio banco, sem rede: o que a loja (Humble)
    /// diz de cada copia — titulo e editora — e o valor visivel atual com a
    /// fonte que a proveniencia registrou (edicao manual entra como manual).
    func seedLocalCandidates(editionIds: [Int64]? = nil) throws {
        try db.write { d in
            let filter = editionIds.map { "WHERE e.id IN (\($0.map(String.init).joined(separator: ",")))" } ?? ""
            let rows = try Row.fetchAll(d, sql: """
                SELECT e.id AS eid, e.work_id AS wid, e.publisher, e.pub_date, e.pages, e.language,
                       w.title, w.subtitle, w.description,
                       (SELECT json_group_array(a.name) FROM (SELECT a.name FROM work_authors wa
                          JOIN authors a ON a.id = wa.author_id
                          WHERE wa.work_id = w.id AND wa.role = 'author' ORDER BY wa.position) a) AS authors
                FROM editions e JOIN works w ON w.id = e.work_id \(filter)
                """)
            for r in rows {
                let eid: Int64 = r["eid"], wid: Int64 = r["wid"]
                // a loja: titulo e editora de cada copia
                for it in try Row.fetchAll(d, sql: "SELECT remote_name, extras FROM items WHERE edition_id = ?",
                                           arguments: [eid]) {
                    // inteiro: separar no ":" cortava titulos como "Docker:
                    // Up & Running" (o ":" e do titulo) — medido em copia
                    let name: String = it["remote_name"]
                    try Self.putCandidate(d, .title, id: wid, source: "humble", value: name)
                    if let payee = Self.payeeInExtras(it["extras"]) {
                        try Self.putCandidate(d, .publisher, id: eid, source: "humble", value: payee)
                    }
                }
                // valor atual, com a fonte que gravou
                let current: [(Refinement.Field, Int64, String?)] = [
                    (.title, wid, r["title"]), (.subtitle, wid, r["subtitle"]),
                    (.description, wid, r["description"]),
                    (.authors, wid, (r["authors"] as String?).flatMap { $0 == "[]" ? nil : $0 }),
                    (.publisher, eid, r["publisher"]), (.year, eid, r["pub_date"]),
                    (.pages, eid, (r["pages"] as Int?).map(String.init)), (.language, eid, r["language"]),
                ]
                for (f, id, v) in current {
                    guard let v, !v.isEmpty else { continue }
                    let src = try String.fetchOne(d, sql: """
                        SELECT source FROM field_sources WHERE subject = ? AND subject_id = ? AND field = ?
                        """, arguments: [f.subject, id, f.rawValue]) ?? "desconhecida"
                    // valor que o proprio refinamento escolheu ja esta nos
                    // candidatos das fontes dele
                    if src.hasPrefix("refinado") { continue }
                    // manual: a edicao mais recente vale; o resto so semeia
                    try Self.putCandidate(d, f, id: id, source: src, value: v,
                                          replace: Refinement.weight(src) >= 100)
                }
            }
        }
    }

    // MARK: - refinamento

    /// Campos visiveis de uma edicao (e da obra dela) passam a ser o
    /// vencedor entre os candidatos. Devolve os campos alterados.
    @discardableResult
    public func refine(editionId: Int64) throws -> [String] {
        try db.write { d in
            guard let wid = try Int64.fetchOne(d, sql: "SELECT work_id FROM editions WHERE id = ?",
                                               arguments: [editionId]) else { return [] }
            var changed: [String] = []
            for f in Refinement.Field.allCases {
                let id = f.isWork ? wid : editionId
                let cands = try Row.fetchAll(d, sql: """
                    SELECT source, value FROM field_candidates
                    WHERE subject = ? AND subject_id = ? AND field = ? ORDER BY at
                    """, arguments: [f.subject, id, f.rawValue])
                    .map { Refinement.Candidate(source: $0["source"], value: $0["value"]) }
                guard let win = Refinement.choose(f, cands) else { continue }
                if try Self.applyRefined(d, f, id: id, value: win.value, sources: win.sources,
                                         shownBy: win.shownBy) {
                    changed.append(f.rawValue)
                }
            }
            return changed
        }
    }

    /// Grava o vencedor se difere do visivel. A proveniencia diz quais
    /// fontes concordaram ("refinado: amazon+google_books").
    static func applyRefined(_ d: Database, _ f: Refinement.Field, id: Int64,
                             value: String, sources: [String], shownBy: String = "") throws -> Bool {
        let src = sources.count == 1 && Refinement.weight(sources[0]) >= 100
            ? sources[0] : "refinado: " + sources.joined(separator: "+")
        // mesmo grupo (as fontes concordam que e a mesma coisa): o texto so
        // muda se vem de CATALOGO — a loja e o OpenLibrary nao reescrevem
        // diferenca cosmetica (CAIXA ALTA, "5/e", "- Fifth Edition")
        // ... e mais: so se a fonte do texto novo e MELHOR que a do atual (sem
        // trocar 432 por 422 paginas entre duas fontes boas que concordam)
        let curSrc = try String.fetchOne(d, sql: """
            SELECT source FROM field_sources WHERE subject = ? AND subject_id = ? AND field = ?
            """, arguments: [f.subject, id, f.rawValue]) ?? "desconhecida"
        // valor visivel digitado pelo usuario fica — mesmo se o candidato
        // "manual" ainda e o antigo (edicao feita durante o refineAll, entre
        // semear e refinar) ou se as fontes discordam dele
        if Refinement.weight(curSrc) >= 100 { return false }
        let canRewrite = Refinement.weight(shownBy) >= 100
            || (Refinement.isCatalog(shownBy) && (curSrc.hasPrefix("refinado")
                ? false : Refinement.displayRank(shownBy, f) < Refinement.displayRank(curSrc, f)))
        func update(_ table: String, _ col: String, _ v: DatabaseValueConvertible?,
                    same: (String) -> Bool) throws -> Bool {
            let cur = try String.fetchOne(d, sql: "SELECT \(col) FROM \(table) WHERE id = ?", arguments: [id])
            if let cur, same(cur) { return false }
            // paginas dentro da margem do grupo: as fontes concordam, numero
            // que ja esta fica (480 da editora nao vira 448 estimado do Kindle)
            if let cur, f == .pages, Refinement.same(f, cur, value) { return false }
            if let cur, !canRewrite, Refinement.same(f, cur, value) { return false }
            try setSource(d, src)
            try d.execute(sql: "UPDATE \(table) SET \(col) = ? WHERE id = ?", arguments: [v, id])
            return true
        }
        switch f {
        case .title: return try update("works", "title", value) { $0 == value }
        case .subtitle: return try update("works", "subtitle", value) { $0 == value }
        case .description: return try update("works", "description", value) { $0 == value }
        case .publisher: return try update("editions", "publisher", value) { $0 == value }
        case .language: return try update("editions", "language", value) { Refinement.languageKey($0) == Refinement.languageKey(value) }
        case .pages: return try update("editions", "pages", Int(value)) { $0 == value }
        case .year:
            // data atual mais precisa ("2021-03-15") do mesmo ano fica
            return try update("editions", "pub_date", value) { $0.prefix(4) == value.prefix(4) }
        case .authors:
            let names = Refinement.authorList(value)
            guard !names.isEmpty else { return false }
            let cur = try String.fetchAll(d, sql: """
                SELECT a.name FROM work_authors wa JOIN authors a ON a.id = wa.author_id
                WHERE wa.work_id = ? AND wa.role = 'author' ORDER BY wa.position
                """, arguments: [id])
            if cur.map(LibraryDatabase.normalizeTitle) == names.map(LibraryDatabase.normalizeTitle) { return false }
            // refinar nunca TIRA autor: a lista nova que e subconjunto da atual
            // (Amazon lista 2 de 3 autores) deixa a atual como esta
            let curKeys = Set(cur.map(LibraryDatabase.normalizeTitle))
            if !cur.isEmpty, Set(names.map(LibraryDatabase.normalizeTitle)).isSubset(of: curKeys) { return false }
            // lista mais completa (atual e subconjunto da nova) sempre entra
            let newKeys = Set(names.map(LibraryDatabase.normalizeTitle))
            let grows = !cur.isEmpty && curKeys.isSubset(of: newKeys) && newKeys.count > curKeys.count
            if !grows, !cur.isEmpty, !canRewrite,
               Refinement.same(.authors, String(decoding: try JSONEncoder().encode(cur), as: UTF8.self), value) {
                return false
            }
            try setSource(d, src)
            try d.execute(sql: "DELETE FROM work_authors WHERE work_id = ? AND role = 'author'", arguments: [id])
            for (i, n) in names.enumerated() {
                try d.execute(sql: "INSERT OR IGNORE INTO authors(name) VALUES(?)", arguments: [n])
                let aid = try Int64.fetchOne(d, sql: "SELECT id FROM authors WHERE name = ?", arguments: [n])!
                try d.execute(sql: """
                    INSERT INTO work_authors(work_id, author_id, role, position) VALUES(?,?,'author',?)
                    ON CONFLICT(work_id, author_id, role) DO UPDATE SET position = excluded.position
                    """, arguments: [id, aid, i])
            }
            return true
        }
    }

    /// Sem rede: semeia os candidatos locais e refina todas as edicoes.
    @discardableResult
    public func refineAll() throws -> Int {
        try seedLocalCandidates()
        let ids = try db.read { try Int64.fetchAll($0, sql: "SELECT id FROM editions") }
        var n = 0
        for id in ids where try !refine(editionId: id).isEmpty { n += 1 }
        if n > 0 { try rebuildFTS() }
        return n
    }

    // MARK: - corroboracao (rede)

    public typealias ISBNSource = @Sendable (String) async throws -> EditionDraft?

    /// Fontes por ISBN consultadas TODAS (nao a primeira que responde).
    public static let corroborationSources: [(name: String, fetch: ISBNSource)] = [
        ("google_books", { try await GoogleBooks.fetch(isbn: $0) }),
        ("openlibrary", { try await OpenLibrary.editionDraft(isbn: $0) }),
        ("amazon", { try await AmazonBooks.fetch(isbn: $0) }),
        ("brasilapi", { try await BrasilAPI.fetch(isbn: $0) }),
    ]

    /// Amazon espaca 15 s por chamada (senao captcha): 40 livros eram 10+ min
    /// parados nesta fase. Teto por rodada; o livro sem o voto da Amazon
    /// fica com as outras fontes (e volta em 7 dias se so uma respondeu).
    public static let corroborationBudget = ["amazon": 8]

    /// Ate `limit` edicoes com ISBN ainda nao corroboradas (ou ha 90+ dias):
    /// pergunta a todas as fontes, guarda o que cada uma disse e refina.
    @discardableResult
    public func corroborate(limit: Int = 40,
                            sources: [(name: String, fetch: ISBNSource)] = corroborationSources,
                            budget: [String: Int] = corroborationBudget,
                            progress: (@Sendable (String) -> Void)? = nil) async throws -> Int {
        var left = budget
        let rows: [(Int64, Int64, String)] = try await db.read { d in
            try Row.fetchAll(d, sql: """
                SELECT e.id, e.work_id, COALESCE(NULLIF(e.isbn13,''), NULLIF(e.isbn10,'')) AS isbn
                FROM editions e
                WHERE COALESCE(NULLIF(e.isbn13,''), NULLIF(e.isbn10,'')) IS NOT NULL
                  AND \(Self.dueSQL(subject: "edition", id: "e.id", step: .corroborate))
                ORDER BY e.id LIMIT ?
                """, arguments: [limit]).map { ($0["id"], $0["work_id"], $0["isbn"]) }
        }
        var done = 0
        for (n, (eid, wid, isbn)) in rows.enumerated() {
            if Task.isCancelled { break }
            progress?("Conferindo em várias fontes… \(n + 1)/\(rows.count)")
            let i13 = LibraryDatabase.normalizeISBN(isbn).flatMap {
                $0.count == 13 ? $0 : LibraryDatabase.isbn13Of10($0) } ?? isbn
            var answered = 0
            for s in sources {
                if let b = left[s.name] {
                    guard b > 0 else { continue } // teto da rodada: nao conta
                    left[s.name] = b - 1
                }
                do {
                    guard let draft = try await s.fetch(i13) else { answered += 1; continue }
                    answered += 1
                    // fonte que devolveu OUTRO ISBN nao fala deste livro
                    guard draft.matches(i13) else { continue }
                    try await db.write { try Self.addDraftISBNs($0, editionId: eid, draft) }
                    try recordCandidates(editionId: eid, workId: wid, from: draft,
                                         source: draft.source.isEmpty ? s.name : draft.source)
                } catch {
                    continue // barrada/fora do ar: as outras seguem
                }
            }
            // ninguem respondeu (offline): nao marca — tenta na proxima
            guard answered > 0 else { continue }
            try seedLocalCandidates(editionIds: [eid])
            try refine(editionId: eid)
            // so uma fonte respondeu (as outras barradas/fora do ar): volta
            // em 7 dias, nao em 90 — senao o livro fica "conferido" so pelo OL
            let wait = answered >= 2 || answered == sources.count ? "+90 days" : "+7 days"
            try await db.write { d in
                try d.execute(sql: """
                    INSERT INTO lookups(subject, subject_id, step, attempts, last_at, next_at)
                    VALUES('edition', ?, ?, 1, datetime('now'), datetime('now', ?))
                    ON CONFLICT(subject, subject_id, step) DO UPDATE SET
                        last_at = excluded.last_at, next_at = excluded.next_at
                    """, arguments: [eid, LookupStep.corroborate.rawValue, wait])
            }
            done += 1
        }
        if done > 0 { try rebuildFTS() }
        return done
    }
}
