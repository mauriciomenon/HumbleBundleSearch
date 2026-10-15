import Foundation
import GRDB

/// Título raspado de uma página de bundle.
public struct BundleEntry: Sendable, Equatable {
    public var title: String
    public var publisher: String?
    /// chave do item na Humble — igual ao machine_name do que comprei e
    /// traz a edição que o título omite ("…cookbook3e")
    public var machineName: String?
    public init(title: String, publisher: String? = nil, machineName: String? = nil) {
        self.title = title
        self.publisher = publisher
        self.machineName = machineName
    }
}

/// Uma linha do relatório "devo comprar este bundle?".
public struct BundleReportRow: Sendable, Identifiable {
    /// machine_name quando há — dois livros de mesmo título (edições
    /// diferentes no mesmo bundle) com id = título faziam o ForEach
    /// do SwiftUI descartar uma linha: livro sumia do relatório
    public var id: String { machineName ?? title }
    public var title: String
    public var publisher: String?
    public var machineName: String?
    /// itens comprados que casaram com este título (contando repetidos,
    /// de qualquer edição)
    public var ownedCopies: Int
    /// desses, quantos são da MESMA edição do bundle — "×N" do status
    public var sameEditionCopies = 0
    /// melhor match fuzzy em outra obra (título, score) — só quando não tenho
    public var similarTitle: String?
    /// nenhum item comprado tem exatamente este título — só a base casou
    public var editionMismatch = false
    /// "anterior" = minha edição e mais antiga que a do bundle;
    /// "posterior" = mais nova; nil = direção indeterminada
    public var editionDirection: String?
    /// obras com tokens de assunto em comum (não exatas, não fuzzy)
    public var relatedTitles: [String]
    /// o que eu tenho, pelo nome da compra — "Zero Trust Networks 1ed"
    /// diz qual edição, o título canônico da obra não
    public var owned: [OwnedCopy] = []
    /// edição do livro no bundle (título ou machine_name); nil = não sei
    public var edition: Int?
}

/// Uma cópia que já possuo: nome como comprei, ano da edição, obra.
public struct OwnedCopy: Sendable, Hashable {
    public var name: String
    /// ano da edição enriquecida; nil = item ainda sem edição
    public var year: String?
    /// obra pra "abrir"; nil = item ainda sem edição
    public var workId: Int64?
    /// número da edição pelo nome/machine_name do item; nil = sem marca
    public var edition: Int? = nil
    /// "3ª ed." quando o nome NÃO diz a edição (só o machine_name diz) —
    /// "Handbook, 2nd Edition · 2ª ed." seria eco
    public var editionHint: String? { Self.hint(name, edition) }

    static func hint(_ name: String, _ ed: Int?) -> String? {
        guard let ed, LibraryDatabase.editionOrdinal(name) == nil else { return nil }
        return "\(ed)ª ed."
    }
}

extension BundleReportRow {
    /// edição do livro do bundle quando o título não diz — ver OwnedCopy
    public var editionHint: String? {
        // 1ª implícita não vale rótulo; só edição que o título esconde
        (edition ?? 1) > 1 ? OwnedCopy.hint(title, edition) : nil
    }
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
        let (data, _) = try await RateGate.shared.data(for: req)
        guard let html = String(data: data, encoding: .utf8)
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
        // JSON da Humble é a fonte de verdade quando existe; o JSON-LD
        // repete os mesmos livros sem machine_name e duplicaria a lista
        let humble = humbleEntries(html: html)
        var out = humble.isEmpty ? ldJsonEntries(html: html) : humble
        if out.isEmpty, let t = metaContent(html: html, property: "og:title") {
            let title = htmlUnescape(t)
            // og:title de pagina nova e o NOME DO BUNDLE, nao um livro —
            // reportar 1 "titulo" inventado e pior que dizer que falhou
            if !isBundleName(title) { out = [BundleEntry(title: title)] }
        }
        // dedup + filtro de lixo (caridade/nav). Chave = título + edição:
        // mesmo livro repetido (ebook/áudio) colapsa, mas duas edições de
        // mesmo título ("Python Cookbook" 2e e 3e, a edição só no
        // machine_name) não — antes uma sumia da lista
        var seen = Set<String>()
        return out.filter {
            let ed = LibraryDatabase.edition(name: $0.title, machine: $0.machineName) ?? 1
            return !isJunk($0.title)
                && seen.insert(LibraryDatabase.normalizeTitle($0.title) + "#\(ed)").inserted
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
            for (key, v) in tiers {
                guard let t = v as? [String: Any],
                      let name = t["human_name"] as? String else { continue }
                let pub = (t["publishers"] as? [[String: Any]])?
                    .first?["publisher-name"] as? String
                out.append(BundleEntry(title: name, publisher: pub,
                                       machineName: (t["machine_name"] as? String) ?? key))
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
        // "Zero Trust Networks 1ed" / "Python Cookbook, 3E" — sufixo
        // curto que a Humble usa nos nomes de item
        if let m = s.range(of: #"\b(\d+)\s*e(d|dition)?\.?\s*$"#,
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

    /// Edição embutida no machine_name da Humble — o human_name muitas
    /// vezes omite: "Modern C++ Programming Cookbook" é
    /// `moderncplusplusprogrammingcookbook3e`, "Learn LLVM 17" é
    /// `learnllvm17secondedition`.
    static func editionInMachine(_ machine: String) -> Int? {
        let m = machine.lowercased().replacingOccurrences(
            of: #"_(ebook|book|audiobook|video|bundle)$"#, with: "",
            options: .regularExpression)
        // (?<!\d): "office365e" não é 65ª edição — número inteiro só
        if let r = m.range(of: #"(?<!\d)\d{1,2}(e|ed|edition|(st|nd|rd|th)edition)$"#,
                           options: .regularExpression),
           let d = m[r].range(of: #"\d+"#, options: .regularExpression) {
            return Int(m[d])
        }
        let words = ["first": 1, "second": 2, "third": 3, "fourth": 4,
                     "fifth": 5, "sixth": 6, "seventh": 7, "eighth": 8,
                     "ninth": 9, "tenth": 10]
        return words.first { m.hasSuffix($0.key + "edition") }?.value
    }

    /// O ano gravado é da edição que comprei? A busca por título acha a
    /// OBRA e grava o ano da 1ª — num item de 2ª+ edição ele só vale se
    /// a obra declara o mesmo número, ou se o ISBN é o da URL da editora
    /// (edição específica). Senão "Python Cookbook, 3E · 2002" (a 3ª é 2013).
    static func yearIsTrusted(edition: Int?, workTitle: String?,
                              isbns: [String?], extras: String?) -> Bool {
        guard let edition, edition >= 2 else { return true }
        return workTitle.flatMap(editionOrdinal) == edition
            || isURLISBN(isbns, extras: extras)
    }

    /// Edição de um título: ordinal no nome, senão o do machine_name.
    static func edition(name: String, machine: String?) -> Int? {
        editionOrdinal(name) ?? machine.flatMap(editionInMachine)
    }

    /// Cruza títulos raspados com a biblioteca: tenho? parecido? assunto?
    public func bundleReport(_ entries: [BundleEntry]) throws -> [BundleReportRow] {
        // Casa pelo que COMPREI: nome do item e machine_name. O título
        // da obra vem do enriquecimento, que erra — junta "X 1ed" com
        // "X, 2nd Edition", e já ligou um livro de C++ à obra de C#.
        // Ele só serve de última pista pro número da edição.
        struct Mine {
            let copy: OwnedCopy
            let machine: String
            let workTitle: String?
            let nameNorms: Set<String>   // variantes do nome do item
        }
        let variants = { (s: String) in
            Set(Self.searchVariants(s).map(Self.normalizeTitle))
        }
        // variantes pré-calculadas UMA vez — searchVariants é regex em
        // loop; por entrada × item eram ~100k chamadas
        let mine: [Mine] = try db.read { d in
            try Row.fetchAll(d, sql: """
                SELECT i.remote_name AS name, i.machine_name AS machine,
                       i.extras AS extras, e.work_id AS wid, e.pub_date AS dt,
                       e.isbn13 AS isbn, w.title AS wtitle,
                       (SELECT GROUP_CONCAT(x.isbn13, char(31)) FROM edition_isbns x
                          WHERE x.edition_id = e.id) AS more
                FROM items i
                LEFT JOIN editions e ON e.id = i.edition_id
                LEFT JOIN works w ON w.id = e.work_id
                """)
        }.map { r in
            let name: String = r["name"]
            let machine: String = r["machine"]
            let ed = Self.edition(name: name, machine: machine)
            let raw = (r["dt"] as String?).map { String($0.prefix(4)) }
                .flatMap { $0.first?.isNumber == true ? $0 : nil }
            let year = Self.yearIsTrusted(edition: ed, workTitle: r["wtitle"],
                                          isbns: [r["isbn"]] + ((r["more"] as String?)?
                                              .split(separator: "\u{1F}").map { String($0) } ?? []),
                                          extras: r["extras"])
                ? raw : nil
            return Mine(copy: OwnedCopy(name: name, year: year, workId: r["wid"],
                                        edition: ed),
                        machine: machine, workTitle: r["wtitle"],
                        nameNorms: variants(name))
        }
        let allTitles = try db.read { d in
            try String.fetchAll(d, sql: "SELECT title FROM works")
        } + mine.filter { $0.copy.workId == nil }.map(\.copy.name)

        return entries.map { e in
            // variantes sem sufixo de edição — "Handbook, 2nd Edition" casa
            // com "Handbook 1ed" que já tenho
            let norms = variants(e.title)
            let machine = e.machineName.flatMap { $0.isEmpty ? nil : $0 }
            // edição do bundle: título ou machine_name; item da Humble sem
            // marca nenhuma é 1ª. Título colado sem machine = desconhecida
            let bundleEd = Self.edition(name: e.title, machine: machine)
                ?? (machine != nil ? 1 : nil)
            var row = BundleReportRow(title: e.title, publisher: e.publisher,
                                      machineName: machine,
                                      ownedCopies: 0, similarTitle: nil,
                                      relatedTitles: [])
            row.edition = bundleEd
            // machine_name igual = mesmo produto mesmo com título mudado
            // ("Rust for C++ Developer" no pedido, "…Developers" na página)
            let hits = mine.filter {
                (machine != nil && $0.machine == machine)
                    || !norms.isDisjoint(with: $0.nameNorms)
            }
            row.ownedCopies = hits.count
            // lista sem repetir: 4 cópias do mesmo livro = 1 linha
            var seen = Set<OwnedCopy>()
            row.owned = hits.map(\.copy).filter { seen.insert($0).inserted }
            // UMA definição de "minha edição", usada no teste de igualdade
            // E na direção — antes a direção também olhava o título da
            // obra e as duas discordavam ("diferente" sem direção)
            let mineEd = { (h: Mine) in h.copy.edition ?? 1 }
            let same = hits.filter { h in
                if machine != nil && h.machine == machine { return true }
                // mesma base + mesma edição + mesmo ano no título
                return (bundleEd == nil || bundleEd == mineEd(h))
                    && Self.yearInTitle(e.title) == Self.yearInTitle(h.copy.name)
            }
            row.sameEditionCopies = same.count
            row.editionMismatch = !hits.isEmpty && same.isEmpty
            if row.editionMismatch {
                // direção: ano no título do bundle vs. ano no título da
                // minha cópia; senão número da edição (mesma régua acima)
                let myYears = hits.compactMap {
                    Self.yearInTitle($0.copy.name) ?? $0.copy.year.flatMap(Int.init)
                }
                if let by = Self.yearInTitle(e.title), let my = myYears.max() {
                    row.editionDirection = my < by ? "anterior"
                        : (my > by ? "posterior" : nil)
                } else if let bo = bundleEd {
                    let mo = hits.map(mineEd).max() ?? 1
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
