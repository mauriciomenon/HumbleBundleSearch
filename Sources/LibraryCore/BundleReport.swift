import Foundation
import GRDB

/// Título raspado de uma página de bundle.
public struct BundleEntry: Sendable, Equatable {
    public var title: String
    public var publisher: String?
    public init(title: String, publisher: String? = nil) {
        self.title = title
        self.publisher = publisher
    }
}

/// Uma linha do relatório "devo comprar este bundle?".
public struct BundleReportRow: Sendable, Identifiable {
    public var id: String { title }
    public var title: String
    public var publisher: String?
    /// cópias que já possuo desta obra (match exato por título normalizado)
    public var ownedCopies: Int
    /// datas de publicação das edições que possuo — vazio = não tenho
    public var myPubDates: [String]
    /// melhor match fuzzy em outra obra (título, score) — só quando não tenho
    public var similarTitle: String?
    /// match só via título-base (sem sufixo de edição) — tenho a obra, edição difere
    public var editionMismatch = false
    /// "anterior" = minha edição e mais antiga que a do bundle;
    /// "posterior" = mais nova; nil = direção indeterminada
    public var editionDirection: String?
    /// obras com tokens de assunto em comum (não exatas, não fuzzy)
    public var relatedTitles: [String]
    /// ids das obras que já possuo — navegação "abrir minha cópia"
    /// Obras ja possuidas que casaram com este titulo — pra "Abrir minha copia".
    public var ownedWorkIds: [Int64] = []
    /// (ano, workId) das edições que possuo — vira "Abrir: 2012  2020" na UI
    public var ownedEditions: [(year: String, workId: Int64)] = []
}

/// Resultado da pagina de bundle — distingue "sem itens porque e pagina
/// nova em React" (vale renderizar) de "bundle encerrado" (sem grid).
public struct BundlePage {
    public let entries: [BundleEntry]
    /// Bundle encerrado — o site substitui o grid por "bundle is over".
    public let ended: Bool
    /// "Aug 31, 2026 – Oct 5, 2026" quando a pagina informa o periodo.
    public let liveRange: String?
}

/// Extrai títulos de páginas de bundle/loja.
public enum BundleScraper {
    /// Baixa a página, extrai títulos e detecta bundle encerrado.
    public static func fetch(_ url: URL) async throws -> BundlePage {
        var req = URLRequest(url: url)
        req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X) AppleWebKit/605.1.15 "
                     + "(KHTML, like Gecko) Version/18.0 Safari/605.1.15",
                     forHTTPHeaderField: "User-Agent")
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard (resp as? HTTPURLResponse)?.statusCode == 200,
              let html = String(data: data, encoding: .utf8)
        else { throw ImportError.invalidExport }
        return BundlePage(entries: parse(html: html),
                          ended: isEndedPage(html: html),
                          liveRange: liveRange(html: html))
    }

    /// Pagina de bundle encerrado — "The bundle you're looking for is
    /// over" + bloco overpage, sem grid de itens.
    public static func isEndedPage(html: String) -> Bool {
        // "overpage" solto basta em pagina viva que cite a classe —
        // exige a frase ou a tag do bloco
        html.contains("looking for is over")
            || html.contains("class=\"overpage")
            || html.contains("class='overpage")
    }

    /// "was live from <strong>A</strong> to <strong>B</strong>" → "A – B".
    static func liveRange(html: String) -> String? {
        guard let re = try? NSRegularExpression(pattern:
                #"was live from\s*<strong>([^<]+)</strong>\s*to\s*<strong>([^<]+)</strong>"#),
              let m = re.firstMatch(in: html, range: NSRange(
                  html.startIndex..., in: html)),
              let a = Range(m.range(at: 1), in: html),
              let b = Range(m.range(at: 2), in: html)
        else { return nil }
        return htmlUnescape(String(html[a])) + " – "
             + htmlUnescape(String(html[b]))
    }

    /// Extrai títulos do HTML. Ordem: JSON do Humble → JSON-LD → og:title.
    /// ponytail: cada loja nova com markup próprio (Fanatical tiles, Casa do
    /// Código) cairia no fallback — enquanto isso a UI aceita colar títulos.
    public static func parse(html: String) -> [BundleEntry] {
        var out = humbleEntries(html: html) + ldJsonEntries(html: html)
        if out.isEmpty, let t = metaContent(html: html, property: "og:title") {
            let title = htmlUnescape(t)
            // og:title de pagina nova e o NOME DO BUNDLE, nao um livro —
            // reportar 1 "titulo" inventado e pior que dizer que falhou
            if !isBundleName(title) { out = [BundleEntry(title: title)] }
        }
        // dedup por título normalizado + filtro de lixo (caridade/nav)
        var seen = Set<String>()
        return out.filter {
            !isJunk($0.title)
                && seen.insert(LibraryDatabase.normalizeTitle($0.title)).inserted
        }
    }

    /// og:title tipo "Humble Tech Book Bundle: X" — nome do bundle,
    /// nao de um livro.
    public static func isBundleName(_ s: String) -> Bool {
        let n = LibraryDatabase.normalizeTitle(s)
        return n.contains("bundle") || n.contains("humble")
    }

    /// Caridades e ruido de navegacao que entram como "item" do bundle
    /// (tier_item_data inclui a entidade beneficiada) — nao sao livros.
    private static let junkNeedles = [
        "codeforamerica", "feedingamerica", "americanredcross",
        "childsplay", "wikimedia", "gamesaid", "charitywater",
        "makeawish", "directrelief", "specialeffect", "roomtoread",
        "bookaid", "worldreader", "united24", "girlswrite", "razom",
        "savethechildren", "doctorswithoutborders", "medecinssansfrontieres",
        "internationalrescue", "soschildren", "globalgiving", "careorg",
        "foodbank", "girlswhocode", "electronicfrontier", "civilliberties",
        "stopaapi", "unicef", "unhcr", "worldcentralkitchen",
    ]

    /// True se o "titulo" e caridade/ruido conhecido ou curto demais
    /// pra ser livro — usado no parse e na saida do render JS.
    public static func isJunk(_ title: String) -> Bool {
        let n = LibraryDatabase.normalizeTitle(title)
        // <4: "dune"/"emma" sao titulos reais; o corte existe so pra
        // fragmentos de UI ("a", "xp") que nao sao livro
        if n.count < 4 { return true }
        return junkNeedles.contains { n.contains($0) }
    }

    // MARK: extratores

    /// Humble embute `tier_item_data` num <script type="application/json">
    /// (id varia: webpack-bundle-page-data/-json). Varre todos os scripts JSON
    /// e desce recursivamente até achar a chave — resiste a mudança de id.
    static func humbleEntries(html: String) -> [BundleEntry] {
        var out: [BundleEntry] = []
        for body in scriptBodies(html: html, attr: "type", value: "application/json") {
            guard body.contains("\"tier_item_data\""),
                  let data = body.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data)
            else { continue }
            findTierItems(obj, into: &out)
        }
        return out
    }

    private static func findTierItems(_ node: Any, into out: inout [BundleEntry]) {
        // tier_item_data pode estar aninhado dentro de arrays tambem
        if let arr = node as? [Any] {
            for v in arr { findTierItems(v, into: &out) }
            return
        }
        guard let d = node as? [String: Any] else { return }
        if let tiers = d["tier_item_data"] as? [String: Any] {
            for (_, v) in tiers {
                guard let t = v as? [String: Any],
                      let name = t["human_name"] as? String else { continue }
                let pub = (t["publishers"] as? [[String: Any]])?
                    .first?["publisher-name"] as? String
                out.append(BundleEntry(title: name, publisher: pub))
            }
            return
        }
        for v in d.values { findTierItems(v, into: &out) }
    }

    /// JSON-LD genérico: pega `name` de nós Book/Product/ItemList.
    static func ldJsonEntries(html: String) -> [BundleEntry] {
        var out: [BundleEntry] = []
        for body in scriptBodies(html: html, attr: "type", value: "application/ld+json") {
            guard let data = body.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) else { continue }
            collectNames(obj, into: &out)
        }
        return out
    }

    private static func collectNames(_ node: Any, into out: inout [BundleEntry]) {
        if let arr = node as? [Any] {
            arr.forEach { collectNames($0, into: &out) }
        } else if let d = node as? [String: Any] {
            let type = (d["@type"] as? String) ?? ((d["@type"] as? [String])?.first ?? "")
            if ["Book", "Product"].contains(type), let name = d["name"] as? String {
                let pub = (d["publisher"] as? [String: Any])?["name"] as? String
                    ?? d["publisher"] as? String
                out.append(BundleEntry(title: name, publisher: pub))
            }
            for key in ["itemListElement", "containsProduct", "hasPart", "@graph"] {
                if let sub = d[key] { collectNames(sub, into: &out) }
            }
        }
    }

    static func metaContent(html: String, property: String) -> String? {
        for re in [
            #"<meta[^>]+property=["']\#(property)["'][^>]+content=["']([^"']*)"#,
            #"<meta[^>]+content=["']([^"']*)["'][^>]+property=["']\#(property)["']"#,
        ] {
            if let m = try? NSRegularExpression(pattern: re, options: .caseInsensitive)
                .firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
               let r = Range(m.range(at: 1), in: html) {
                return String(html[r])
            }
        }
        return nil
    }

    static func scriptBodies(html: String, attr: String, value: String) -> [String] {
        let re = try? NSRegularExpression(
            pattern: #"<script[^>]+\#(attr)=["']\#(value)["'][^>]*>(.*?)</script>"#,
            options: [.caseInsensitive, .dotMatchesLineSeparators])
        return re?.matches(in: html, range: NSRange(html.startIndex..., in: html))
            .compactMap { Range($0.range(at: 1), in: html).map { String(html[$0]) } } ?? []
    }

    /// &amp; por ULTIMO — decodificar ele primeiro transformava
    /// "&amp;quot;" (literal) em '"' (double-decode)
    static func htmlUnescape(_ s: String) -> String {
        s.replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&amp;", with: "&")
    }
}

extension LibraryDatabase {
    /// Palavras genéricas de títulos de livro/técnica — carregam zero
    /// sinal de assunto ("data", "applications", "guide", "edition"...).
    /// Sem elas, "Designing Data-Intensive Applications" casava com
    /// qualquer "Building Applications with X".
    static let genericTitleWords: Set<String> = [
        "the", "and", "for", "with", "your", "you", "how", "use", "using",
        "guide", "book", "books", "edition", "ed", "vol", "volume",
        "introduction", "introducing", "complete", "practical", "hands",
        "data", "application", "applications", "designing", "building",
        "learning", "learn", "mastering", "beginning", "beginner",
        "advanced", "professional", "essential", "fundamentals",
        "programming", "development", "developers", "projects",
        "getting", "started", "step", "made", "easy", "new",
        "system", "systems", "approach", "tools", "techniques",
        "patterns", "modern", "real", "world", "definitive", "cookbook",
        "handbook", "manual", "reference", "first", "second", "third",
    ]

    /// Tokens de assunto: palavras normalizadas com ≥3 letras, sem as
    /// genéricas (senão títulos não relacionados casam por ruído).
    static func subjectTokens(_ s: String) -> Set<String> {
        Set(s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
            .split { !$0.isLetter && !$0.isNumber }
            .map(String.init)
            .filter { $0.count >= 3 && !genericTitleWords.contains($0) })
    }

    /// Primeiro ano 19xx/20xx do título ("… (2024)", "… 2024 Edition").
    /// So conta entre parenteses ou no fim — um ano no meio do titulo
    /// ("2001: A Space Odyssey", "1984") nao e ano de edicao.
    static func yearInTitle(_ s: String) -> Int? {
        let re = #"\((19|20)\d{2}\)|(19|20)\d{2}\s*$"#
        guard let r = s.range(of: re, options: .regularExpression)
        else { return nil }
        return Int(s[r].filter(\.isNumber))
    }

    /// Número da edição no título: "…, 2nd Edition", "Fourth Edition",
    /// "3rd ed." — pra comparar com a edição que já possuo.
    static func editionOrdinal(_ s: String) -> Int? {
        // ordinal só conta no fim do título ou colado a "edition" —
        // "3rd party…, 2nd Edition" pegava o primeiro numero que achava
        if let m = s.range(
            of: #"(\d+)(st|nd|rd|th)\s*(edition|ed\.?)?\s*\)?\s*$"#,
            options: [.regularExpression, .caseInsensitive]),
           let digits = s[m].range(of: #"\d+"#, options: .regularExpression) {
            return Int(s[digits])
        }
        if let m = s.range(
            of: #"(\d+)(st|nd|rd|th)\s+edition"#,
            options: [.regularExpression, .caseInsensitive]),
           let digits = s[m].range(of: #"\d+"#, options: .regularExpression) {
            return Int(s[digits])
        }
        // "Second Editorial"/"First Education" — \b exige fim de palavra
        let words = ["first": 1, "second": 2, "third": 3, "fourth": 4,
                     "fifth": 5, "sixth": 6, "seventh": 7, "eighth": 8,
                     "ninth": 9, "tenth": 10]
        if let m = s.range(
            of: #"(first|second|third|fourth|fifth|sixth|seventh|eighth|ninth|tenth)\s+(edition|ed)\b"#,
            options: [.regularExpression, .caseInsensitive]),
           let w = words.first(where: { s[m].lowercased().hasPrefix($0.key) }) {
            return w.value
        }
        return nil
    }

    /// Cruza títulos raspados com a biblioteca: tenho? parecido? assunto?
    public func bundleReport(_ entries: [BundleEntry]) throws -> [BundleReportRow] {
        let workRows = try db.read { d in
            try Row.fetchAll(d, sql: "SELECT id, title FROM works")
        }
        // items ainda sem edição (não aparecem via works)
        let orphanNames = try db.read { d in
            try String.fetchAll(d, sql: "SELECT remote_name FROM items WHERE edition_id IS NULL")
        }
        // work_id → (copias, datas) em UMA passada — antes eram 2 reads
        // por obra por entrada: 20 títulos × ~700 obras ≈ 28k queries
        var copiesOf: [Int64: Int] = [:]
        var datesOf: [Int64: [String]] = [:]
        try db.read { d in
            for r in try Row.fetchAll(d, sql: """
                SELECT e.work_id AS wid, COUNT(*) AS n
                FROM items i JOIN editions e ON e.id=i.edition_id
                GROUP BY e.work_id
                """) {
                copiesOf[r["wid"] as Int64] = r["n"] as Int
            }
            for r in try Row.fetchAll(d, sql: """
                SELECT work_id AS wid, pub_date
                FROM editions WHERE pub_date IS NOT NULL
                ORDER BY work_id, pub_date -- agrupa por obra: dedup por last
                """) {
                let wid: Int64 = r["wid"]
                let dt: String = r["pub_date"]
                if datesOf[wid]?.last != dt {
                    datesOf[wid, default: []].append(dt)
                }
            }
        }

        let allTitles = workRows.compactMap { $0["title"] as String? } + orphanNames
        return entries.map { e in
            let exact = Self.normalizeTitle(e.title)
            // variantes sem sufixo de edição — "Handbook, 2nd Edition" casa
            // com a obra "Handbook" que já tenho numa edição anterior
            let norms = Set(Self.searchVariants(e.title).map(Self.normalizeTitle))
            var row = BundleReportRow(title: e.title, publisher: e.publisher,
                                      ownedCopies: 0, myPubDates: [],
                                      similarTitle: nil, relatedTitles: [])
            var exactHit = false
            var matchedWorkTitle: String?

            for w in workRows {
                let wtitle = w["title"] as String? ?? ""
                // obra também casa pela base — "X, 2nd Ed." minha
                // vs "X, 3rd Ed." do bundle é edição diferente
                let wnorms = Set(Self.searchVariants(wtitle)
                    .map(Self.normalizeTitle))
                guard !norms.isDisjoint(with: wnorms) else { continue }
                exactHit = exactHit || wnorms.contains(exact)
                matchedWorkTitle = matchedWorkTitle ?? wtitle
                let wid: Int64 = w["id"]
                row.ownedCopies += copiesOf[wid] ?? 0
                row.myPubDates += datesOf[wid] ?? []
                row.ownedWorkIds.append(wid)
            }
            // pares (ano, workId) pros links "Abrir: ANO" — um por ano
            var seenYears = Set<String>()
            for wid in row.ownedWorkIds {
                for dt in datesOf[wid] ?? [] {
                    let y = String(dt.prefix(4))
                    guard y.first?.isNumber == true,
                          seenYears.insert(y).inserted else { continue }
                    row.ownedEditions.append((year: y, workId: wid))
                }
            }
            // itens sem work ainda (não enriquecidos), mesmo nome
            for o in orphanNames {
                let onorms = Set(Self.searchVariants(o)
                    .map(Self.normalizeTitle))
                guard !norms.isDisjoint(with: onorms) else { continue }
                exactHit = exactHit || onorms.contains(exact)
                row.ownedCopies += 1
            }
            // duas obras diferentes podem ter o mesmo ano → dedup em ordem
            var seenDates = Set<String>()
            row.myPubDates = row.myPubDates.filter { seenDates.insert($0).inserted }
            row.editionMismatch = row.ownedCopies > 0 && !exactHit
            if row.editionMismatch {
                // direção: ano no título do bundle vs. meu ano mais novo;
                // senão ordinal "2nd/3rd/…" dos dois lados
                if let by = Self.yearInTitle(e.title),
                   let my = row.myPubDates
                       .compactMap({ Int($0.prefix(4)) }).max() {
                    row.editionDirection = my < by ? "anterior"
                        : (my > by ? "posterior" : nil)
                } else if let bo = Self.editionOrdinal(e.title),
                          let mo = matchedWorkTitle
                              .flatMap(Self.editionOrdinal) {
                    row.editionDirection = mo < bo ? "anterior"
                        : (mo > bo ? "posterior" : nil)
                }
            }

            if row.ownedCopies == 0 {
                // fuzzy best-match COM limiar — sem teto, o "melhor"
                // score marcava PARECIDO até em título sem relação
                // nenhuma (todo NÃO-tenho ganhava um parente inventado)
                let best = allTitles
                    .compactMap { t in Fuzzy.score(e.title, in: t).map { (t, $0) } }
                    .min { $0.1 < $1.1 }
                let cap = max(6, Self.normalizeTitle(e.title).count)
                row.similarTitle = (best?.1 ?? .max) <= cap ? best?.0 : nil
                // assunto: ≥2 tokens em comum
                let toks = Self.subjectTokens(e.title)
                if toks.count >= 2 {
                    row.relatedTitles = allTitles.filter {
                        Self.subjectTokens($0).intersection(toks).count >= 2
                    }
                }
            }
            return row
        }
    }
}
