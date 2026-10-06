import Foundation
import GRDB

/// Dados bibliográficos vindos de uma fonte externa (Google Books, OpenLibrary…).
public struct EditionDraft: Sendable {
    public var title: String?
    public var subtitle: String?
    public var authors: [String] = []
    public var publisher: String?
    public var pubDate: String?
    public var isbn10: String?
    public var isbn13: String?
    public var pages: Int?
    public var place: String?
    public var language: String?
    public var description: String?
    public var categories: [String] = []
    public var sourceId: String?
    public var cover: String?
    public var toc: [String] = []
    public init() {}
}

public struct EnrichResult: Sendable {
    public var checked = 0
    public var matched = 0
    public var failed = 0
}

/// Linha para exibição no detalhe: edition + work + autores concatenados.
public struct EditionInfo: Decodable, FetchableRecord, Sendable {
    public static let databaseColumnDecodingStrategy = DatabaseColumnDecodingStrategy.convertFromSnakeCase
    public var id: Int64?
    public var workId: Int64?
    public var workTitle: String?
    public var subtitle: String?
    public var authors: String?
    public var publisher: String?
    public var pubDate: String?
    public var isbn10: String?
    public var isbn13: String?
    public var pages: Int?
    public var place: String?
    public var kind: String?
    public var language: String?
    public var description: String?
    public var extras: String?

    private var extrasDict: [String: Any]? {
        extras.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) }
            as? [String: Any]
    }
    public var coverURL: URL? {
        (extrasDict?["cover"] as? String).flatMap(URL.init(string:))
    }
    /// Edição mínima criada do payload da loja — pendente de enrich.
    public var isSkeleton: Bool {
        (extrasDict?["skeleton"] as? Int) == 1
    }
    /// Sumário (table of contents) — populado pelo OpenLibrary.
    public var toc: [String] {
        (extrasDict?["toc"] as? [Any])?.compactMap {
            ($0 as? [String: Any])?["title"] as? String ?? $0 as? String
        } ?? []
    }
    /// Assuntos/categorias declarados pela fonte (Google Books).
    public var categories: [String] {
        (extrasDict?["categories"] as? [String]) ?? []
    }
    /// Link da fonte externa (volume do Google Books) pra conferir de onde
    /// veio o metadado.
    public var sourceURL: URL? {
        guard let sid = extrasDict?["source_id"] as? String, !sid.isEmpty
        else { return nil }
        return URL(string: "https://books.google.com/books?id=\(sid)")
    }
    public var series: String?
}

public enum GoogleBooks {
    private struct Response: Decodable {
        var items: [Entry]?
        struct Entry: Decodable {
            var id: String?
            var volumeInfo: Volume?
            struct Volume: Decodable {
                var title: String?
                var subtitle: String?
                var authors: [String]?
                var publisher: String?
                var publishedDate: String?
                var pageCount: Int?
                var language: String?
                var description: String?
                var categories: [String]?
                var industryIdentifiers: [Iden]?
                var imageLinks: Images?
                struct Iden: Decodable { var type: String?; var identifier: String? }
                struct Images: Decodable { var thumbnail: String?; var smallThumbnail: String? }
            }
        }
    }

    /// Primeiro volume cujo título casa com o do item — ver `titleMatches`.
    public static func fetch(title: String) async throws -> EditionDraft? {
        try await fetchQuery("intitle:\(title)") { v in
            LibraryDatabase.titleMatches(title, v.title ?? "")
        }
    }

    /// ISBN indexado no GB cobre o que o OL ainda não catalogou (Packt novos).
    /// O `q=isbn:` do GB é fuzzy — pode devolver livro com ISBN DIFERENTE
    /// (Wiley pq=1119866162 → "Data Sanitization" 9781119866176). Só aceita
    /// volume que liste o ISBN buscado nos identificadores.
    public static func fetch(isbn: String) async throws -> EditionDraft? {
        try await fetchQuery("isbn:\(isbn)") { v in
            (v.industryIdentifiers ?? []).contains {
                LibraryDatabase.isbnEq($0.identifier ?? "", isbn)
            }
        }
    }

    private static func fetchQuery(
        _ q: String,
        match: (Response.Entry.Volume) -> Bool
    ) async throws -> EditionDraft? {
        var c = URLComponents(string: "https://www.googleapis.com/books/v1/volumes")!
        c.queryItems = [
            URLQueryItem(name: "q", value: q),
            URLQueryItem(name: "maxResults", value: "5"),
        ]
        let (data, _) = try await URLSession.shared.data(from: c.url!)
        let resp = try JSONDecoder().decode(Response.self, from: data)
        for entry in resp.items ?? [] {
            guard let v = entry.volumeInfo, match(v) else { continue }
            var d = EditionDraft()
            d.title = v.title
            d.subtitle = v.subtitle
            d.authors = v.authors ?? []
            d.publisher = v.publisher
            d.pubDate = v.publishedDate
            d.pages = v.pageCount
            d.language = v.language
            d.description = v.description
            d.categories = v.categories ?? []
            d.sourceId = entry.id
            // zoom=1 ~128px (thumbnail); zoom=3 ~500px e sem edge=curl (artefato
            // de "página dobrada" que a Google injeta na imagem)
            d.cover = (v.imageLinks?.thumbnail ?? v.imageLinks?.smallThumbnail)?
                .replacingOccurrences(of: "http://", with: "https://")
                .replacingOccurrences(of: "zoom=1", with: "zoom=3")
                .replacingOccurrences(of: "&edge=curl", with: "")
            for idf in v.industryIdentifiers ?? [] {
                switch idf.type {
                case "ISBN_13": d.isbn13 = idf.identifier
                case "ISBN_10": d.isbn10 = idf.identifier
                default: break
                }
            }
            return d
        }
        return nil
    }
}

extension LibraryDatabase {
    public static func normalizeTitle(_ s: String) -> String {
        s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
            .filter { $0.isLetter || $0.isNumber }
    }

    public func itemsMissingEdition(limit: Int = 100, after: Int64 = 0) throws -> [Item] {
        try db.read { d in
            try Item.filter(Column("edition_id") == nil && Column("id") > after)
                .order(Column("id")).limit(limit).fetchAll(d)
        }
    }

    /// Enriquece itens sem edição — varre o backlog inteiro via cursor de id
    /// (sem cursor, os sem-match ficavam na cabeça da fila e eram re-tentados
    /// a cada chamada, e a cauda nunca era consultada).
    /// `fetch` injetável para testes/reprocessamento. Re-rodável.
    public func enrichMissing(
        limit: Int = 100,
        fetch: @Sendable (String) async throws -> EditionDraft? = { t in
            // GB primeiro; falha/cota/sem-match → OpenLibrary
            if let d = try? await GoogleBooks.fetch(title: t) { return d }
            return try await OpenLibrary.search(title: t)
        },
        isbnFetch: @Sendable (String) async throws -> EditionDraft? = { isbn in
            if let d = try? await GoogleBooks.fetch(isbn: isbn) { return d }
            return try await OpenLibrary.searchISBN(isbn)
        }
    ) async throws -> EnrichResult {
        var r = EnrichResult()
        var cursor: Int64 = 0
        while true {
            let batch = try itemsMissingEdition(limit: limit, after: cursor)
            if batch.isEmpty { break }
            for item in batch {
                cursor = max(cursor, item.id ?? 0)
                r.checked += 1
                do {
                    // ISBN na URL da editora (Packt: /product/slug/978…) = match exato
                    var draft: EditionDraft?
                    if let isbn = Self.isbnInExtras(item.extras) {
                        draft = try await isbnFetch(isbn)
                    }
                    if draft == nil {
                        for q in Self.searchVariants(item.remoteName) {
                            if let d = try await fetch(q) { draft = d; break }
                        }
                    }
                    if draft == nil {
                        // slug da URL é ambíguo — prefixo de títulos alheios
                        // ("a functional approach" casa "…to neuroanatomy").
                        // Só aceita se o resultado também casar com o
                        // remoteName original do item.
                        for q in Self.slugVariants(item.extras) {
                            if let d = try await fetch(q),
                               let t = d.title,
                               Self.titleMatches(item.remoteName, t) {
                                draft = d; break
                            }
                        }
                    }
                    if let draft {
                        try apply(draft, to: item)
                        r.matched += 1
                    }
                } catch {
                    r.failed += 1
                }
                try? await Task.sleep(for: .milliseconds(250)) // educado com a API
            }
        }
        try rebuildFTS()
        return r
    }

    /// Stopwords e termos de edição não entram no cômputo de tokens.
    /// ("C" e "R" são tokens legítimos — números puros não, senão edições
    /// inflam a similaridade.)
    static func sigTokens(_ s: String) -> Set<String> {
        let stop: Set<String> = ["the", "a", "an", "and", "or", "of", "to", "in",
                                 "for", "with", "on", "by", "edition", "ed", "vol"]
        var out = Set<String>()
        for t in s.folding(options: [.diacriticInsensitive, .caseInsensitive],
                           locale: nil)
            .split(whereSeparator: { !($0.isLetter || $0.isNumber) })
            .map(String.init)
        where !stop.contains(t) && !t.allSatisfy(\.isNumber)
            // ordinais de edição ("2nd", "3rd") não são conteúdo
            && !["st", "nd", "rd", "th"].contains(t.drop(while: \.isNumber)) {
            out.insert(t)
        }
        return out
    }

    /// O título buscado casa com o resultado? Prefixo normalizado sozinho é
    /// fraco demais — um slug genérico ("a functional approach") é prefixo de
    /// livro nada a ver ("…to African communication systems"). Exige:
    /// Jaccard >= 0.5 nos tokens significativos, OU mesma raiz (contenção /
    /// subconjunto) com no máximo 2 tokens novos — "Python Cookbook" →
    /// "Python Cookbook: Recipes for Mastering Python 3" passa, subtítulo
    /// inventado de outro assunto não.
    public static func titleMatches(_ query: String, _ result: String) -> Bool {
        let wanted = normalizeTitle(query), cand = normalizeTitle(result)
        // títulos reais curtos existem ("sed & awk" -> "sedawk")
        guard cand.count >= 4, wanted.count >= 4 else { return false }
        let q = sigTokens(query), c = sigTokens(result)
        // igualdade normalizada é suficiente até com 1 token ("Rust" == "Rust")
        if cand == wanted { return true }
        guard !q.isEmpty, !c.isEmpty else { return false }
        let sameRoot = cand.hasPrefix(wanted) || wanted.hasPrefix(cand)
            || c.isSubset(of: q) || q.isSubset(of: c)
        let extras = max(q.subtracting(c).count, c.subtracting(q).count)
        // direcao do excesso separa legítimo de ambíguo:
        //  - query é prefixo literal do resultado (slug curto de URL casa com
        //    qualquer título que comece igual): cap apertado
        //  - resultado é prefixo da query (subtítulo descartado): cap solto
        //  - query curta enterrada no resultado ("a functional approach" em
        //    "Biology, A Functional Approach"): quase nunca é o mesmo livro
        let cap: Int
        if cand.hasPrefix(wanted) { cap = 2 }
        else if wanted.hasPrefix(cand) { cap = 6 }
        else if q.count <= 2 { cap = 0 }
        else { cap = 6 }
        if sameRoot && min(q.count, c.count) >= 2 && extras <= cap { return true }
        // fora da mesma raiz exige Jaccard >= 0.5; query curta (<=3 tokens)
        // exige que TODOS os seus tokens estejam no resultado — "Java" não
        // pode sumir ("…approach to Java" x "Biology, A Functional Approach")
        return 2 * q.intersection(c).count >= q.union(c).count
            && (q.count > 3 || (q.count == 3 && q.isSubset(of: c)))
    }

    /// Sufixos de edição ("Python Cookbook, 3E", "- Fourth Edition") afogam a
    /// busca — tenta o título original e depois a versão limpa.
    static func searchVariants(_ title: String) -> [String] {
        // "Python Cookbook, 3E" | "- Fourth Edition" | " 1ed" | ", 2/e"
        let base = title.replacingOccurrences(
            of: #"([,\-–—]\s*[^,\-–—]*(edition|\d+\s*/?\s*e(dition)?\.?)|\s+\d+\s*ed?\.?)\s*$"#,
            with: "", options: [.regularExpression, .caseInsensitive])
            .trimmingCharacters(in: .whitespaces)
        return base != title && base.count >= 4 ? [title, base] : [title]
    }

    /// Slug do produto na URL da editora → título legível pra busca.
    /// "nostarch.com/deep-learning-visual-approach" → "deep learning visual approach".
    /// Segmentos só-numéricos/genéricos (product, book, dp, isbn…) são pulados.
    static func slugVariants(_ extras: String?) -> [String] {
        guard let extras,
              let obj = try? JSONSerialization.jsonObject(with: Data(extras.utf8))
                as? [String: Any],
              let raw = obj["url"] as? String,
              let comps = URL(string: raw)?.pathComponents else { return [] }
        let junk: Set<String> = ["product", "book", "books", "library", "view",
                                 "dp", "isbn", "en-us", "search", "p", "ebook"]
        var out: [String] = []
        for seg in comps.reversed() {
            let clean = seg.replacingOccurrences(of: #"\.\w+$"#, with: "",
                                               options: .regularExpression)
            let slug = clean.lowercased()
            guard slug.count >= 8, slug.contains("-"),
                  !slug.allSatisfy(\.isNumber), !junk.contains(slug),
                  !slug.hasPrefix("97") || !slug.dropFirst(2).allSatisfy(\.isNumber)
            else { continue }
            let title = slug.replacingOccurrences(of: "-", with: " ")
            if !out.contains(title) { out.append(title) }
            if out.count == 2 { break } // no máximo 2 candidatos por URL
        }
        return out
    }

    /// ISBN embutido na URL da editora em extras.url — Packt /product/slug/{isbn13},
    /// O'Reilly /view/slug/{isbn10|13}, Springer /10.1007/{isbn13-com-hífens},
    /// Wiley ?pq={isbn10}. Valida check-digit pra não confundir SKU com ISBN.
    static func isbnInExtras(_ extras: String?) -> String? {
        guard let extras,
              let obj = try? JSONSerialization.jsonObject(with: Data(extras.utf8))
                as? [String: Any],
              let url = obj["url"] as? String else { return nil }
        // ISBN-13: 978/979 + 10 dígitos, hífens tolerados (DOI da Springer)
        if let re = try? NSRegularExpression(pattern: #"97[89][\d\-]{10,15}"#) {
            for m in re.matches(in: url, range: NSRange(url.startIndex..., in: url)) {
                let digits = String(url[Range(m.range, in: url)!])
                    .filter(\.isNumber)
                guard digits.count == 13, isValidISBN13(digits) else { continue }
                return digits
            }
        }
        // ISBN-10: 9 dígitos + dígito/X
        if let re = try? NSRegularExpression(pattern: #"\b\d{9}[\dXx]\b"#) {
            for m in re.matches(in: url, range: NSRange(url.startIndex..., in: url)) {
                let s = String(url[Range(m.range, in: url)!])
                guard isValidISBN10(s) else { continue }
                return s
            }
        }
        return nil
    }

    static func isValidISBN13(_ s: String) -> Bool {
        let d = s.compactMap(\.wholeNumberValue)
        guard d.count == 13 else { return false }
        let sum = d.enumerated().reduce(0) { $0 + $1.element * ($1.offset % 2 == 0 ? 1 : 3) }
        return sum % 10 == 0
    }

    /// Igualdade de ISBN ignorando hífens/caso (check digit "X" preservado).
    static func isbnEq(_ a: String, _ b: String) -> Bool {
        func norm(_ s: String) -> String {
            s.uppercased().filter { $0.isNumber || $0 == "X" }
        }
        return norm(a) == norm(b)
    }

    static func isValidISBN10(_ s: String) -> Bool {
        guard s.count == 10 else { return false }
        var sum = 0
        for (i, c) in s.enumerated() {
            let v: Int
            if c == "X" || c == "x" { v = 10 } else { guard let n = c.wholeNumberValue else { return false }; v = n }
            sum += v * (10 - i)
        }
        return sum % 11 == 0
    }

    private func fetchFirst(
        _ title: String,
        fetch: @Sendable (String) async throws -> EditionDraft?
    ) async throws -> EditionDraft? {
        for q in Self.searchVariants(title) {
            if let d = try await fetch(q) { return d }
        }
        return nil
    }

    /// Re-tenta o enriquecimento de UM item — botão "Tentar de novo" nas
    /// edições esqueléticas. Mesma cadeia do enrichMissing: ISBN salvo ou da
    /// URL → match exato; senão variantes de título + slug da URL.
    /// Casado → a edição nova absorve o item e a esquelética é podada.
    public func enrichItem(
        _ itemId: Int64,
        fetch: @Sendable (String) async throws -> EditionDraft? = { t in
            if let d = try? await GoogleBooks.fetch(title: t) { return d }
            return try await OpenLibrary.search(title: t)
        },
        isbnFetch: @Sendable (String) async throws -> EditionDraft? = { isbn in
            if let d = try? await GoogleBooks.fetch(isbn: isbn) { return d }
            return try await OpenLibrary.searchISBN(isbn)
        }
    ) async throws -> Bool {
        let ok = try await enrichItemCore(itemId, fetch: fetch,
                                          isbnFetch: isbnFetch)
        if ok {
            try rebuildFTS()
            _ = await prefetchCovers()
        }
        return ok
    }

    /// Núcleo do re-enriquecimento sem rebuild de FTS nem prefetch — pra laços
    /// em lote (o chamador reconstrói o índice e baixa capas uma vez no fim).
    @discardableResult
    public func enrichItemCore(
        _ itemId: Int64,
        fetch: @Sendable (String) async throws -> EditionDraft? = { t in
            if let d = try? await GoogleBooks.fetch(title: t) { return d }
            return try await OpenLibrary.search(title: t)
        },
        isbnFetch: @Sendable (String) async throws -> EditionDraft? = { isbn in
            if let d = try? await GoogleBooks.fetch(isbn: isbn) { return d }
            return try await OpenLibrary.searchISBN(isbn)
        }
    ) async throws -> Bool {
        guard let item = try await db.read({ d in
            try Item.fetchOne(d, key: itemId)
        }) else { return false }
        let storedISBN = try await db.read { d in
            try String.fetchOne(d, sql: """
                SELECT COALESCE(isbn13, isbn10) FROM editions e
                JOIN items i ON i.edition_id = e.id WHERE i.id = ?
                """, arguments: [itemId])
        }
        var draft: EditionDraft?
        if let isbn = Self.isbnInExtras(item.extras) ?? storedISBN {
            draft = try await isbnFetch(isbn)
        }
        if draft == nil {
            for q in Self.searchVariants(item.remoteName) {
                if let d = try await fetch(q) { draft = d; break }
            }
        }
        if draft == nil {
            // idem enrichMissing: slug só vale confirmado pelo remoteName
            for q in Self.slugVariants(item.extras) {
                if let d = try await fetch(q),
                   let t = d.title,
                   Self.titleMatches(item.remoteName, t) {
                    draft = d; break
                }
            }
        }
        guard let draft else { return false }
        // durante os awaits de rede o usuário pode ter movido/desvinculado
        // o item — aborta em vez de desfazer a correção manual
        let cur = try await db.read { try Item.fetchOne($0, key: itemId) }
        guard let cur, cur.editionId == item.editionId else { return false }
        try apply(draft, to: item)
        try await db.write { d in
            // casou com a própria esquelética (mesmo ISBN)? preenche os
            // campos que faltam e desmarca — senão fica "resolvida" sem dados
            try d.execute(sql: """
                UPDATE editions SET
                  isbn13=COALESCE(NULLIF(isbn13,''),?),
                  isbn10=COALESCE(NULLIF(isbn10,''),?),
                  publisher=COALESCE(NULLIF(publisher,''),?),
                  pub_date=COALESCE(NULLIF(pub_date,''),?),
                  pages=COALESCE(pages,?),
                  place=COALESCE(NULLIF(place,''),?),
                  extras=json_remove(COALESCE(extras,'{}'),'$.skeleton')
                WHERE id=(SELECT edition_id FROM items WHERE id=?)
                """, arguments: [draft.isbn13, draft.isbn10, draft.publisher,
                               draft.pubDate, draft.pages, draft.place, itemId])
            try Self.pruneOrphans(d)
        }
        return true
    }

    /// Pipeline completo: GB→OL por item, edições esqueléticas pro resto,
    /// ISBNs retroativos, upgrade de esqueléticas, capas, lugar/sumário.
    public func enrichAll() async throws -> (r: EnrichResult, covers: Int, openLibrary: Int) {
        let r = try await enrichMissing()
        _ = try createSkeletalEditions()
        _ = try await backfillItemIcons()
        _ = try await backfillEditionISBNs()
        _ = try await upgradeSkeletalEditions()
        _ = try await enrichDescriptions()
        let covers = try backfillCovers() + (await prefetchCovers())
        let ol = try await enrichOpenLibrary()
        return (r, covers, ol)
    }

    /// Itens sem match externo viram edição "esquelética" com o que o payload
    /// já traz (payee → editora, ISBN validado da URL). Sem isso, cópias do
    /// mesmo título em bundles diferentes ficam soltas fora do dedup.
    /// extras.skeleton=1 marca pra upgrade quando as fontes voltarem.
    /// Re-rodável e idempotente.
    @discardableResult
    public func createSkeletalEditions() throws -> Int {
        var created = 0
        var cursor: Int64 = 0
        var groups: [String: [Item]] = [:]
        while true {
            let batch = try itemsMissingEdition(limit: 500, after: cursor)
            if batch.isEmpty { break }
            for item in batch {
                cursor = max(cursor, item.id ?? 0)
                groups[Self.normalizeTitle(item.remoteName), default: []].append(item)
            }
        }
        for (_, group) in groups {
            guard let first = group.first else { continue }
            let payee = Self.payeeInExtras(first.extras)
            let isbn = Self.isbnInExtras(first.extras)
            let workId = try upsertWork(title: first.remoteName, subtitle: nil,
                                        language: nil, description: nil)
            var extrasDict: [String: Any] = ["source": "humble_payload",
                                             "skeleton": 1]
            if let icon = Self.iconInExtras(first.extras) {
                extrasDict["cover"] = icon // capa oficial do payload Humble
            }
            let extras = (try? JSONSerialization.data(withJSONObject: extrasDict))
                .flatMap { String(data: $0, encoding: .utf8) }
            let eid: Int64
            if let existing = try editionId(workId: workId, isbn13: isbn,
                                            isbn10: nil, publisher: payee,
                                            pubDate: nil) {
                eid = existing
            } else {
                eid = try insertEdition(Edition(workId: workId, publisher: payee,
                                                pubDate: nil, isbn10: nil,
                                                isbn13: isbn, pages: nil,
                                                place: nil, kind: "digital",
                                                language: nil, extras: extras))
            }
            for item in group {
                guard let itemId = item.id else { continue }
                try linkItem(itemId, toEdition: eid)
            }
            created += 1
        }
        return created
    }

    /// O payload Humble traz icon (capa no CDN hb.imgix.net) por subproduto —
    /// propaga pros items e pra editions sem cover. Sem API externa.
    @discardableResult
    public func backfillItemIcons() async throws -> Int {
        let payloads: [(Int64, String)] = try await db.read { d in
            try Row.fetchAll(d, sql: """
                SELECT id, remote_payload FROM purchases
                WHERE remote_payload IS NOT NULL
                """).map { ($0["id"], $0["remote_payload"]) }
        }
        var updated = 0
        for (pid, raw) in payloads {
            guard let obj = try? JSONSerialization.jsonObject(
                      with: Data(raw.utf8)) as? [String: Any],
                  let subs = obj["subproducts"] as? [[String: Any]]
            else { continue }
            for sub in subs {
                guard let machine = sub["machine_name"] as? String,
                      let icon = sub["icon"] as? String, !icon.isEmpty
                else { continue }
                updated += try await db.write { d in
                    try d.execute(sql: """
                        UPDATE items SET extras =
                          json_set(COALESCE(extras,'{}'),'$.icon',?)
                        WHERE purchase_id=? AND machine_name=?
                        """, arguments: [icon, pid, machine])
                    // cover vazio OU palpite do OL (b/isbn/ responde placeholder
                    // em branco quando o ISBN não tem capa) → icon oficial vence
                    try d.execute(sql: """
                        UPDATE editions SET extras =
                          json_set(COALESCE(extras,'{}'),'$.cover',?)
                        WHERE id IN (
                            SELECT edition_id FROM items
                            WHERE purchase_id=? AND machine_name=?
                              AND edition_id IS NOT NULL)
                          AND (COALESCE(json_extract(COALESCE(extras,'{}'),
                                       '$.cover'),'') = ''
                               OR json_extract(extras,'$.cover')
                                  LIKE 'covers.openlibrary.org/b/isbn/%'
                               OR json_extract(extras,'$.cover')
                                  LIKE '%covers.openlibrary.org/b/isbn/%')
                        """, arguments: [icon, pid, machine])
                    return Int(d.changesCount)
                }
            }
        }
        return updated
    }

    /// Capa oficial (icon) do item nos extras do payload Humble.
    static func iconInExtras(_ extras: String?) -> String? {
        guard let extras,
              let obj = try? JSONSerialization.jsonObject(with: Data(extras.utf8))
                as? [String: Any],
              let icon = obj["icon"] as? String, !icon.isEmpty else { return nil }
        return icon
    }

    /// Editora do item nos extras do payload Humble.
    static func payeeInExtras(_ extras: String?) -> String? {
        guard let extras,
              let obj = try? JSONSerialization.jsonObject(with: Data(extras.utf8))
                as? [String: Any],
              let payee = obj["payee"] as? String, !payee.isEmpty else { return nil }
        return payee
    }

    /// Esqueléticas com ISBN salvo ganham os metadados completos quando uma
    /// fonte passa a indexá-las (Packt novos → GB após reset de quota). Sem
    /// ISBN, tenta variantes de título. Desmarca skeleton ao casar.
    @discardableResult
    public func upgradeSkeletalEditions(
        limit: Int = 50,
        fetch: @Sendable (String) async throws -> EditionDraft? = { t in
            if let d = try? await GoogleBooks.fetch(title: t) { return d }
            return try await OpenLibrary.search(title: t)
        },
        isbnFetch: @Sendable (String) async throws -> EditionDraft? = { isbn in
            if let d = try? await GoogleBooks.fetch(isbn: isbn) { return d }
            return try await OpenLibrary.searchISBN(isbn)
        }
    ) async throws -> Int {
        struct E: Sendable { var id: Int64; var title: String; var isbn: String? }
        var upgraded = 0
        var cursor: Int64 = 0
        while true {
            let after = cursor
            let eds = try await db.read { d in
                try Row.fetchAll(d, sql: """
                    SELECT e.id, w.title, e.isbn13 FROM editions e
                    JOIN works w ON w.id=e.work_id
                    WHERE e.id > ?
                      AND COALESCE(json_extract(COALESCE(e.extras,'{}'),'$.skeleton'),0) = 1
                    ORDER BY e.id LIMIT ?
                    """, arguments: [after, limit])
                .map { E(id: $0["id"], title: $0["title"], isbn: $0["isbn13"]) }
            }
            if eds.isEmpty { break }
            for e in eds {
                cursor = max(cursor, e.id)
                var draft: EditionDraft?
                if let isbn = e.isbn { draft = try? await isbnFetch(isbn) }
                if draft == nil {
                    for q in Self.searchVariants(e.title) {
                        if let d = try? await fetch(q) { draft = d; break }
                    }
                }
                if let d = draft {
                    let did = try await db.write { db -> Bool in
                        // edicao pode ter sido podada (item/compra apagado)
                        // durante o await de rede — pula em vez de crashar
                        guard let workId = try Int64.fetchOne(db, sql:
                            "SELECT work_id FROM editions WHERE id=?",
                            arguments: [e.id]) else { return false }
                        try db.execute(sql: """
                            UPDATE editions SET
                              isbn13=COALESCE(NULLIF(isbn13,''),?),
                              isbn10=COALESCE(NULLIF(isbn10,''),?),
                              publisher=COALESCE(NULLIF(publisher,''),?),
                              pub_date=COALESCE(NULLIF(pub_date,''),?),
                              pages=COALESCE(pages,?),
                              place=COALESCE(NULLIF(place,''),?),
                              extras=json_remove(COALESCE(extras,'{}'),'$.skeleton')
                            WHERE id=?
                            """, arguments: [d.isbn13, d.isbn10, d.publisher,
                                           d.pubDate, d.pages, d.place, e.id])
                        for (i, name) in d.authors.enumerated() {
                            try db.execute(sql:
                                "INSERT OR IGNORE INTO authors(name) VALUES(?)",
                                arguments: [name])
                            let aid = try Int64.fetchOne(db, sql:
                                "SELECT id FROM authors WHERE name=?",
                                arguments: [name])!
                            try db.execute(sql: """
                                INSERT INTO work_authors(work_id,author_id,role,position)
                                VALUES(?,?,'author',?)
                                ON CONFLICT(work_id,author_id,role)
                                DO UPDATE SET position=excluded.position
                                """, arguments: [workId, aid, i])
                        }
                        return true
                    }
                    if did {
                        try mergeEditionData(e.id, cover: d.cover, toc: d.toc,
                                             place: d.place)
                        upgraded += 1
                    }
                }
                try? await Task.sleep(for: .milliseconds(300))
            }
        }
        return upgraded
    }

    /// Edições casadas antes do fields= no OL ficaram sem ISBN — re-busca por
    /// título e preenche o que falta (isbn, editora, data, páginas, lugar).
    /// Marca extras.isbn_tried pra não re-tentar quem não tem no OL. Re-rodável.
    @discardableResult
    public func backfillEditionISBNs(
        limit: Int = 50,
        fetch: @Sendable (String) async throws -> EditionDraft? = OpenLibrary.search
    ) async throws -> Int {
        struct E: Sendable { var id: Int64; var title: String }
        var updated = 0
        var cursor: Int64 = 0
        while true {
            let after = cursor
            let eds = try await db.read { d in
                try Row.fetchAll(d, sql: """
                    SELECT e.id, w.title FROM editions e JOIN works w ON w.id=e.work_id
                    WHERE e.id > ?
                      AND COALESCE(NULLIF(e.isbn13,''), NULLIF(e.isbn10,'')) IS NULL
                      AND COALESCE(json_extract(COALESCE(e.extras,'{}'),'$.isbn_tried'),0) = 0
                    ORDER BY e.id LIMIT ?
                    """, arguments: [after, limit])
                .map { E(id: $0["id"], title: $0["title"]) }
            }
            if eds.isEmpty { break }
            for e in eds {
                cursor = max(cursor, e.id)
                if let d = try? await fetch(e.title) {
                    // ISBN novo pode colidir com edição existente → funde
                    if let dup = try editionIdByISBN(isbn13: d.isbn13,
                                                           isbn10: d.isbn10),
                       dup != e.id {
                        try relinkItems(fromEdition: e.id, to: dup)
                        try mergeEditionData(dup, cover: d.cover, toc: d.toc,
                                             place: d.place)
                    } else {
                        try await db.write { db in
                            try db.execute(sql: """
                                UPDATE editions SET
                                  isbn13=COALESCE(NULLIF(isbn13,''),?),
                                  isbn10=COALESCE(NULLIF(isbn10,''),?),
                                  publisher=COALESCE(NULLIF(publisher,''),?),
                                  pub_date=COALESCE(NULLIF(pub_date,''),?),
                                  pages=COALESCE(pages,?),
                                  place=COALESCE(NULLIF(place,''),?)
                                WHERE id=?
                                """, arguments: [d.isbn13, d.isbn10, d.publisher,
                                               d.pubDate, d.pages, d.place, e.id])
                        }
                        try mergeEditionData(e.id, cover: d.cover, toc: d.toc,
                                             place: d.place)
                    }
                    updated += 1
                }
                try await db.write { d in
                    try d.execute(sql: """
                        UPDATE editions SET extras =
                          json_set(COALESCE(extras,'{}'),'$.isbn_tried',1) WHERE id=?
                        """, arguments: [e.id])
                }
                try? await Task.sleep(for: .milliseconds(300))
            }
        }
        return updated
    }

    func apply(_ d: EditionDraft, to item: Item, kind: String = "digital") throws {
        let workId = try upsertWork(title: d.title ?? item.remoteName,
                                    subtitle: d.subtitle,
                                    language: d.language,
                                    description: d.description)
        for (i, name) in d.authors.enumerated() {
            try linkWorkAuthor(workId: workId, authorId: upsertAuthor(name: name), position: i)
        }
        let extras = (try? JSONSerialization.data(withJSONObject: [
            "source": "google_books", "source_id": d.sourceId ?? "", "categories": d.categories,
            "cover": d.cover ?? "", "toc": d.toc,
        ])).flatMap { String(data: $0, encoding: .utf8) }
        let eid: Int64
        if let existing = try editionId(workId: workId, isbn13: d.isbn13, isbn10: d.isbn10,
                                        publisher: d.publisher, pubDate: d.pubDate,
                                        kind: kind) {
            eid = existing
            // edição já existia — aproveita pra preencher capa/toc/lugar ausentes
            try mergeEditionData(eid, cover: d.cover, toc: d.toc, place: d.place)
        } else {
            eid = try insertEdition(Edition(workId: workId, publisher: d.publisher,
                                     pubDate: d.pubDate,
                                     isbn10: d.isbn10, isbn13: d.isbn13, pages: d.pages,
                                     place: d.place, kind: kind,
                                     language: d.language, extras: extras))
        }
        guard let itemId = item.id else { return }
        try linkItem(itemId, toEdition: eid)
    }

    /// Mesmo work = título normalizado igual (dedup entre bundles/lojas).
    func upsertWork(title: String, subtitle: String?, language: String?, description: String?) throws -> Int64 {
        let norm = Self.normalizeTitle(title)
        if let hit = try db.read({ d in try Row.fetchAll(d, sql: "SELECT id,title FROM works") })
            .first(where: { row in
                let t: String? = row["title"]
                return Self.normalizeTitle(t ?? "") == norm
            }) {
            let id: Int64 = hit["id"]
            return id
        }
        return try db.write { d in
            var w = Work(title: title, subtitle: subtitle, language: language, description: description)
            try w.insert(d)
            return w.id!
        }
    }

    func upsertAuthor(name: String) throws -> Int64 {
        try db.write { d in
            try d.execute(sql: "INSERT OR IGNORE INTO authors(name) VALUES(?)", arguments: [name])
            return try Int64.fetchOne(d, sql: "SELECT id FROM authors WHERE name=?", arguments: [name])!
        }
    }

    func linkWorkAuthor(workId: Int64, authorId: Int64, position: Int) throws {
        try db.write { d in
            try d.execute(sql: """
                INSERT INTO work_authors(work_id,author_id,role,position) VALUES(?,?,'author',?)
                ON CONFLICT(work_id,author_id,role) DO UPDATE SET position=excluded.position
                """, arguments: [workId, authorId, position])
        }
    }

    /// Dedup de edição: ISBN vence; sem ISBN, casa (work, editora, data).
    /// kind='print' so casa edicao fisica — livro de papel nao vira copia da
    /// edicao digital; 'digital' casa qualquer coisa (nao fragmenta enrich).
    func editionId(workId: Int64, isbn13: String?, isbn10: String?,
                   publisher: String?, pubDate: String?,
                   kind: String = "digital") throws -> Int64? {
        try db.read { d in
            if isbn13 != nil || isbn10 != nil {
                return try Int64.fetchOne(d, sql: """
                    SELECT id FROM editions WHERE (isbn13=? OR isbn10=?)
                      AND (? != 'print' OR COALESCE(kind,'') = 'print')
                    LIMIT 1
                    """, arguments: [isbn13, isbn10, kind])
            }
            return try Int64.fetchOne(d, sql: """
                SELECT id FROM editions WHERE work_id=?
                  AND COALESCE(publisher,'')=COALESCE(?,'')
                  AND COALESCE(pub_date,'')=COALESCE(?,'')
                  AND (? != 'print' OR COALESCE(kind,'') = 'print')
                LIMIT 1
                """, arguments: [workId, publisher, pubDate, kind])
        }
    }

    /// Edição existente com esse ISBN (qualquer uma das duas formas).
    func editionIdByISBN(isbn13: String?, isbn10: String?) throws -> Int64? {
        guard isbn13 != nil || isbn10 != nil else { return nil }
        return try db.read { d in
            try Int64.fetchOne(d, sql: """
                SELECT id FROM editions WHERE
                  (isbn13<>'' AND isbn13=?) OR (isbn10<>'' AND isbn10=?)
                  OR (isbn13<>'' AND isbn13=?) OR (isbn10<>'' AND isbn10=?)
                LIMIT 1
                """, arguments: [isbn13, isbn10, isbn10, isbn13])
        }
    }

    /// Move os items de uma edição duplicada pra canônica e apaga a dup.
    func relinkItems(fromEdition from: Int64, to: Int64) throws {
        try db.write { d in
            try d.execute(sql: "UPDATE items SET edition_id=? WHERE edition_id=?",
                          arguments: [to, from])
            try d.execute(sql: "DELETE FROM editions WHERE id=?", arguments: [from])
        }
    }

    func insertEdition(_ e: Edition) throws -> Int64 {
        var e = e
        try db.write { d in try e.insert(d) }
        return e.id!
    }

    func linkItem(_ itemId: Int64, toEdition editionId: Int64) throws {
        try db.write { d in
            try d.execute(sql: "UPDATE items SET edition_id=? WHERE id=?",
                          arguments: [editionId, itemId])
        }
    }

    public func editionInfo(itemId: Int64) throws -> EditionInfo? {
        try db.read { d in
            try EditionInfo.fetchOne(d, sql: """
                SELECT e.id, e.work_id, w.title AS work_title, w.subtitle,
                       (SELECT GROUP_CONCAT(a.name, ', ') FROM work_authors wa
                          JOIN authors a ON a.id = wa.author_id
                          WHERE wa.work_id = w.id) AS authors,
                       (SELECT GROUP_CONCAT(s.name, ', ') FROM work_series ws
                          JOIN series s ON s.id = ws.series_id
                          WHERE ws.work_id = w.id) AS series,
                       e.publisher, e.pub_date, e.isbn10, e.isbn13, e.pages, e.place,
                       e.kind, e.language, w.description, e.extras
                FROM items i
                JOIN editions e ON e.id = i.edition_id
                JOIN works w ON w.id = e.work_id
                WHERE i.id = ?
                """, arguments: [itemId])
        }
    }

    /// Edição manual de metadados de uma edição; strings vazias viram NULL.
    public func updateEdition(_ id: Int64, publisher: String, pubDate: String,
                              isbn13: String, isbn10: String, pages: Int?,
                              place: String, language: String, kind: String) throws {
        func n(_ s: String) -> String? {
            let t = s.trimmingCharacters(in: .whitespaces); return t.isEmpty ? nil : t
        }
        try db.write { d in
            try d.execute(sql: """
                UPDATE editions SET publisher=?, pub_date=?, isbn13=?, isbn10=?,
                    pages=?, place=?, language=?, kind=? WHERE id=?
                """, arguments: [n(publisher), n(pubDate), n(isbn13), n(isbn10),
                                 pages, n(place), n(language),
                                 n(kind) == "print" ? "print" : "digital", id])
        }
        try rebuildFTS()
    }

    /// Mescla capa/toc/lugar numa edição existente — só preenche o que falta.
    func mergeEditionData(_ id: Int64, cover: String?, toc: [String], place: String?) throws {
        try db.write { d in
            let raw = try String.fetchOne(
                d, sql: "SELECT extras FROM editions WHERE id=?", arguments: [id])
            var dict = raw.flatMap {
                try? JSONSerialization.jsonObject(with: Data($0.utf8))
            } as? [String: Any] ?? [:]
            if let cover, (dict["cover"] as? String ?? "").isEmpty { dict["cover"] = cover }
            if !toc.isEmpty, (dict["toc"] as? [Any] ?? []).isEmpty { dict["toc"] = toc }
            if let data = try? JSONSerialization.data(withJSONObject: dict) {
                try d.execute(sql: "UPDATE editions SET extras=? WHERE id=?",
                              arguments: [String(data: data, encoding: .utf8), id])
            }
            if let place {
                try d.execute(sql: "UPDATE editions SET place=COALESCE(place,?) WHERE id=?",
                              arguments: [place, id])
            }
        }
    }

    /// Capa derivável do ISBN via covers.openlibrary.org — sem fetch nenhum.
    /// Preenche extras.cover onde ainda não tem. Retorna nº de edições.
    @discardableResult
    public func backfillCovers() throws -> Int {
        try db.write { d in
            try d.execute(sql: """
                UPDATE editions SET extras = json_set(COALESCE(extras,'{}'),'$.cover',
                    'https://covers.openlibrary.org/b/isbn/'
                    || COALESCE(isbn13, isbn10) || '-L.jpg')
                WHERE COALESCE(isbn13, isbn10) IS NOT NULL
                  AND COALESCE(json_extract(COALESCE(extras,'{}'),'$.cover'),'') = ''
                """)
            let n = d.changesCount
            // palpites -M (128px) viram -L (~800px); o prefetch baixa de novo
            try d.execute(sql: """
                UPDATE editions SET extras = replace(extras,'-M.jpg','-L.jpg')
                WHERE extras LIKE '%covers.openlibrary.org%-M.jpg%'
                """)
            return n
        }
    }

    /// Sinopses: obras sem description com edição com ISBN → fetch por ISBN
    /// traz description + categories + source_id (GB sabe o volume). Quando
    /// o draft vem sem descrição (OL search, GB sem quota), o registro de
    /// edição do OpenLibrary cobre via description/subjects. Marca
    /// extras.desc=1 pra não re-tentar edição já coberta.
    @discardableResult
    public func enrichDescriptions(
        limit: Int = 50,
        isbnFetch: @Sendable (String) async throws -> EditionDraft? = { isbn in
            if let d = try? await GoogleBooks.fetch(isbn: isbn) { return d }
            return try await OpenLibrary.searchISBN(isbn)
        },
        olFetch: @Sendable (String) async throws -> OpenLibraryData? = OpenLibrary.fetch
    ) async throws -> Int {
        struct E: Sendable { var id: Int64; var workId: Int64; var isbn: String }
        var updated = 0
        var cursor: Int64 = 0
        while true {
            let after = cursor
            let eds = try await db.read { d in
                try Row.fetchAll(d, sql: """
                    SELECT e.id, e.work_id, COALESCE(e.isbn13, e.isbn10) AS isbn
                    FROM editions e
                    JOIN works w ON w.id = e.work_id
                    WHERE e.id > ?
                      AND COALESCE(w.description, '') = ''
                      AND COALESCE(e.isbn13, e.isbn10) IS NOT NULL
                      AND COALESCE(json_extract(COALESCE(e.extras,'{}'),'$.skeleton'),0) = 0
                      AND COALESCE(json_extract(COALESCE(e.extras,'{}'),'$.desc'),0) = 0
                    ORDER BY e.id LIMIT ?
                    """, arguments: [after, limit])
                .map { E(id: $0["id"], workId: $0["work_id"], isbn: $0["isbn"]!) }
            }
            if eds.isEmpty { break }
            for e in eds {
                cursor = max(cursor, e.id)
                if let d = try? await isbnFetch(e.isbn) {
                    var mDesc = d.description
                    var mCats = d.categories
                    // OL search não traz descrição/assuntos; o registro de
                    // edição (/isbn/{isbn}.json) cobre quando o draft vem vazio
                    if (mDesc?.isEmpty ?? true) || mCats.isEmpty,
                       let ol = try? await olFetch(e.isbn) {
                        if mDesc?.isEmpty ?? true { mDesc = ol.description }
                        if mCats.isEmpty { mCats = ol.subjects }
                    }
                    let desc = mDesc
                    let cats = mCats
                    let wrote = try await db.write { db -> Bool in
                        var u = false
                        if let desc, !desc.isEmpty {
                            try db.execute(sql: """
                                UPDATE works SET description = ? WHERE id = ?
                                AND COALESCE(description,'') = ''
                                """, arguments: [desc, e.workId])
                            u = true
                        }
                        if !cats.isEmpty {
                            let catsJson = String(
                                data: (try? JSONSerialization.data(
                                    withJSONObject: cats)) ?? Data(),
                                encoding: .utf8) ?? "[]"
                            try db.execute(sql: """
                                UPDATE editions SET extras = json_set(
                                    COALESCE(extras,'{}'),
                                    '$.categories', json(?))
                                WHERE id = ?
                                  AND COALESCE(json_extract(COALESCE(extras,'{}'),
                                    '$.categories'),'[]') = '[]'
                                """, arguments: [catsJson, e.id])
                        }
                        if let sid = d.sourceId, !sid.isEmpty {
                            try db.execute(sql: """
                                UPDATE editions SET extras = json_set(
                                    COALESCE(extras,'{}'),'$.source_id',?)
                                WHERE id = ?
                                  AND COALESCE(json_extract(COALESCE(extras,'{}'),
                                    '$.source_id'),'') = ''
                                """, arguments: [sid, e.id])
                        }
                        // só marca quando veio dado de verdade: draft sem
                        // descrição nem categorias não conta — retenta no
                        // próximo run
                        if u || !cats.isEmpty {
                            try db.execute(sql: """
                                UPDATE editions SET extras = json_set(
                                    COALESCE(extras,'{}'),'$.desc',1)
                                WHERE id = ?
                                """, arguments: [e.id])
                        }
                        return u
                    }
                    if wrote { updated += 1 }
                }
                try? await Task.sleep(for: .milliseconds(300))
            }
        }
        return updated
    }

    /// `fetch` injetável. Re-rodável.
    public func enrichOpenLibrary(
        limit: Int = 50,
        fetch: @Sendable (String) async throws -> OpenLibraryData? = OpenLibrary.fetch
    ) async throws -> Int {
        struct E: Sendable { var id: Int64; var isbn: String? }
        var updated = 0
        var cursor: Int64 = 0
        while true {
            let after = cursor
            let eds = try await db.read { d in
                try Row.fetchAll(d, sql: """
                    SELECT id, isbn13, isbn10 FROM editions
                    WHERE id > ?
                      AND (place IS NULL
                           OR json_extract(COALESCE(extras,'{}'),'$.toc') IS NULL)
                      AND COALESCE(isbn13, isbn10) IS NOT NULL
                      AND COALESCE(json_extract(COALESCE(extras,'{}'),'$.ol'),0) = 0
                    ORDER BY id LIMIT ?
                    """, arguments: [after, limit])
                .map { r in E(id: r["id"], isbn: r["isbn13"] ?? r["isbn10"]) }
            }
            if eds.isEmpty { break }
            for e in eds {
                cursor = max(cursor, e.id)
                guard let isbn = e.isbn else { continue }
                if let ol = try? await fetch(isbn) {
                    try mergeEditionData(e.id, cover: nil, toc: ol.toc, place: ol.place)
                    updated += 1
                }
                // marca tentativa — não re-busca quem não tem dados no OL
                try await db.write { d in
                    try d.execute(sql: """
                        UPDATE editions SET extras =
                          json_set(COALESCE(extras,'{}'),'$.ol',1) WHERE id=?
                        """, arguments: [e.id])
                }
                try? await Task.sleep(for: .milliseconds(300))
            }
        }
        return updated
    }
}

/// OpenLibrary /isbn/{isbn}.json → lugar de publicação + sumário.
public struct OpenLibraryData: Sendable {
    public var place: String?
    public var description: String?
    public var subjects: [String] = []
    public var toc: [String] = []
}

public enum OpenLibrary {
    /// Fallback de enriquecimento quando o Google Books falha/cota estoura.
    /// Devolve draft quase completo: isbn, autores, editora, páginas, capa, lugar.
    public static func search(title: String) async throws -> EditionDraft? {
        guard let docs = try await searchDocs(param: "title", value: title)
        else { return nil }
        for d0 in docs {
            guard LibraryDatabase.titleMatches(title, d0["title"] as? String ?? "")
            else { continue }
            return draft(from: d0)
        }
        return nil
    }

    /// Busca por ISBN — usado quando a URL da editora embute o código.
    /// O OL também pode aproximar; só aceita doc que liste o ISBN exato.
    public static func searchISBN(_ isbn: String) async throws -> EditionDraft? {
        for d0 in try await searchDocs(param: "isbn", value: isbn) ?? [] {
            if (d0["isbn"] as? [String])?.contains(where: {
                LibraryDatabase.isbnEq($0, isbn)
            }) == true {
                return draft(from: d0)
            }
        }
        return nil
    }

    private static func searchDocs(param: String, value: String)
        async throws -> [[String: Any]]? {
        var c = URLComponents(string: "https://openlibrary.org/search.json")!
        c.queryItems = [
            URLQueryItem(name: param, value: value),
            URLQueryItem(name: "limit", value: "5"),
            // sem fields= a resposta não traz isbn/publisher/páginas
            URLQueryItem(name: "fields", value:
                "title,subtitle,author_name,publisher,first_publish_year,"
                + "number_of_pages_median,publish_place,language,isbn,cover_i"),
        ]
        let (data, _) = try await URLSession.shared.data(from: c.url!)
        return (try JSONSerialization.jsonObject(with: data)
            as? [String: Any])?["docs"] as? [[String: Any]]
    }

    private static func draft(from d0: [String: Any]) -> EditionDraft {
        var d = EditionDraft()
        d.title = d0["title"] as? String
        d.subtitle = d0["subtitle"] as? String
        d.authors = (d0["author_name"] as? [String]) ?? []
        d.publisher = (d0["publisher"] as? [String])?.first
        if let y = d0["first_publish_year"] as? Int { d.pubDate = String(y) }
        d.pages = d0["number_of_pages_median"] as? Int
        d.place = (d0["publish_place"] as? [String])?.first
        d.language = (d0["language"] as? [String])?.first
        for isbn in (d0["isbn"] as? [String]) ?? [] {
            if isbn.count == 13 && d.isbn13 == nil { d.isbn13 = isbn }
            if isbn.count == 10 && d.isbn10 == nil { d.isbn10 = isbn }
        }
        if let ci = d0["cover_i"] as? Int {
            d.cover = "https://covers.openlibrary.org/b/id/\(ci)-L.jpg"
        }
        return d
    }

    public static func fetch(isbn: String) async throws -> OpenLibraryData? {
        let (data, resp) = try await URLSession.shared.data(
            from: URL(string: "https://openlibrary.org/isbn/\(isbn).json")!)
        guard (resp as? HTTPURLResponse)?.statusCode == 200,
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        var out = OpenLibraryData()
        out.place = (obj["publish_places"] as? [[String: Any]])?.first?["name"] as? String
            ?? (obj["publish_place"] as? [String])?.first
        // description pode ser string ou {"type":..., "value": "..."}
        if let s = obj["description"] as? String { out.description = s }
        else { out.description = (obj["description"] as? [String: Any])?["value"] as? String }
        out.subjects = ((obj["subjects"] as? [String]) ?? []).prefix(6).map { $0 }
        out.toc = (obj["table_of_contents"] as? [Any])?.compactMap {
            ($0 as? [String: Any])?["title"] as? String ?? $0 as? String
        } ?? []
        // registro de edição sem sinopse/assuntos é comum; o registro de
        // obra (works[0].key) costuma ter — segue o link
        if out.description == nil || out.subjects.isEmpty,
           let workKey = (obj["works"] as? [[String: Any]])?.first?["key"] as? String,
           let w = try? await workData(workKey) {
            if out.description == nil { out.description = w.description }
            if out.subjects.isEmpty { out.subjects = w.subjects }
        }
        return out.place == nil && out.toc.isEmpty && out.description == nil
            && out.subjects.isEmpty ? nil : out
    }

    /// /works/{key}.json — sinopse e assuntos vivem aqui quando o registro
    /// de edição vem pelado.
    private static func workData(_ key: String) async throws -> OpenLibraryData? {
        let (data, resp) = try await URLSession.shared.data(
            from: URL(string: "https://openlibrary.org\(key).json")!)
        guard (resp as? HTTPURLResponse)?.statusCode == 200,
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        var out = OpenLibraryData()
        if let s = obj["description"] as? String { out.description = s }
        else { out.description = (obj["description"] as? [String: Any])?["value"] as? String }
        out.subjects = ((obj["subjects"] as? [String]) ?? []).prefix(6).map { $0 }
        return out.description == nil && out.subjects.isEmpty ? nil : out
    }
}
