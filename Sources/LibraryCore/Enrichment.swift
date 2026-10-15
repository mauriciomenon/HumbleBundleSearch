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
    /// Provedor que gerou o draft ("google_books", "openlibrary", "csv",
    /// "manual") — gravado em extras pra link "Fonte" correto.
    public var source: String = ""
    /// anos de todas as edições da obra (busca OL por título) — escolhe
    /// o ano da N-ésima edição quando o item diz qual comprei
    public var publishYears: [Int] = []
    /// todos os ISBNs da obra (busca OL) — confere contra o ISBN da URL
    public var workISBNs: [String] = []
    /// todas as editoras da obra (busca OL) — `publisher` é só a primeira,
    /// muitas vezes distribuidor; confere contra a editora da Humble
    public var publishers: [String] = []
    /// Outros ISBNs que o MESMO registro lista (impresso/ebook, workExample
    /// da O'Reilly, isbn_10/isbn_13 do OL) — vao para edition_isbns.
    public var isbns: [(isbn: String, kind: ISBNCandidate.Kind)] = []
    public init() {}

    /// Higieniza os ISBNs no lugar: APIs devolvem hífens, lixo ou o valor
    /// no campo errado — todo caminho que grava draft chama isso antes.
    public mutating func normalizeISBNs() {
        let all = [isbn13, isbn10].compactMap { $0 }
            .compactMap(LibraryDatabase.normalizeISBN)
        isbn13 = all.first { $0.count == 13 }
            ?? all.first { $0.count == 10 }.flatMap(LibraryDatabase.isbn13Of10)
        // par SEMPRE coerente: o 10 é derivado do 13. API às vezes lista o
        // 10 do impresso e o 13 do e-book/outra edição no mesmo volume
        isbn10 = isbn13.flatMap(LibraryDatabase.isbn10Of13)
        // o 10 descartado e outro ISBN do mesmo registro: nao se perde
        for s in all {
            guard let i = LibraryDatabase.isbn13Normalized(s), i != isbn13,
                  !isbns.contains(where: { LibraryDatabase.isbn13Normalized($0.isbn) == i }) else { continue }
            isbns.append((i, .print))
        }
    }

    /// Tudo que todo caminho de gravacao precisa: ISBNs higienizados e,
    /// se a fonte deu o DISTRIBUIDOR como editora ("de Gruyter" nos Packt,
    /// "Ingram [Distributor]"), a editora que a Humble informa no lugar.
    public mutating func normalize(payee: String?) {
        normalizeISBNs()
        if let payee, !payee.isEmpty,
           let p = publisher, LibraryDatabase.isDistributor(p) {
            publisher = payee
        }
    }
}

public struct EnrichResult: Sendable {
    public var checked = 0
    public var matched = 0
    public var failed = 0
    /// Falhas de rede/quota — a UI distingue "fonte fora do ar, retenta"
    /// de "título não indexado" (no-match não conta em nenhum dos dois).
    public var netErrors = 0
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
    /// "978… (ebook), 978… (impresso)" — ISBNs alem do par principal
    public var otherIsbns: String?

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
    /// Obra sem sinopse com ISBN pra tentar — mesma condição de
    /// `needsEnrich`/`pendingCount`, senão a fila conta itens que o
    /// detalhe não marca como pendentes.
    public var descPending: Bool {
        guard !isSkeleton,
              (isbn13?.isEmpty == false || isbn10?.isEmpty == false)
        else { return false }
        return (description ?? "").isEmpty
            && (extrasDict?["desc"] as? Int ?? 0) == 0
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
    /// Rótulo da fonte que gerou os metadados — o link "Fonte" mostra
    /// o provedor real, não sempre Google Books.
    public var sourceName: String {
        switch extrasDict?["source"] as? String {
        case "openlibrary": return "Open Library"
        case "csv": return "importação CSV"
        case "manual": return "cadastro manual"
        case "humble_payload": return "payload do Humble"
        case "apple_books": return "Apple Books"
        default: return "Google Books"
        }
    }
    /// Link da fonte externa pra conferir de onde veio o metadado —
    /// Google Books por volume id; Open Library por chave work/edition.
    public var sourceURL: URL? {
        guard let sid = extrasDict?["source_id"] as? String, !sid.isEmpty
        else { return nil }
        if (extrasDict?["source"] as? String) == "openlibrary" {
            return sid.hasPrefix("/")
                ? URL(string: "https://openlibrary.org\(sid)")
                : URL(string: "https://openlibrary.org/isbn/\(sid)")
        }
        if (extrasDict?["source"] as? String) == "apple_books" {
            return URL(string: "https://books.apple.com/book/id\(sid)")
        }
        // ASIN da busca por titulo (Kindle nao tem ISBN)
        if (extrasDict?["source"] as? String) == "amazon" {
            return URL(string: "https://www.amazon.com/dp/\(sid)")
        }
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

    /// Chave de API opcional — o Google zerou a quota diária do projeto
    /// anônimo compartilhado (ErroInfo: quota_limit_value=0 em
    /// projects/624717413613, não é por IP nem reseta). Com uma chave de
    /// projeto próprio (grátis, ~1000 req/dia) a API volta a responder.
    /// Lê env GOOGLE_BOOKS_API_KEY (CLI/launchd) e o Keychain (app/Ajustes).
    public static var apiKey: String? {
        if let k = ProcessInfo.processInfo.environment["GOOGLE_BOOKS_API_KEY"],
           !k.isEmpty { return k }
        if let k = Keychain.get(account: "google_books_key"),
           !k.isEmpty { return k }
        return nil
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
        if let key = apiKey {
            c.queryItems?.append(URLQueryItem(name: "key", value: key))
        }
        // pelo RateGate: antes o status era ignorado — 429 (cota zerada)
        // virava "zero resultados" e o app seguia batendo em todo item
        let (data, _) = try await RateGate.shared.data(from: c.url!)
        let resp = try JSONDecoder().decode(Response.self, from: data)
        for entry in resp.items ?? [] {
            guard let v = entry.volumeInfo, match(v) else { continue }
            var d = EditionDraft()
            d.source = "google_books"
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
        spellSymbols(s)
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
            .filter { $0.isLetter || $0.isNumber }
    }

    /// "C++" → "Cplusplus", "C#" → "Csharp", ".NET" → "dotnet" antes
    /// de descartar pontuação — senão C++, C# e C viram o mesmo "c" e
    /// "C++ and Algorithmic Thinking" casava com o livro de C#. Colado
    /// de propósito: um token só, nunca "c" (que casa com livro de C).
    /// Mesma grafia dos machine_names da Humble ("cplusplus").
    static func spellSymbols(_ s: String) -> String {
        // "Programmer's" → "Programmers": o apóstrofo virava token "s"
        // solto e derrubava o Jaccard de títulos idênticos
        s.replacingOccurrences(of: "['’]", with: "", options: .regularExpression)
            // espaço depois: "C++20" → "Cplusplus 20", senão o token
            // "cplusplus20" não casava "C++ STL Cookbook" x "C++20 STL…"
            .replacingOccurrences(of: "++", with: "plusplus ")
            .replacingOccurrences(of: #"(?<=[A-Za-z])#"#, with: "sharp",
                                  options: .regularExpression)
            .replacingOccurrences(of: #"(?i)\.net\b"#, with: " dotnet",
                                  options: .regularExpression)
    }

    public func itemsMissingEdition(limit: Int = 100, after: Int64 = 0) throws -> [Item] {
        try db.read { d in
            try Item.filter(Column("edition_id") == nil && Column("id") > after)
                .order(Column("id")).limit(limit).fetchAll(d)
        }
    }

    /// Resultado da busca de um livro nas fontes.
    enum DraftLookup {
        case found(EditionDraft)
        case notFound
        /// Nenhuma fonte respondeu (offline, quota, host fora): nao conta
        /// como "procurado e nao achado" — senao o livro fica dias sem chance.
        case unreachable
    }

    /// UMA busca de livro, usada pelos tres caminhos (itens sem edicao,
    /// esqueletos, "tentar de novo" de um item). Antes cada um tinha a sua
    /// copia, com tratamento de erro diferente: um engolia o bloqueio de
    /// host e seguia batendo na fonte barrada, outro contava fonte fora do
    /// ar como falha. Ordem: ISBN (conferido com isSameBook) → variantes do
    /// titulo (fitEdition) → slug da URL (so se o titulo do resultado casa
    /// com o do item). Fonte inacessivel numa consulta passa pra proxima;
    /// bloqueio de host e cancelamento sobem (o chamador para o lote).
    func findDraft(
        for item: Item, isbn: String?,
        fetch: @Sendable (String, String?) async throws -> EditionDraft?,
        isbnFetch: @Sendable (String) async throws -> EditionDraft?
    ) async throws -> DraftLookup {
        var unreachable = false
        let payee = Self.payeeInExtras(item.extras)
        if let isbn, !isbn.isEmpty {
            let (d, down) = try await Self.attempt { try await isbnFetch(isbn) }
            unreachable = unreachable || down
            if let d, Self.isSameBook(d, as: item) { return .found(d) }
        }
        for q in Self.searchVariants(item.remoteName) {
            let (d, down) = try await Self.attempt { try await fetch(q, payee) }
            unreachable = unreachable || down
            if let d = d.flatMap({ Self.fitEdition($0, to: item) }) { return .found(d) }
        }
        // slug da URL e ambiguo — prefixo de titulos alheios ("a functional
        // approach" casa "…to neuroanatomy"): so vale confirmado pelo titulo
        for q in Self.slugVariants(item.extras) {
            let (d, down) = try await Self.attempt { try await fetch(q, payee) }
            unreachable = unreachable || down
            if let d = d.flatMap({ Self.fitEdition($0, to: item) }),
               let t = d.title, Self.titleMatches(item.remoteName, t) {
                return .found(d)
            }
        }
        return unreachable ? .unreachable : .notFound
    }

    /// Uma consulta: (resultado, fonte-inacessivel). Bloqueio de host e
    /// cancelamento sobem; o resto e erro de verdade e tambem sobe.
    static func attempt(_ run: () async throws -> EditionDraft?)
        async throws -> (EditionDraft?, Bool) {
        do { return (try await run(), false) }
        catch is MetadataSources.Unreachable { return (nil, true) }
        catch is URLError { return (nil, true) }
    }

    /// Enriquece itens sem edição — varre o backlog inteiro via cursor de id
    /// (sem cursor, os sem-match ficavam na cabeça da fila e eram re-tentados
    /// a cada chamada, e a cauda nunca era consultada).
    /// `fetch` injetável para testes/reprocessamento. Re-rodável.
    public func enrichMissing(
        limit: Int = 100,
        fetch: @Sendable (String, String?) async throws -> EditionDraft? = MetadataSources.byTitle(_:payee:),
        isbnFetch: @Sendable (String) async throws -> EditionDraft? = MetadataSources.byISBN
    ) async throws -> EnrichResult {
        var r = EnrichResult()
        var cursor: Int64 = 0
        while true {
            if Task.isCancelled { break }
            let batch = try itemsMissingEdition(limit: limit, after: cursor)
            if batch.isEmpty { break }
            for item in batch {
                if Task.isCancelled { break }
                cursor = max(cursor, item.id ?? 0)
                r.checked += 1
                do {
                    // ISBN na URL da editora (Packt: /product/slug/978…) = match exato
                    switch try await findDraft(for: item, isbn: Self.isbnInExtras(item.extras),
                                               fetch: fetch, isbnFetch: isbnFetch) {
                    case .found(let draft):
                        try apply(draft, to: item)
                        r.matched += 1
                    case .unreachable: r.netErrors += 1
                    case .notFound: break
                    }
                } catch is RateGate.Blocked {
                    // última fonte (OL) barrada: o resto do lote só
                    // receberia recusa — para e tenta na próxima rodada
                    r.netErrors += 1
                    let s = await RateGate.shared.summary()
                    Log.write("enrich", "enrichMissing parou: \(s)")
                    try rebuildFTS()
                    return r
                } catch {
                    if error is URLError || error is CancellationError {
                        r.netErrors += 1
                    } else {
                        r.failed += 1
                    }
                }
                // espaçamento por host agora é do RateGate
            }
        }
        try rebuildFTS()
        return r
    }

    /// ISBN da URL da editora só vale se o resultado é o MESMO livro. A
    /// Humble erra a URL: "Microsoft Azure Fundamentals…" apontava pra
    /// /product/the-docker-workshop/…, e "C++ and Algorithmic Thinking"
    /// pro ISBN da versão C# (a Packt usa o slug "c-and-…" pras duas).
    /// Aceita se o título casa com o item, ou se o slug casa — o catálogo
    /// às vezes guarda o título de pré-lançamento do mesmo ISBN
    /// ("Unlocking Creativity with Azure OpenAI" = "Azure OpenAI Essentials").
    static func isSameBook(_ d: EditionDraft, as item: Item) -> Bool {
        if urlVouches(for: d, item: item) { return true }
        // homônimo: título igual, editora outra — "MySQL Crash Course" (No
        // Starch 2023) x Ben Forta (Sams 2005); tradução espanhola (Anaya)
        // de livro O'Reilly. Título nenhum separa; a editora da Humble sim
        if publisherConflicts(payee: payeeInExtras(item.extras),
                              publishers: d.publishers + [d.publisher].compactMap { $0 }) {
            return false
        }
        return titleMatches(item.remoteName, d.title ?? "")
            || omitsSubtitle(item.remoteName, d.title ?? "")
    }

    /// Distribuidores que o OL lista no lugar da editora — não são evidência.
    static let distributors = ["gruyter", "ingram", "baker & taylor",
                               "simon & schuster", "penguin random", "macmillan",
                               "[distributor]"]

    static func isDistributor(_ p: String) -> Bool {
        let l = p.lowercased()
        return distributors.contains { l.contains($0) }
    }

    /// Conflito só com evidência: payee conhecido E toda editora do
    /// resultado conhecida (nenhum distribuidor) E nenhuma é a do payee.
    /// Selos da mesma casa pelo `canonicalPublisher` das estatísticas.
    static func publisherConflicts(payee: String?, publishers: [String]) -> Bool {
        guard let payee, !payee.isEmpty, !publishers.isEmpty else { return false }
        if publishers.contains(where: isDistributor) { return false }
        let mine = publishingHouse(payee)
        return !publishers.contains { publishingHouse($0) == mine }
    }

    /// Casa editorial pra conflito — mais larga que o rótulo das
    /// estatísticas: a Humble vende Apress como "Springer" e Que como
    /// "Pearson" (selos), mas as estatísticas os mostram separados.
    static func publishingHouse(_ s: String) -> String {
        switch canonicalPublisher(s).lowercased() {
        case "apress": return "springer"
        case "que": return "pearson"
        case let c: return c
        }
    }

    /// Mesmo livro com um dos lados SEM subtítulo/sufixo de edição —
    /// catálogo que guardou só "Blockchain Security from the Bottom Up",
    /// ou "Hacking, 2nd edition" x "Hacking". Os DOIS com subtítulo
    /// diferente ("Python: Crash Course" x "Python: The Complete
    /// Reference") são livros distintos com título principal igual.
    static func omitsSubtitle(_ a: String, _ b: String) -> Bool {
        let (ma, mb) = (mainTitle(a), mainTitle(b))
        guard normalizeTitle(ma) == normalizeTitle(mb), ma.count >= 4 else { return false }
        return normalizeTitle(ma) == normalizeTitle(a) || normalizeTitle(mb) == normalizeTitle(b)
    }

    /// A URL da editora atesta o draft: slug casa com o item, ou URL sem
    /// slug (Wiley "?pq=ISBN") cujo ISBN é o do draft — aí o título
    /// diferente é de trabalho ("Data Sanitization" = "Net Zeros and Ones",
    /// mesmos autores). Slug que contradiz (the-docker-workshop) não atesta.
    static func urlVouches(for d: EditionDraft, item: Item) -> Bool {
        // a URL só atesta o que VEIO dela — slug certo com resultado de
        // outra busca atestava qualquer coisa ("C++ Memory Management"
        // ligado a um livro de C de 1993 sem ISBN passava)
        guard isURLISBN([d.isbn13, d.isbn10], extras: item.extras) else { return false }
        let slugs = slugVariants(item.extras)
        return slugs.isEmpty || slugs.contains { titleMatches(item.remoteName, $0) }
    }

    /// Algum dos ISBNs é o da URL da editora? Tudo em ISBN-13 — a URL da
    /// Wiley traz o 10 (`?pq=`), a edição grava o 13.
    static func isURLISBN(_ isbns: [String?], extras: String?) -> Bool {
        let as13 = { (s: String) in s.count == 10 ? isbn13Of10(s) ?? s : s }
        guard let url = isbnInExtras(extras).map(as13) else { return false }
        return isbns.compactMap { $0 }.contains { isbnEq(as13($0), url) }
    }

    /// Título sem subtítulo (": …") e sem sufixo de edição.
    static func mainTitle(_ s: String) -> String {
        let head = s.split(separator: ":", maxSplits: 1).first.map(String.init) ?? s
        return searchVariants(head).last ?? head
    }

    /// Itens que o enriquecimento antigo ligou errado — candidatos ao
    /// re-enriquecimento:
    ///  - nome do item não casa com o título da obra (C++ → obra de C#,
    ///    "Azure Fundamentals" → "The Docker Workshop")
    ///  - item de 2ª+ edição cuja obra não confirma o número — a busca
    ///    antiga gravava sempre o ano da 1ª ("Python Cookbook, 3E · 2002")
    public func itemsNeedingReenrich() throws -> [(id: Int64, name: String)] {
        try db.read { d in
            try Row.fetchAll(d, sql: """
                SELECT i.id, i.remote_name, i.machine_name, i.extras, w.title,
                       e.isbn13, e.isbn10, e.publisher
                FROM items i JOIN editions e ON e.id = i.edition_id
                JOIN works w ON w.id = e.work_id
                """)
        }.compactMap { r in
            let name: String = r["remote_name"], wt: String = r["title"]
            let item = Item(purchaseId: 0, remoteName: name,
                            machineName: r["machine_name"], extras: r["extras"])
            var d = EditionDraft()
            d.title = wt; d.isbn13 = r["isbn13"]; d.isbn10 = r["isbn10"]
            d.publisher = r["publisher"]
            // só LIVRO errado. "Edição não confirmada" pegava 150 itens e
            // re-enriquecer em massa (com o Google Books sem cota) trocou
            // ISBN certo por busca de título pior — 96 ISBNs perdidos.
            // Ano duvidoso de 2ª+ edição é escondido no relatório
            // (yearIsTrusted), não "consertado" com dado mais fraco.
            return Self.isSameBook(d, as: item) ? nil : (r["id"] as Int64, name)
        }
    }

    /// Ajusta o draft de busca POR TÍTULO à edição que comprei. O nome da
    /// Humble omite a edição ("Modern C++ Programming Cookbook") mas o
    /// machine_name diz (…cookbook3e); a busca devolve a OBRA e o ano da
    /// 1ª edição (2017). Sem isto a 3ª edição virava "2017".
    ///  - draft que declara outra edição no título → descarta
    ///  - draft OL com anos de todas as edições → ano da N-ésima
    ///  - N maior que as edições conhecidas → ano desconhecido (nil)
    static func fitEdition(_ d: EditionDraft, to item: Item) -> EditionDraft? {
        let payee = payeeInExtras(item.extras)
        // homônimo de outra editora (ver isSameBook) — não é este livro
        if publisherConflicts(payee: payee,
                              publishers: d.publishers + [d.publisher].compactMap { $0 }) {
            return nil
        }
        var d = d
        // grava a editora QUE A HUMBLE INFORMA quando ela está na lista —
        // `publisher` era só a 1ª do OL (às vezes a da tradução, "Marcombo"
        // no Raschka da Packt) e a checagem seguinte via conflito falso
        if let payee, let mine = d.publishers.first(where: {
            publishingHouse($0) == publishingHouse(payee)
        }) {
            d.publisher = mine
        }
        // URL confiável (slug = item) com ISBN e o resultado da busca por
        // título NÃO tem esse ISBN → é outro livro/edição. "C++ Memory
        // Management" (Packt 2025, fora do OL) casava o homônimo de 1998
        // da McGraw-Hill. Sem match > match errado: vira esqueleto.
        if isbnInExtras(item.extras) != nil,
           slugVariants(item.extras).contains(where: { titleMatches(item.remoteName, $0) }) {
            let known = d.workISBNs + [d.isbn13, d.isbn10].compactMap { $0 }
            if !known.isEmpty, !isURLISBN(known, extras: item.extras) { return nil }
        }
        guard let n = edition(name: item.remoteName, machine: item.machineName),
              n >= 2 else { return d }
        // título principal IGUAL — titleMatches aceita contenção e a
        // busca de 2ª+ edição achava livro vizinho com o mesmo número:
        // "Python Machine Learning, 3rd" → "Practical Machine Learning
        // with R and Python: Third Edition"
        guard normalizeTitle(mainTitle(item.remoteName))
                == normalizeTitle(mainTitle(d.title ?? "")) else { return nil }
        let declared = editionOrdinal(d.title ?? "")
            ?? editionOrdinal(d.subtitle ?? "")
        if let declared { return declared == n ? d : nil }
        // só confia quando há EXATAMENTE n anos (uma por edição): o OL
        // mistura reimpressões e homônimos na obra — "Linux Cookbook"
        // tinha 2004, 2005… e o "2º ano" (2005) não era a 2ª ed. (2022).
        // Ano em branco > ano errado.
        let years = Array(Set(d.publishYears)).sorted()
        d.pubDate = years.count == n ? String(years[n - 1]) : nil
        return d
    }

    /// Stopwords e termos de edição não entram no cômputo de tokens.
    /// ("C" e "R" são tokens legítimos — números puros não, senão edições
    /// inflam a similaridade.)
    static func sigTokens(_ s: String) -> Set<String> { Set(sigSequence(s)) }

    /// O resultado e "query" + separador + subtitulo? (titulo principal do
    /// resultado, ate o primeiro separador, tem as mesmas palavras da query)
    /// Marca de edicao do titulo ("2nd Edition", "Third Edition", "3e") como
    /// numero; nil sem marca. Titulos com marcas diferentes sao edicoes
    /// diferentes.
    static func editionTag(_ s: String) -> Int? {
        let words = ["first": 1, "second": 2, "third": 3, "fourth": 4, "fifth": 5, "sixth": 6,
                     "seventh": 7, "eighth": 8]
        let low = s.lowercased()
        if let r = low.range(of: #"\b(\d+)(st|nd|rd|th)?\s*(edition|ed\.?)\b|\b(\d+)e\b"#,
                             options: .regularExpression) {
            return Int(low[r].prefix { $0.isNumber })
        }
        for (w, n) in words where low.range(of: "\\b\(w) edition\\b", options: .regularExpression) != nil {
            return n
        }
        return nil
    }

    static func subtitleFollows(_ query: String, _ result: String) -> Bool {
        var head = result
        for sep in [":", " - ", " – ", " — ", "(", ","] {
            if let r = head.range(of: sep) { head = String(head[..<r.lowerBound]) }
        }
        // o resto marca EDICAO ("Think Java, 2nd Edition" x a 1a): outra
        // edicao, nao subtitulo
        let tail = result.dropFirst(head.count)
        if tail.range(of: #"(?i)\b(\d+(st|nd|rd|th)|\d+e|first|second|third|fourth|fifth|sixth|edition|ed\.)\b"#,
                      options: .regularExpression) != nil { return false }
        return sigSequence(head) == sigSequence(query)
    }

    /// Palavras significativas EM ORDEM — a ordem decide "mesma raiz"
    /// (prefixo), o conjunto sozinho não ("Web Application Security" está
    /// contido em "Grokking Web Application Security", outro livro).
    static func sigSequence(_ s: String) -> [String] {
        let stop: Set<String> = ["the", "a", "an", "and", "or", "of", "to", "in",
                                 "for", "with", "on", "by", "edition", "ed", "vol",
                                 // ordinal por extenso = marca de edição, não conteúdo
                                 "first", "second", "third", "fourth", "fifth",
                                 "sixth", "seventh", "eighth", "ninth", "tenth"]
        return spellSymbols(s)
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
            .split(whereSeparator: { !($0.isLetter || $0.isNumber) })
            .map(String.init)
            .filter { t in
                !stop.contains(t) && !t.allSatisfy(\.isNumber)
                    // ordinais de edição ("2nd", "3rd") não são conteúdo
                    && !["st", "nd", "rd", "th"].contains(String(t.drop(while: \.isNumber)))
            }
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
        // linguagem diferente = livro diferente, por maior que seja o
        // Jaccard ("C++ and Algorithmic Thinking" x "C# and …")
        let langs: Set<String> = ["c", "cplusplus", "csharp", "fsharp", "dotnet"]
        guard q.intersection(langs) == c.intersection(langs) else { return false }
        // mesma raiz = um é PREFIXO do outro (catálogo acrescentou subtítulo
        // no fim). Contido sem ser prefixo — palavra a mais no começo/meio —
        // é outro livro: "Web Application Security" x "Grokking Web
        // Application Security"; "Python Machine Learning" x "Practical
        // Machine Learning with R and Python". Antes subset bastava.
        // um e o titulo principal do outro (antes de ":", ",", " - ", "("):
        // mesmo livro, por maior que seja o subtitulo ("Hacking" x "Hacking,
        // 2nd edition"; "Hands-On Concurrency with Rust" x "…: Confidently
        // build memory-safe…") — antes o subtitulo longo estourava o cap
        if q.count >= 1, editionTag(query) == editionTag(result),
           subtitleFollows(query, result) || subtitleFollows(result, query) { return true }
        let qs = sigSequence(query), cs = sigSequence(result)
        let seqPrefix = cs.starts(with: qs) || qs.starts(with: cs)
        let sameRoot = cand.hasPrefix(wanted) || wanted.hasPrefix(cand) || seqPrefix
        let extras = max(q.subtracting(c).count, c.subtracting(q).count)
        // exceção medida em dado real: título LONGO (≥4 palavras) com UMA
        // a mais/menos no meio é o mesmo livro — "(CKS)" na sigla,
        // "Frontend (Web) Framework". Curto ou 2+ palavras: outro livro
        if !sameRoot, q != c, q.isSubset(of: c) || c.isSubset(of: q),
           !(extras <= 1 && min(q.count, c.count) >= 4) { return false }
        // direcao do excesso separa legítimo de ambíguo:
        //  - query é prefixo literal do resultado (slug curto de URL casa com
        //    qualquer título que comece igual): cap apertado
        //  - resultado é prefixo da query (subtítulo descartado): cap solto
        //  - query curta enterrada no resultado ("a functional approach" em
        //    "Biology, A Functional Approach"): quase nunca é o mesmo livro
        let cap: Int
        // palavra a mais no TITULO PRINCIPAL e outro livro ("Clean Code" x
        // "Clean Code in Python"); depois de ":", " - ", "(" ou "," e
        // subtitulo ("Clean Code: A Handbook…")
        if cand.hasPrefix(wanted) { cap = subtitleFollows(query, result) ? 2 : 0 }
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
        // + ano solto no fim — "X (2024)" / "X, 2024" também vira "X".
        // Repete ate o ponto fixo: "X, 2nd Edition (2024)" precisa
        // tirar o ano primeiro pra edicao chegar no fim da string.
        var base = title
        var prev = ""
        while base != prev {
            prev = base
            base = base.replacingOccurrences(
                of: #"([,\-–—]\s*[^,\-–—]*(edition|\d+\s*/?\s*e(dition)?\.?)|\s+\d+\s*e(d|ition)?\.?)\s*$"#,
                with: "", options: [.regularExpression, .caseInsensitive])
            base = base.replacingOccurrences(
                of: #"[,\s]*\(?(19|20)\d{2}\)?\s*$"#,
                with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespaces)
        }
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

    public static func isValidISBN13(_ s: String) -> Bool {
        // ISBN-13 e so 978/979 — qualquer EAN-13 com checksum valido
        // ("1234567890128") passava e era gravado como ISBN
        let d = s.compactMap(\.wholeNumberValue)
        guard d.count == 13 else { return false }
        guard s.hasPrefix("978") || s.hasPrefix("979") else { return false }
        let sum = d.enumerated().reduce(0) { $0 + $1.element * ($1.offset % 2 == 0 ? 1 : 3) }
        return sum % 10 == 0
    }

    /// Remove traços/espaços e devolve só com checksum válido —
    /// entrada manual e CSV normalizam por aqui antes de gravar.
    /// `isNumber` sem isASCII aceitava dígito fullwidth e "X" no meio.
    public static func normalizeISBN(_ s: String) -> String? {
        let n = s.uppercased().filter {
            $0.isASCII && ($0.isNumber || $0 == "X")
        }
        if n.count == 13, isValidISBN13(n) { return n }
        if n.count == 10, isValidISBN10(n) { return n }
        return nil
    }

    /// ISBN-13 prefixo 978 → ISBN-10 do MESMO registro (determinístico).
    /// Único cross-format seguro: prefixo 979 não tem equivalente.
    public static func isbn10Of13(_ i13: String) -> String? {
        let d = i13.filter { $0.isASCII && $0.isNumber }
        guard d.count == 13, d.hasPrefix("978") else { return nil }
        var sum = 0
        for (i, c) in d.dropFirst(3).prefix(9).enumerated() {
            sum += (c.wholeNumberValue ?? 0) * (10 - i)
        }
        let check = (11 - sum % 11) % 11
        return String(d.dropFirst(3).prefix(9))
            + (check == 10 ? "X" : String(check))
    }

    /// ISBN-10 → ISBN-13 (prefixo 978) — inverso determinístico.
    public static func isbn13Of10(_ i10: String) -> String? {
        let d = i10.uppercased().filter { $0.isASCII && ($0.isNumber || $0 == "X") }
        guard d.count == 10 else { return nil }
        let core = "978" + d.prefix(9)
        var sum = 0
        for (i, c) in core.enumerated() {
            sum += (c.wholeNumberValue ?? 0) * (i % 2 == 0 ? 1 : 3)
        }
        return core + String((10 - sum % 10) % 10)
    }

    /// Igualdade de ISBN ignorando hífens/caso (check digit "X" preservado).
    static func isbnEq(_ a: String, _ b: String) -> Bool {
        // comparação sempre com valor normalizado — entrada manual pode
        // trazer traços/espaços e o match por ISBN ia pro fallback de título
        func norm(_ s: String) -> String {
            s.uppercased().filter { $0.isNumber || $0 == "X" }
        }
        return norm(a) == norm(b) && !norm(a).isEmpty
    }

    public static func isValidISBN10(_ s: String) -> Bool {
        guard s.count == 10 else { return false }
        var sum = 0
        for (i, c) in s.enumerated() {
            let v: Int
            if c == "X" || c == "x" {
                // X é só o check digit (posição 10) — em outra posição o
                // checksum podia fechar por acidente ("00000000X2" %11==0)
                guard i == 9 else { return false }
                v = 10
            } else {
                guard let n = c.wholeNumberValue, c.isASCII else { return false }
                v = n
            }
            sum += v * (10 - i)
        }
        return sum % 11 == 0
    }

    /// Re-tenta o enriquecimento de UM item — botão "Tentar de novo" nas
    /// edições esqueléticas. Mesma cadeia do enrichMissing: ISBN salvo ou da
    /// URL → match exato; senão variantes de título + slug da URL.
    /// Casado → a edição nova absorve o item e a esquelética é podada.
    public func enrichItem(
        _ itemId: Int64,
        fetch: @Sendable (String, String?) async throws -> EditionDraft? = MetadataSources.byTitle(_:payee:),
        isbnFetch: @Sendable (String) async throws -> EditionDraft? = MetadataSources.byISBN,
        pubFetch: @Sendable (String) async -> PublisherMeta.Result
            = PublisherMeta.fetch
    ) async throws -> Bool {
        let ok = try await enrichItemCore(itemId, fetch: fetch,
                                          isbnFetch: isbnFetch,
                                          pubFetch: pubFetch)
        if ok {
            try rebuildFTS()
            _ = await prefetchCovers()
        }
        return ok
    }

    /// Um livro por inteiro, na ordem: edicao (titulo/ISBN), sinopse e
    /// lugar por ISBN, autor/sinopse que faltam na obra, pagina da editora,
    /// capa. Pedido manual ("Tentar de novo"): ignora a espera entre
    /// tentativas. Devolve o que mudou, com a fonte (field_sources), ou
    /// nil se o item nao existe.
    public func enrichBook(
        _ itemId: Int64,
        fetch: @Sendable (String, String?) async throws -> EditionDraft? = MetadataSources.byTitle(_:payee:),
        isbnFetch: @Sendable (String) async throws -> EditionDraft? = MetadataSources.byISBN,
        olFetch: @Sendable (String) async throws -> OpenLibraryData? = OpenLibrary.fetch,
        pubFetch: @Sendable (String) async -> PublisherMeta.Result = PublisherMeta.fetch
    ) async throws -> [FieldSource]? {
        let exists = try await db.read { try Item.fetchOne($0, key: itemId) } != nil
        guard exists else { return nil }
        let before = Set(try fieldSources(itemId: itemId).map { "\($0.field)|\($0.source)|\($0.at)" })

        // 1. edicao (acha/confere; preenche o esqueleto; pagina da editora se nada)
        _ = try await enrichItemCore(itemId, fetch: fetch, isbnFetch: isbnFetch,
                                     olFetch: olFetch, pubFetch: pubFetch)

        // 2. sinopse/lugar/sumario pelo ISBN da edicao
        struct Ed { var id: Int64; var wid: Int64; var isbn: String?; var needDesc: Bool; var needOL: Bool }
        let ed: Ed? = try await db.read { d in
            try Row.fetchOne(d, sql: """
                SELECT e.id, e.work_id, COALESCE(NULLIF(e.isbn13,''), e.isbn10) AS isbn,
                       (\(Self.needDescCond)) AS need_desc, (\(Self.needOLCond)) AS need_ol
                FROM items i JOIN editions e ON e.id = i.edition_id
                JOIN works w ON w.id = e.work_id WHERE i.id = ?
                """, arguments: [itemId])
            .map { Ed(id: $0["id"], wid: $0["work_id"], isbn: $0["isbn"],
                      needDesc: $0["need_desc"], needOL: $0["need_ol"]) }
        }
        if let ed, let isbn = ed.isbn, !isbn.isEmpty, ed.needDesc || ed.needOL {
            _ = try await enrichOneEdition(id: ed.id, workId: ed.wid, isbn: isbn,
                                           needDesc: ed.needDesc, needOL: ed.needOL,
                                           isbnFetch: isbnFetch, olFetch: olFetch)
        }

        // 3. autor/sinopse que ainda faltam na obra
        if let ed {
            _ = try await fillMissingWorkData(onlyWork: ed.wid, isbnFetch: isbnFetch, titleFetch: fetch)
        }

        // 4. pagina da editora (capa/sinopse oficiais, so o que falta)
        _ = await tryPublisherPage(itemId, pubFetch: pubFetch)

        // 5. capa e indice de busca
        _ = try backfillCovers()
        try rebuildFTS()

        let after = try fieldSources(itemId: itemId)
        return after.filter { !before.contains("\($0.field)|\($0.source)|\($0.at)") }
    }

    /// Núcleo do re-enriquecimento sem rebuild de FTS nem prefetch — pra laços
    /// em lote (o chamador reconstrói o índice e baixa capas uma vez no fim).
    @discardableResult
    public func enrichItemCore(
        _ itemId: Int64,
        fetch: @Sendable (String, String?) async throws -> EditionDraft? = MetadataSources.byTitle(_:payee:),
        isbnFetch: @Sendable (String) async throws -> EditionDraft? = MetadataSources.byISBN,
        olFetch: @Sendable (String) async throws -> OpenLibraryData? = OpenLibrary.fetch,
        pubFetch: @Sendable (String) async -> PublisherMeta.Result
            = PublisherMeta.fetch
    ) async throws -> Bool {
        guard let item = try await db.read({ d in
            try Item.fetchOne(d, key: itemId)
        }) else { return false }
        let storedISBN = try await db.read { d in
            try String.fetchOne(d, sql: """
                SELECT COALESCE(NULLIF(isbn13,''), NULLIF(isbn10,'')) FROM editions e
                JOIN items i ON i.edition_id = e.id WHERE i.id = ?
                """, arguments: [itemId])
        }
        // ISBN gravado pode ter vindo de um casamento ERRADO — reusar sem
        // conferir repetia o erro pra sempre (findDraft confere). Item de
        // 2ª+ edição nem tenta o gravado: a busca antiga só achava a 1ª; vai
        // pro título + fitEdition (sem ISBN > ISBN errado).
        let isbn = Self.isbnInExtras(item.extras)
            ?? ((Self.edition(name: item.remoteName, machine: item.machineName) ?? 1) < 2
                ? storedISBN : nil)
        var draft: EditionDraft?
        switch try await findDraft(for: item, isbn: isbn, fetch: fetch, isbnFetch: isbnFetch) {
        case .found(let d): draft = d
        case .notFound: draft = nil
        // "tentar de novo" manual: fonte fora do ar é o recado, não "sem resultado"
        case .unreachable: throw MetadataSources.Unreachable()
        }
        guard var normalizedDraft = draft else {
            // sem match GB/OL a página da editora ainda pode render
            // capa/sinopse — o resultado conta pro lote: gravar algo e
            // reportar "Sem resultados" era resposta contraditória
            return await tryPublisherPage(itemId, pubFetch: pubFetch)
        }
        // o UPDATE de preenchimento abaixo usa o draft cru — normaliza
        // antes que um ISBN malformado chegue ao SQL
        normalizedDraft.normalize(payee: Self.payeeInExtras(item.extras))
        let resolved = normalizedDraft
        // durante os awaits de rede o usuário pode ter movido/desvinculado
        // o item — aborta em vez de desfazer a correção manual
        let cur = try await db.read { try Item.fetchOne($0, key: itemId) }
        guard let cur, cur.editionId == item.editionId else { return false }
        // NUNCA rebaixar: edição atual com ISBN e do MESMO livro não é
        // trocada por resultado sem ISBN. apply() religa o item e o
        // pruneOrphans APAGA a edição antiga (ISBN, sinopse, capa) — foi
        // assim que um re-enrich com o Google sem cota destruiu 96 ISBNs.
        // Ligação a OUTRO livro (C++ → C#) continua podendo ser trocada.
        if let storedISBN, !storedISBN.isEmpty,
           resolved.isbn13 == nil, resolved.isbn10 == nil,
           let curTitle = try await db.read({ d in
               try String.fetchOne(d, sql: """
                   SELECT w.title FROM items i JOIN editions e ON e.id=i.edition_id
                   JOIN works w ON w.id=e.work_id WHERE i.id=?
                   """, arguments: [itemId])
           }) {
            var current = EditionDraft()
            current.title = curTitle; current.isbn13 = storedISBN
            if Self.isSameBook(current, as: item) {
                Log.write("enrich", "item \(itemId): mantém edição com ISBN \(storedISBN) — resultado novo sem ISBN")
                // mesmo livro: a edicao fica, mas a sinopse que veio nao se
                // perde — so preenche obra ainda sem sinopse
                var kept = false
                if let desc = resolved.description, !desc.isEmpty {
                    kept = try await db.write { d in
                        try Self.setSource(d, resolved.source)
                        try d.execute(sql: """
                            UPDATE works SET description = ?
                            WHERE id = (SELECT e.work_id FROM items i JOIN editions e
                                        ON e.id = i.edition_id WHERE i.id = ?)
                              AND COALESCE(description,'') = ''
                            """, arguments: [desc, itemId])
                        return d.changesCount > 0
                    }
                }
                let page = await tryPublisherPage(itemId, pubFetch: pubFetch)
                return kept || page
            }
        }
        // edicao CORRIGIDA A MAO (proveniencia manual): nao e trocada — o
        // apply religava o item e a poda apagava a edicao com as correcoes.
        // O que a fonte trouxe vira candidato e o refinamento decide (manual
        // vence o que ele corrigiu; o resto pode ser preenchido)
        if let eid = cur.editionId, let manual = try await db.read({ d in
            try Row.fetchOne(d, sql: """
                SELECT e.work_id AS wid,
                       EXISTS(SELECT 1 FROM field_sources fs WHERE fs.source LIKE '%manual%'
                              AND ((fs.subject='edition' AND fs.subject_id=e.id)
                                OR (fs.subject='work' AND fs.subject_id=e.work_id))) AS m
                FROM editions e WHERE e.id = ?
                """, arguments: [eid]).map { ($0["wid"] as Int64, $0["m"] as Bool) }
        }), manual.1 {
            try recordCandidates(editionId: eid, workId: manual.0, from: resolved,
                                 source: resolved.source.isEmpty ? "desconhecida" : resolved.source)
            try seedLocalCandidates(editionIds: [eid])
            try refine(editionId: eid)
            Log.write("enrich", "item \(itemId): edição corrigida à mão mantida; resultado novo vira candidato")
            return await tryPublisherPage(itemId, pubFetch: pubFetch)
        }
        try apply(resolved, to: item)
        try await db.write { d in
            try Self.setSource(d, resolved.source)
            // casou com a própria esquelética (mesmo ISBN)? preenche os
            // campos que faltam e desmarca — senão fica "resolvida" sem dados
            try d.execute(sql: """
                UPDATE editions SET
                  -- par de ISBN só INTEIRO e de uma fonte: preencher cada
                  -- metade separado juntava produtos diferentes (148 edições
                  -- com ISBN-10 de uma edição e ISBN-13 de outra)
                  isbn13=CASE WHEN COALESCE(isbn13,'')='' AND COALESCE(isbn10,'')=''
                              THEN ? ELSE isbn13 END,
                  isbn10=CASE WHEN COALESCE(isbn13,'')='' AND COALESCE(isbn10,'')=''
                              THEN ? ELSE isbn10 END,
                  publisher=COALESCE(NULLIF(publisher,''),?),
                  pub_date=COALESCE(NULLIF(pub_date,''),?),
                  pages=COALESCE(pages,?),
                  place=COALESCE(NULLIF(place,''),?),
                  -- a fonte real (google/openlibrary/apple) substitui
                  -- humble_payload: o link "Fonte" do detalhe apontava errado
                  extras=json_set(json_remove(COALESCE(extras,'{}'),'$.skeleton'),
                    '$.source', COALESCE(NULLIF(?,''), json_extract(extras,'$.source')),
                    '$.source_id', COALESCE(?, json_extract(extras,'$.source_id')))
                WHERE id=(SELECT edition_id FROM items WHERE id=?)
                  AND json_extract(extras,'$.skeleton') = 1
                """, arguments: [resolved.isbn13, resolved.isbn10,
                               resolved.publisher, resolved.pubDate,
                               resolved.pages, resolved.place,
                               resolved.source, resolved.sourceId, itemId])
            try Self.pruneOrphans(d)
        }
        // mesma profundidade da passada em lote — o draft já veio de graça;
        // o registro /isbn/ do OL cobre sinopse/lugar/sumário que faltam.
        // Sem isso o retry manual deixa o item mais pobre que a passada diária.
        if let link = try await db.read({ d in
            try Row.fetchOne(d, sql: """
                SELECT e.id AS eid, e.work_id AS wid,
                       COALESCE(NULLIF(e.isbn13,''), NULLIF(e.isbn10,'')) AS isbn
                FROM items i JOIN editions e ON e.id = i.edition_id
                WHERE i.id = ?
                """, arguments: [itemId])
            .map { ($0["eid"] as Int64, $0["wid"] as Int64,
                    $0["isbn"] as String?) }
        }), let isbn = link.2, !isbn.isEmpty {
            do {
                _ = try await enrichOneEdition(
                    id: link.0, workId: link.1, isbn: isbn,
                    needDesc: true, needOL: true, prefetched: resolved,
                    isbnFetch: isbnFetch, olFetch: olFetch)
            } catch {
                // a edicao ja foi gravada; so sinopse/sumario ficam pra depois
                Log.write("enrich", "sinopse/sumario do item \(itemId) falhou: \(error)")
            }
        }
        // último backend também no retry manual — a página da editora
        // (extras.url do payload) cobre capa/sinopse que GB e OL não têm
        _ = await tryPublisherPage(itemId, pubFetch: pubFetch)
        return true
    }

    /// Página da editora do item (extras.url do payload) — capa e sinopse
    /// oficiais. Roda quando a edição ainda está sem um dos dois.
    @discardableResult
    private func tryPublisherPage(
        _ itemId: Int64,
        pubFetch: @Sendable (String) async -> PublisherMeta.Result
            = PublisherMeta.fetch
    ) async -> Bool {
        let row: (eid: Int64, wid: Int64, url: String?, cover: String, wdesc: String)?
        do {
            // respeita a espera do registro de buscas: cada "Completar
            // pendentes" contava mais uma tentativa e empurrava 33 edicoes
            // para 2027 (14/10)
            row = try await db.read({ d in
            try Row.fetchOne(d, sql: """
                SELECT e.id AS eid, e.work_id AS wid,
                       json_extract(i.extras,'$.url') AS url,
                       COALESCE(NULLIF(e.isbn13,''), NULLIF(e.isbn10,'')) AS isbn,
                       COALESCE(json_extract(e.extras,'$.cover'),'') AS cover,
                       (SELECT COALESCE(w.description,'') FROM works w
                        WHERE w.id = e.work_id) AS wdesc
                FROM items i JOIN editions e ON e.id = i.edition_id
                WHERE i.id = ?
                  AND \(Self.dueSQL(subject: "edition", id: "e.id", step: .publisher))
                """, arguments: [itemId])
            .map { r in
                let isbn: String? = r["isbn"]
                let raw: String? = r["url"]
                return (eid: r["eid"] as Int64, wid: r["wid"] as Int64,
                        url: raw.flatMap { PublisherMeta.usableURL($0, isbn: isbn) },
                        cover: r["cover"] as String,
                        wdesc: r["wdesc"] as String)
            }
            })
        } catch {
            // leitura que falha nao e "sem pagina": registra
            Log.write("enrich", "ler item \(itemId) pra pagina da editora falhou: \(error)")
            return false
        }
        guard let pub = row, let url = pub.url, !url.isEmpty,
              pub.cover.isEmpty || pub.wdesc.isEmpty else { return false }
        let m = await pubFetch(url)
        do {
            try await db.write { d in
                try applyPublisherMeta(m, eid: pub.eid, wid: pub.wid, d: d)
            }
        } catch {
            // buscou e nao gravou: tem que aparecer, nao sumir calado
            Log.write("enrich", "gravar pagina da editora falhou (item \(itemId)): \(error)")
            return false
        }
        return m.cover != nil || m.description != nil
    }

    /// Pipeline completo: GB→OL por item, edições esqueléticas pro resto,
    /// upgrade de esqueléticas, metadados por ISBN (descrição + lugar +
    /// sumário num fetch só por edição), capas. Toda rede pelo RateGate;
    /// esqueleto e metadado tentados no máximo 1× a cada 30 dias.
    /// `progress` (opcional) anuncia cada fase — a status bar mostra em
    /// que pé o pipeline está em vez de um spinner mudo por minutos.
    public func enrichAll(
        progress: (@Sendable (String) -> Void)? = nil
    ) async throws -> (r: EnrichResult, covers: Int,
                       openLibrary: Int,
                       descriptions: Int) {
        progress?("Buscando metadados (GB/OpenLibrary)…")
        let r = try await enrichMissing()
        progress?("Criando edições esqueléticas…")
        _ = try createSkeletalEditions()
        _ = try await backfillItemIcons()
        progress?("Atualizando edições esqueléticas…")
        _ = try await upgradeSkeletalEditions()
        // o proprio arquivo (OPF da editora, ISBN impresso): sem rede e o
        // mais confiavel — antes das buscas por ISBN, que usam o que ele achar
        progress?("Lendo os arquivos dos livros…")
        _ = try await enrichFromLocalFiles()
        progress?("Sinopses e sumários por ISBN…")
        let meta = try await metaPass(.combined, isbnFetch: MetadataSources.byISBN, olFetch: OpenLibrary.fetch)
        progress?("Autores e sinopses faltantes…")
        _ = try await fillMissingWorkData()
        progress?("Páginas das editoras…")
        _ = try await publisherPass()
        // todas as fontes por ISBN (Google, OpenLibrary, Amazon, CBL) para um
        // lote de livros, e o visivel passa a ser o que elas concordam —
        // uma fonte sozinha com erro (titulo de trabalho do OL) nao decide
        progress?("Conferindo em várias fontes…")
        _ = try await corroborate(limit: 40, progress: progress)
        progress?("Refinando dados entre fontes…")
        _ = try refineAll()
        // a conferencia/refino trazem autor e a sinopse pode ter chegado nesta
        // rodada: o esqueleto que ficou completo sai de pendente ja, nao amanha
        let done = try await promoteCompleteSkeletons()
        if done > 0 { Log.write("enrich", "\(done) livro(s) completados nesta rodada saíram de pendentes") }
        // capa do proprio livro (alta resolucao) vence as da web, menos a
        // escolhida a mao — no fim, depois de toda fonte que traz capa
        progress?("Capas dos arquivos…")
        let bookCovers = try await preferFileCovers()
        progress?("Baixando capas…")
        let covers = try backfillCovers() + bookCovers
            + (await prefetchCovers())
        // volume por host no log — antes nenhuma chamada nem 429 aparecia
        Log.write("rate", await RateGate.shared.summary())
        return (r, covers, meta.ol, meta.descriptions)
    }

    /// Quarto backend: a página da própria editora (extras.url do payload).
    /// og:image costuma trazer a capa oficial em resolução melhor que
    /// GB/OL; og:description é a sinopse oficial — usada só quando nenhuma
    /// das outras fontes cobriu. Um fetch por item, bounded por passada.
    @discardableResult
    public func publisherPass(
        limit: Int = 30,
        fetch: @Sendable (String) async -> PublisherMeta.Result
            = PublisherMeta.fetch
    ) async throws -> Int {
        try await resetBrokenPublisherLookups()
        let rows: [(eid: Int64, wid: Int64, url: String)] = try await db.read { d in
            try Row.fetchAll(d, sql: """
                SELECT e.id AS eid, e.work_id AS wid,
                       -- MIN(): sem agregado o SQLite escolhe a url de
                       -- uma copia arbitraria — imprevisivel entre runs
                       MIN(json_extract(i.extras,'$.url')) AS url,
                       COALESCE(NULLIF(e.isbn13,''), NULLIF(e.isbn10,'')) AS isbn
                FROM items i JOIN editions e ON e.id = i.edition_id
                WHERE (COALESCE(json_extract(e.extras,'$.cover'),'') = ''
                       OR (SELECT COALESCE(w.description,'') FROM works w
                            WHERE w.id = e.work_id) = '')
                  AND json_extract(i.extras,'$.url') IS NOT NULL
                  AND \(Self.dueSQL(subject: "edition", id: "e.id", step: .publisher))
                GROUP BY e.id -- copias da mesma edicao nao queimam
                              -- tentativas: o registro e POR edicao
                ORDER BY RANDOM() LIMIT ?
                """, arguments: [limit])
            .compactMap { r in
                guard let eid = r["eid"] as? Int64,
                      let wid = r["wid"] as? Int64,
                      let raw = r["url"] as? String,
                      let url = PublisherMeta.usableURL(raw, isbn: r["isbn"] as? String)
                else { return nil }
                return (eid, wid, url)
            }
        }
        var n = 0
        for r in rows {
            if Task.isCancelled { break }
            let m = await fetch(r.2)
            // cancelamento nao e falha da editora — nao registra busca
            if Task.isCancelled { break }
            try await db.write { d in
                try applyPublisherMeta(m, eid: r.0, wid: r.1, d: d)
            }
            if m.cover != nil || m.description != nil { n += 1 }
            try? await Task.sleep(for: .milliseconds(300))
        }
        if n > 0 { Log.write("enrich", "publisherPass: \(n) itens via página da editora") }
        return n
    }

    /// Uma vez: apaga o registro de buscas da pagina da editora gravado
    /// antes de 14/10 — "nunca mais" por ter buscado so a home do site, e
    /// esperas infladas pelo retry por item que ignorava o registro.
    static let publisherResetKey = "maint.publisherLookupsReset"
    func resetBrokenPublisherLookups() async throws {
        guard PrefStore.shared.get(Self.publisherResetKey, as: Bool.self) != true else { return }
        let n = try await db.write { d in
            try d.execute(sql: "DELETE FROM lookups WHERE step = ?",
                          arguments: [LookupStep.publisher.rawValue])
            return d.changesCount
        }
        PrefStore.shared.set(Self.publisherResetKey, true)
        if n > 0 { Log.write("enrich", "páginas de editora: \(n) esperas antigas apagadas (uma vez)") }
    }

    /// Escreve capa/sinopse vindas da página da editora — compartilhado
    /// entre a passada em lote e o retry individual de um item.
    /// "nunca mais" só quando a página respondeu (reached).
    nonisolated private func applyPublisherMeta(_ m: PublisherMeta.Result,
                                                eid: Int64, wid: Int64,
                                                d: Database) throws {
        try Self.setSource(d, "página da editora")
        if let cover = m.cover {
            try d.execute(sql: """
                UPDATE editions SET extras = json_set(
                    COALESCE(extras,'{}'),'$.cover',?)
                WHERE id=?
                  AND COALESCE(json_extract(extras,'$.cover'),'') = ''
                """, arguments: [cover, eid])
            // candidata registrada sempre — selecionada so quando a
            // edicao nao tinha capa (o UPDATE acima decidiu)
            try CoverStore.registerCover(d, editionId: eid,
                                         source: "publisher", url: cover,
                                         selected: d.changesCount > 0)
        }
        if let desc = m.description, !desc.isEmpty {
            try d.execute(sql: """
                UPDATE works SET description=?
                WHERE id=? AND COALESCE(description,'')=''
                """, arguments: [desc, wid])
        }
        // dados de edicao so onde falta; ISBN como par (ver enrichItemCore)
        try d.execute(sql: """
            UPDATE editions SET
              isbn13=CASE WHEN COALESCE(isbn13,'')='' AND COALESCE(isbn10,'')=''
                          THEN ? ELSE isbn13 END,
              isbn10=CASE WHEN COALESCE(isbn13,'')='' AND COALESCE(isbn10,'')=''
                          THEN ? ELSE isbn10 END,
              publisher=COALESCE(NULLIF(publisher,''),?),
              pub_date=COALESCE(NULLIF(pub_date,''),?),
              pages=COALESCE(pages,?)
            WHERE id=?
            """, arguments: [m.isbn13, m.isbn13.flatMap(LibraryDatabase.isbn10Of13),
                             m.publisher, m.pubDate, m.pages, eid])
        try Self.addEditionISBNs(d, editionId: eid, m.isbns.map { ($0.isbn, $0.kind, nil) },
                                 source: "página da editora")
        let hasAuthors = try Int.fetchOne(d, sql: """
            SELECT count(*) FROM work_authors WHERE work_id=? AND role='author'
            """, arguments: [wid]) ?? 0 > 0
        for (i, name) in m.authors.enumerated() where !hasAuthors {
            try d.execute(sql: "INSERT OR IGNORE INTO authors(name) VALUES(?)", arguments: [name])
            try d.execute(sql: """
                INSERT OR IGNORE INTO work_authors(work_id,author_id,role,position)
                SELECT ?, id, 'author', ? FROM authors WHERE name=?
                """, arguments: [wid, i, name])
        }
        // pagina respondeu (200 ou URL morta) → ja temos o que ela tem,
        // nunca mais. Sem resposta (bloqueio, rede) → espera crescente
        try Self.noteMiss(d, subject: "edition", id: eid, step: .publisher,
                          permanent: m.reached)
    }

    /// Itens sem match externo viram edição "esquelética" com o que o payload
    /// já traz (payee → editora, ISBN validado da URL). Sem isso, cópias do
    /// mesmo título em bundles diferentes ficam soltas fora do dedup.
    /// extras.skeleton=1 marca pra upgrade quando as fontes voltarem.
    /// Re-rodável e idempotente.
    @discardableResult
    public func createSkeletalEditions() throws -> Int {
        try withSource("humble") { try createSkeletalEditionsUntagged() }
    }

    private func createSkeletalEditionsUntagged() throws -> Int {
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
            // ISBN/payee diferente dentro do mesmo título = edições
            // distintas da MESMA obra — não herda o ISBN do primeiro item
            // pra edição de outro formato/região
            var subgroups: [String: [Item]] = [:]
            for it in group {
                let key = (Self.isbnInExtras(it.extras) ?? "")
                    + "|" + (Self.payeeInExtras(it.extras) ?? "")
                subgroups[key, default: []].append(it)
            }
            for (_, sub) in subgroups {
                guard let first = sub.first else { continue }
                let payee = Self.payeeInExtras(first.extras)
                var isbn = Self.isbnInExtras(first.extras)
                let workId = try upsertWork(title: first.remoteName, subtitle: nil,
                                            language: nil, description: nil, publisher: payee)
                // ISBN da URL do Humble nao e conferido (as vezes e de outro
                // livro). Ja sendo de edicao de OUTRA obra, esta contradito:
                // sem ele, o item nao e ligado ao livro errado e segue
                // pendente pro enriquecimento, que confere titulo
                // qualquer edicao, impressa inclusive: editionId (abaixo) casa
                // ISBN sem olhar o tipo
                if let i = isbn, try db.read({ d in
                    try Bool.fetchOne(d, sql: """
                        SELECT EXISTS(SELECT 1 FROM editions
                                      WHERE ((isbn13<>'' AND isbn13=?) OR (isbn10<>'' AND isbn10=?)
                                             OR id IN (SELECT edition_id FROM edition_isbns WHERE isbn13 = ?))
                                        AND work_id <> ?)
                        """, arguments: [i, i, Self.isbn13Normalized(i), workId]) ?? false
                }) {
                    Log.write("enrich", "ISBN \(i) da URL de \"\(first.remoteName)\" é de outra obra — ignorado")
                    isbn = nil
                }
                var extrasDict: [String: Any] = ["source": "humble_payload",
                                                 "skeleton": 1,
                                                 "source_id": first.machineName]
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
                    // a capa entrava so em extras.cover, fora do registro
                    // edition_covers — o seletor e a auditoria nao a viam
                    if let icon = extrasDict["cover"] as? String {
                        try db.write { d in
                            try CoverStore.registerCover(d, editionId: eid,
                                                         source: "humble",
                                                         url: icon, selected: true)
                        }
                    }
                }
                for item in sub {
                    guard let itemId = item.id else { continue }
                    try linkItem(itemId, toEdition: eid)
                }
                created += 1
            }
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
            if Task.isCancelled { break }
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
                                  LIKE '%covers.openlibrary.org/b/isbn/%')
                        """, arguments: [icon, pid, machine])
                    let changed = Int(d.changesCount)
                    // onde o icon venceu, vira a versao selecionada
                    try d.execute(sql: """
                        INSERT OR IGNORE INTO
                            edition_covers(edition_id,source,url,selected)
                        SELECT edition_id, 'humble', ?, 1 FROM items
                        WHERE purchase_id=? AND machine_name=?
                          AND edition_id IS NOT NULL
                          AND edition_id IN (SELECT id FROM editions WHERE
                            COALESCE(json_extract(extras,'$.cover'),'') = ?)
                        """, arguments: [icon, pid, machine, icon])
                    // OR IGNORE nao toca linha existente — reforca o flag
                    try d.execute(sql: """
                        UPDATE edition_covers SET selected = (url = ?)
                        WHERE edition_id IN (SELECT id FROM editions WHERE
                            COALESCE(json_extract(extras,'$.cover'),'') = ?)
                        """, arguments: [icon, icon])
                    return changed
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

    /// Chave de comparacao de autor: sem acento, caixa, espaco e pontuacao
    /// ("Mikko Hyppönen" = "Mikko Hypponen", "J P Vossen" = "JP Vossen").
    static func authorKey(_ name: String) -> String {
        // palavras separadas: sem separador, "Ann A. Smith" virava a mesma
        // chave de "Anna Smith" e dois autores diferentes eram fundidos
        // (revisao codex, 14/10). So acento/caixa/pontuacao igualam.
        name.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .joined(separator: " ")
    }

    /// Junta autores que so diferem em acento/caixa/espaco: cada fonte
    /// grafava de um jeito e a mesma obra chegava a ter os dois (14/10).
    /// Fica a grafia com acento (a correta); sem acento, a mais usada.
    /// Nada se perde: as ligacoes obra-autor passam para o que fica.
    @discardableResult
    public func mergeFoldedAuthors() async throws -> Int {
        let changes = try await db.write { d -> (Int, Int) in
            let rows = try Row.fetchAll(d, sql: """
                SELECT a.id, a.name, (SELECT COUNT(*) FROM work_authors wa
                                      WHERE wa.author_id = a.id) AS uses
                FROM authors a ORDER BY a.id
                """)
            var groups: [String: [(id: Int64, name: String, uses: Int)]] = [:]
            var renamed = 0
            for r in rows {
                var name: String = r["name"]
                // fonte que manda "Rafa&#322; &#346;widzi&#324;ski": o nome
                // vira o decodificado (e junta com o certo, se ja existir)
                let decoded = HTMLEntities.decode(name)
                if decoded != name {
                    let id: Int64 = r["id"]
                    let clash = try Bool.fetchOne(d, sql: "SELECT 1 FROM authors WHERE name = ?",
                                                  arguments: [decoded]) ?? false
                    if !clash {
                        try d.execute(sql: "UPDATE authors SET name = ? WHERE id = ?", arguments: [decoded, id])
                        name = decoded
                        renamed += 1
                    }
                }
                groups[Self.authorKey(decoded), default: []].append((r["id"], name, r["uses"]))
            }
            if renamed > 0 { Log.write("enrich", "\(renamed) autor(es) com entidade HTML decodificados") }
            var merged = 0
            for (key, g) in groups where g.count > 1 && !key.isEmpty {
                let keep = g.max { a, b in
                    let ae = HTMLEntities.decode(a.name) != a.name
                    let be = HTMLEntities.decode(b.name) != b.name
                    if ae != be { return ae }               // com entidade perde
                    let ax = a.name.unicodeScalars.contains { !$0.isASCII }
                    let bx = b.name.unicodeScalars.contains { !$0.isASCII }
                    if ax != bx { return !ax }          // com acento vence
                    if a.uses != b.uses { return a.uses < b.uses }
                    return a.id > b.id                  // empate: o mais antigo
                }!
                for dup in g where dup.id != keep.id {
                    // a troca dispara o registro de origem do autor e apagava
                    // "mescla manual" (o refino podia sobrescrever a correcao):
                    // guarda a origem das obras afetadas e devolve no fim
                    let saved = try Row.fetchAll(d, sql: """
                        SELECT subject_id, source, at FROM field_sources
                        WHERE subject = 'work' AND field = 'autor'
                          AND subject_id IN (SELECT work_id FROM work_authors WHERE author_id IN (?, ?))
                        """, arguments: [dup.id, keep.id])
                    defer {
                        for r in saved {
                            try? d.execute(sql: """
                                INSERT INTO field_sources(subject, subject_id, field, source, at)
                                VALUES('work', ?, 'autor', ?, ?)
                                ON CONFLICT(subject, subject_id, field) DO UPDATE SET source = excluded.source, at = excluded.at
                                """, arguments: [r["subject_id"] as Int64, r["source"] as String, r["at"] as String])
                        }
                    }
                    // INSERT OR IGNORE: obra que ja tinha os dois nao duplica
                    try d.execute(sql: """
                        INSERT OR IGNORE INTO work_authors(work_id, author_id, role, position)
                        SELECT work_id, ?, role, position FROM work_authors WHERE author_id = ?
                        """, arguments: [keep.id, dup.id])
                    try d.execute(sql: "DELETE FROM work_authors WHERE author_id = ?", arguments: [dup.id])
                    try d.execute(sql: "DELETE FROM authors WHERE id = ?", arguments: [dup.id])
                    merged += 1
                }
            }
            if merged > 0 { Log.write("enrich", "\(merged) autor(es) repetido(s) por acento/caixa juntados") }
            return (merged, renamed)
        }
        // nome do autor mudou: sem reindexar, buscar "Świdziński" nao achava
        // o livro (revisao codex, 15/10)
        if changes.0 + changes.1 > 0 { try rebuildFTS() }
        return changes.0
    }

    /// Esqueleto que JA tem ISBN, autor e sinopse (vindos do payload do
    /// Humble, da pagina da editora ou do arquivo local) deixa de ser
    /// esqueleto: so o upgrade pela cadeia limpava a marca, e com o Google
    /// fora ele terminava em Unreachable — 29 livros completos seguiam
    /// "pendentes" para sempre (14/10). Sem rede.
    @discardableResult
    public func promoteCompleteSkeletons() async throws -> Int {
        try await db.write { d in
            try d.execute(sql: """
                UPDATE editions SET extras = json_remove(extras, '$.skeleton')
                WHERE json_extract(extras, '$.skeleton') = 1
                  AND COALESCE(NULLIF(isbn13,''), NULLIF(isbn10,'')) IS NOT NULL
                  AND COALESCE((SELECT description FROM works w WHERE w.id = editions.work_id),'') <> ''
                  AND EXISTS (SELECT 1 FROM work_authors wa WHERE wa.work_id = editions.work_id)
                """)
            return d.changesCount
        }
    }

    /// Esqueléticas com ISBN salvo ganham os metadados completos quando uma
    /// fonte passa a indexá-las (Packt novos → GB após reset de quota). Sem
    /// ISBN, tenta variantes de título. Desmarca skeleton ao casar.
    @discardableResult
    public func upgradeSkeletalEditions(
        limit: Int = 50,
        fetch: @Sendable (String, String?) async throws -> EditionDraft? = MetadataSources.byTitle(_:payee:),
        isbnFetch: @Sendable (String) async throws -> EditionDraft? = MetadataSources.byISBN
    ) async throws -> Int {
        try await mergeFoldedAuthors()
        let promoted = try await promoteCompleteSkeletons()
        if promoted > 0 { Log.write("enrich", "\(promoted) livro(s) já completos saíram de pendentes") }
        struct E: Sendable { var id: Int64; var title: String; var isbn: String?; var item: Item }
        var upgraded = 0
        var cursor: Int64 = 0
        // Antes: TODOS os esqueletos re-tentados em TODA rodada diária
        // (130 × GB+OL × variantes), e qualquer resultado aceito — inclusive
        // relinkItems, que APAGA o esqueleto. Agora: re-tentativa pelo
        // registro de buscas (espera crescente), resultado validado.
        while true {
            let after = cursor
            let eds = try await db.read { d in
                try Row.fetchAll(d, sql: """
                    SELECT e.id, w.title, COALESCE(NULLIF(e.isbn13,''), NULLIF(e.isbn10,'')) AS isbn,
                           i.id AS iid, i.purchase_id, i.remote_name,
                           i.machine_name, i.extras AS iextras
                    FROM editions e
                    JOIN works w ON w.id=e.work_id
                    JOIN items i ON i.id = (SELECT MIN(id) FROM items
                                            WHERE edition_id = e.id)
                    WHERE e.id > ?
                      AND COALESCE(json_extract(COALESCE(e.extras,'{}'),'$.skeleton'),0) = 1
                      AND \(Self.dueSQL(subject: "edition", id: "e.id", step: .skeletonUpgrade))
                      -- jogo/oferta nao e livro: buscar "livro" pra ele
                      -- so podia trazer metadado de outra coisa
                      AND \(Self.isBookSQL(item: "i"))
                    ORDER BY e.id LIMIT ?
                    """, arguments: [after, limit])
                .map { r in
                    var it = Item(purchaseId: r["purchase_id"], remoteName: r["remote_name"],
                                  machineName: r["machine_name"], extras: r["iextras"])
                    it.id = r["iid"]
                    return E(id: r["id"], title: r["title"], isbn: r["isbn"], item: it)
                }
            }
            if eds.isEmpty { break }
            for e in eds {
                if Task.isCancelled { break }
                cursor = max(cursor, e.id)
                // ISBN do esqueleto vem da URL da Humble — que erra (Docker
                // Workshop no lugar de Azure): findDraft confere o livro
                var draft: EditionDraft?
                do {
                    switch try await findDraft(for: e.item, isbn: e.isbn,
                                               fetch: fetch, isbnFetch: isbnFetch) {
                    case .found(let d): draft = d
                    // nenhuma fonte respondeu: nao marca "tentado"
                    case .unreachable: continue
                    case .notFound:
                        try await db.write { d in
                            try Self.noteMiss(d, subject: "edition", id: e.id,
                                              step: .skeletonUpgrade)
                        }
                    }
                } catch is RateGate.Blocked {
                    // antes engolido: seguia batendo na fonte barrada pelo
                    // resto dos esqueletos. Para; a proxima rodada retoma
                    Log.write("enrich", "upgradeSkeletalEditions parou: \(await RateGate.shared.summary())")
                    return upgraded
                } catch is CancellationError {
                    return upgraded
                } catch {
                    Log.write("enrich", "esqueleto \(e.id): \(error)")
                    continue
                }
                if var d = draft {
                    // este caminho nao passa pelo apply() — normaliza aqui
                    // ou um ISBN cru de API vai direto pro UPDATE
                    d.normalize(payee: Self.payeeInExtras(e.item.extras))
                    let d = d // let: o db.write abaixo captura o draft
                    // ISBN do draft pode já existir em outra edição → funde
                    // em vez de criar duplicata e quebrar o dedup
                    if let dup = try editionIdByISBN(isbn13: d.isbn13,
                                                     isbn10: d.isbn10),
                       dup != e.id {
                        try relinkItems(fromEdition: e.id, to: dup)
                        try mergeEditionData(dup, cover: d.cover, toc: d.toc,
                                             place: d.place,
                                             categories: d.categories,
                                             sourceId: d.sourceId,
                                             source: d.source)
                        try await db.write { try Self.addDraftISBNs($0, editionId: dup, d) }
                        upgraded += 1
                        try? await Task.sleep(for: .milliseconds(300))
                        continue
                    }
                    let did = try await db.write { db -> Bool in
                        try Self.setSource(db, d.source)
                        // edicao pode ter sido podada (item/compra apagado)
                        // durante o await de rede — pula em vez de crashar
                        guard let workId = try Int64.fetchOne(db, sql:
                            "SELECT work_id FROM editions WHERE id=?",
                            arguments: [e.id]) else { return false }
                        try db.execute(sql: """
                            UPDATE editions SET
                              -- par inteiro de uma fonte (ver enrichItemCore)
                              isbn13=CASE WHEN COALESCE(isbn13,'')='' AND COALESCE(isbn10,'')=''
                                          THEN ? ELSE isbn13 END,
                              isbn10=CASE WHEN COALESCE(isbn13,'')='' AND COALESCE(isbn10,'')=''
                                          THEN ? ELSE isbn10 END,
                              publisher=COALESCE(NULLIF(publisher,''),?),
                              pub_date=COALESCE(NULLIF(pub_date,''),?),
                              pages=COALESCE(pages,?),
                              place=COALESCE(NULLIF(place,''),?),
                              extras=json_set(json_remove(COALESCE(extras,'{}'),'$.skeleton'),
                                '$.source', COALESCE(NULLIF(?,''), json_extract(extras,'$.source')),
                                '$.source_id', COALESCE(?, json_extract(extras,'$.source_id')))
                            WHERE id=?
                            """, arguments: [d.isbn13, d.isbn10, d.publisher,
                                           d.pubDate, d.pages, d.place,
                                           d.source, d.sourceId, e.id])
                        try Self.addDraftISBNs(db, editionId: e.id, d)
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
                        // a sinopse vinha no mesmo resultado e era jogada
                        // fora — so preenche se a obra nao tem nenhuma
                        if let desc = d.description, !desc.isEmpty {
                            try db.execute(sql: """
                                UPDATE works SET description = ?
                                WHERE id = ? AND COALESCE(description,'') = ''
                                """, arguments: [desc, workId])
                        }
                        return true
                    }
                    if did {
                        try mergeEditionData(e.id, cover: d.cover, toc: d.toc,
                                             place: d.place,
                                             categories: d.categories,
                                             sourceId: d.sourceId,
                                             source: d.source)
                        upgraded += 1
                    }
                }
                try? await Task.sleep(for: .milliseconds(300))
            }
        }
        return upgraded
    }

    func apply(_ d: EditionDraft, to item: Item, kind: String = "digital") throws {
        try withSource(d.source.isEmpty ? nil : d.source) { try applyUntagged(d, to: item, kind: kind) }
    }

    private func applyUntagged(_ d: EditionDraft, to item: Item, kind: String) throws {
        var d = d
        // identificadores chegam crus da API — um ISBN inválido gravado
        // quebra dedup e a fila de enriquecimento
        d.normalize(payee: Self.payeeInExtras(item.extras))
        let workId = try upsertWork(title: d.title ?? item.remoteName,
                                    subtitle: d.subtitle,
                                    language: d.language,
                                    description: d.description,
                                    authors: d.authors)
        // obra que ja tem autores nao ganha os desta fonte por cima (A,B +
        // A,C virava A,B,C; tradutores do CBL acumulavam) — quem troca a
        // lista e o refinamento, por votacao
        // (autores digitados a mao — fonte vazia/"manual" — sempre entram)
        let typedByHand = d.source.isEmpty || d.source == "manual"
        var hasAuthors = false
        if !typedByHand {
            hasAuthors = try db.read { try Int.fetchOne($0, sql: """
                SELECT count(*) FROM work_authors WHERE work_id = ? AND role = 'author'
                """, arguments: [workId]) ?? 0 } > 0
        }
        for (i, name) in d.authors.enumerated() where !hasAuthors {
            try linkWorkAuthor(workId: workId, authorId: upsertAuthor(name: name), position: i)
        }
        let src = d.source.isEmpty ? "manual" : d.source
        let extras = (try? JSONSerialization.data(withJSONObject: [
            "source": src, "source_id": d.sourceId ?? "", "categories": d.categories,
            "cover": d.cover ?? "", "toc": d.toc,
        ])).flatMap { String(data: $0, encoding: .utf8) }
        let eid: Int64
        if let existing = try editionId(workId: workId, isbn13: d.isbn13, isbn10: d.isbn10,
                                        publisher: d.publisher, pubDate: d.pubDate,
                                        kind: kind) {
            eid = existing
            // edição já existia — aproveita pra preencher capa/toc/lugar/
            // categorias/fonte ausentes
            try mergeEditionData(eid, cover: d.cover, toc: d.toc, place: d.place,
                                 categories: d.categories,
                                 sourceId: d.sourceId, source: src)
        } else {
            eid = try insertEdition(Edition(workId: workId, publisher: d.publisher,
                                     pubDate: d.pubDate,
                                     isbn10: d.isbn10, isbn13: d.isbn13, pages: d.pages,
                                     place: d.place, kind: kind,
                                     language: d.language, extras: extras))
        }
        try db.write { [d] in try Self.addDraftISBNs($0, editionId: eid, d) }
        // capa do draft vira versao registrada (selecionada se nao tinha)
        if let cov = d.cover, !cov.isEmpty {
            // sem source: — addCoverCandidate infere pela URL; a chave
            // crua do backend ("google_books") fugia dos rotulos da UI
            do { _ = try addCoverCandidate(eid, url: cov) }
            catch { Log.write("covers", "candidata ed.\(eid) falhou: \(error)") }
        }
        guard let itemId = item.id else { return }
        try linkItem(itemId, toEdition: eid)
    }

    /// Mesmo work = título normalizado igual (dedup entre bundles/lojas) —
    /// MAS quando os dois lados declaram autores e não há interseção são
    /// livros homônimos ("Democracy" de dois autores) → work separada.
    /// Campos ainda vazios da obra casada são preenchidos com o draft.
    /// `publisher`: sem autor dos dois lados para comparar, homonimo de
    /// OUTRA editora e outro livro ("Democracy" de duas casas): o esqueleto
    /// entrava na obra alheia e o upgrade somava os autores dos dois.
    func upsertWork(title: String, subtitle: String?, language: String?,
                    description: String?, authors: [String] = [],
                    publisher: String? = nil) throws -> Int64 {
        let norm = Self.normalizeTitle(title)
        let wanted = Set(authors.map { Self.normalizeTitle($0) })
            .subtracting([""])
        let candidates = try db.read { d in
            try Row.fetchAll(d, sql: """
                SELECT w.id, w.title,
                  (SELECT GROUP_CONCAT(a.name,';') FROM work_authors wa
                     JOIN authors a ON a.id = wa.author_id
                     WHERE wa.work_id = w.id) AS authors,
                  (SELECT GROUP_CONCAT(e.publisher, char(31)) FROM editions e
                     WHERE e.work_id = w.id AND COALESCE(e.publisher,'') <> '') AS pubs
                FROM works w
                """)
        }
        if let hit = candidates.first(where: { row in
            let t: String? = row["title"]
            guard Self.normalizeTitle(t ?? "") == norm else { return false }
            let have = Set(((row["authors"] as String?) ?? "")
                .split(separator: ";").map { Self.normalizeTitle(String($0)) })
            if !wanted.isEmpty, !have.isEmpty { return !wanted.isDisjoint(with: have) }
            let pubs = ((row["pubs"] as String?) ?? "").split(separator: "\u{1F}").map(String.init)
            return !Self.publisherConflicts(payee: publisher, publishers: pubs)
        }) {
            let id: Int64 = hit["id"]
            try db.write { d in
                try d.execute(sql: """
                    UPDATE works SET
                      subtitle = COALESCE(NULLIF(subtitle,''), ?),
                      language = COALESCE(NULLIF(language,''), ?),
                      description = COALESCE(NULLIF(description,''), ?)
                    WHERE id = ?
                    """, arguments: [subtitle, language, description, id])
            }
            return id
        }
        return try db.write { d in
            var w = Work(title: title, subtitle: subtitle, language: language, description: description)
            try w.insert(d)
            return w.id!
        }
    }

    /// Obras com autor OU sinopse faltando (com ou sem ISBN): ISBN pela
    /// cadeia de ISBN, senao titulo pela cadeia de titulo (Google →
    /// OpenLibrary → Apple Books). Resultado so vale se o titulo bate com
    /// a obra — fonte errada nao doa dado de outro livro. Preenche SO o
    /// que falta (autor de obra sem autor, sinopse vazia); nada existente
    /// e alterado. Obra sem ganho so e re-tentada apos 30 dias.
    @discardableResult
    public func fillMissingWorkData(
        limit: Int = 800,
        onlyWork: Int64? = nil,
        isbnFetch: @Sendable (String) async throws -> EditionDraft?
            = MetadataSources.byISBN,
        titleFetch: @Sendable (String, String?) async throws -> EditionDraft?
            = MetadataSources.byTitle(_:payee:)
    ) async throws -> Int {
        struct W { var wid: Int64; var title: String; var isbn: String?
                   var payee: String?
                   var needAuthor: Bool; var needDesc: Bool }
        let rows: [W] = try await db.read { d in
            try Row.fetchAll(d, sql: """
                SELECT w.id AS wid, w.title AS title,
                       MIN(COALESCE(NULLIF(e.isbn13,''), e.isbn10)) AS isbn,
                       MIN(json_extract(i.extras,'$.payee')) AS payee,
                       NOT EXISTS (SELECT 1 FROM work_authors wa
                                   WHERE wa.work_id = w.id) AS needAuthor,
                       COALESCE(w.description,'') = '' AS needDesc
                FROM works w
                JOIN editions e ON e.work_id = w.id
                JOIN items i ON i.edition_id = e.id
                WHERE (NOT EXISTS (SELECT 1 FROM work_authors wa
                                   WHERE wa.work_id = w.id)
                       OR COALESCE(w.description,'') = '')
                  AND \(Self.isBookSQL(item: "i"))
                  AND \(onlyWork == nil
                         ? Self.dueSQL(subject: "work", id: "w.id", step: .workFill)
                         : "w.id = \(onlyWork!)")
                GROUP BY w.id ORDER BY w.id LIMIT ?
                """, arguments: [limit])
            .map { W(wid: $0["wid"], title: $0["title"], isbn: $0["isbn"],
                     payee: $0["payee"], needAuthor: $0["needAuthor"], needDesc: $0["needDesc"]) }
        }
        var filled = 0
        for r in rows {
            if Task.isCancelled { break }
            // resultado util = titulo bate E traz algo que falta
            func useful(_ d: EditionDraft?) -> EditionDraft? {
                guard let d, let t = d.title, Self.titleMatches(r.title, t),
                      // homonimo de outra editora (ver isSameBook)
                      !Self.publisherConflicts(payee: r.payee, publishers:
                          d.publishers + [d.publisher].compactMap { $0 })
                else { return nil }
                let hasAuthor = r.needAuthor && !d.authors.isEmpty
                let hasDesc = r.needDesc && !(d.description ?? "").isEmpty
                return hasAuthor || hasDesc ? d : nil
            }
            var draft: EditionDraft?
            var unreachable = false
            if let isbn = r.isbn {
                do { draft = useful(try await isbnFetch(isbn)) }
                catch is MetadataSources.Unreachable { unreachable = true }
                catch { unreachable = true } // erro de fonte nunca vira "nao achei"
            }
            if draft == nil {
                do { draft = useful(try await titleFetch(r.title, r.payee)) }
                catch is MetadataSources.Unreachable { unreachable = true }
                catch { unreachable = true }
            }
            // com o Google bloqueado a cadeia segue no OpenLibrary, que devolve
            // rascunho SEM sinopse: nao lanca, mas o Google (a fonte da sinopse)
            // nunca procurou
            if draft == nil, r.needDesc, await RateGate.shared.isBlocked("www.googleapis.com") {
                unreachable = true
            }
            // ninguem respondeu: nao e "nao achei" — tenta na proxima rodada
            if draft == nil && unreachable { continue }
            guard let draft else {
                try await db.write { d in
                    try Self.noteMiss(d, subject: "work", id: r.wid, step: .workFill)
                }
                continue
            }
            if r.needAuthor {
                try withSource(draft.source) {
                    for (i, name) in draft.authors.enumerated() {
                        let a = try upsertAuthor(name: name)
                        try linkWorkAuthor(workId: r.wid, authorId: a, position: i)
                    }
                }
            }
            if r.needDesc, let desc = draft.description, !desc.isEmpty {
                try await db.write { d in
                    try Self.setSource(d, draft.source)
                    try d.execute(sql: """
                        UPDATE works SET description = ?
                        WHERE id = ? AND COALESCE(description,'') = ''
                        """, arguments: [desc, r.wid])
                }
            }
            filled += 1
        }
        if filled > 0 { try rebuildFTS() }
        Log.write("enrich", "autor/sinopse: \(filled)/\(rows.count) obras preenchidas")
        return filled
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
                // casa nas duas direções — o catálogo pode registrar o
                // ISBN-10 da mesma edição que o draft traz como ISBN-13
                // e qualquer outro ISBN da edicao (ebook/impresso)
                return try Int64.fetchOne(d, sql: """
                    SELECT id FROM editions WHERE
                      ((isbn13<>'' AND isbn13 IN (?,?))
                       OR (isbn10<>'' AND isbn10 IN (?,?))
                       OR id IN (SELECT edition_id FROM edition_isbns WHERE isbn13 IN (?,?)))
                      AND (CASE WHEN ? = 'print' THEN COALESCE(kind,'') = 'print'
                                ELSE COALESCE(kind,'') <> 'print' END)
                    ORDER BY id LIMIT 1
                    """, arguments: [isbn13, isbn10, isbn10, isbn13,
                                     isbn13.flatMap(Self.isbn13Normalized),
                                     isbn10.flatMap(Self.isbn13Normalized), kind])
            }
            return try Int64.fetchOne(d, sql: """
                SELECT id FROM editions WHERE work_id=?
                  AND COALESCE(publisher,'')=COALESCE(?,'')
                  AND COALESCE(pub_date,'')=COALESCE(?,'')
                  AND (CASE WHEN ? = 'print' THEN COALESCE(kind,'') = 'print'
                            ELSE COALESCE(kind,'') <> 'print' END)
                ORDER BY id LIMIT 1
                """, arguments: [workId, publisher, pubDate, kind])
        }
    }

    /// Edição DIGITAL existente com esse ISBN (qualquer uma das duas formas).
    /// Impressa fica de fora: a copia digital do Humble fundia no livro
    /// fisico cadastrado a mao (a mesma regra de `editionId`).
    func editionIdByISBN(isbn13: String?, isbn10: String?) throws -> Int64? {
        guard isbn13 != nil || isbn10 != nil else { return nil }
        return try db.read { d in
            try Int64.fetchOne(d, sql: """
                SELECT id FROM editions WHERE
                  ((isbn13<>'' AND isbn13=?) OR (isbn10<>'' AND isbn10=?)
                   OR (isbn13<>'' AND isbn13=?) OR (isbn10<>'' AND isbn10=?)
                   OR id IN (SELECT edition_id FROM edition_isbns WHERE isbn13 IN (?,?)))
                  AND COALESCE(kind,'') <> 'print'
                LIMIT 1
                """, arguments: [isbn13, isbn10, isbn10, isbn13,
                                 isbn13.flatMap(Self.isbn13Normalized),
                                 isbn10.flatMap(Self.isbn13Normalized)])
        }
    }

    /// Move os items de uma edição duplicada pra canônica e apaga a dup.
    /// A poda recolhe a obra se a edição apagada era a última dela.
    func relinkItems(fromEdition from: Int64, to: Int64) throws {
        guard from != to else { return } // apagar a propria edicao destino
        try db.write { d in
            let fromWork = try Int64.fetchOne(d, sql: "SELECT work_id FROM editions WHERE id=?", arguments: [from])
            let toWork = try Int64.fetchOne(d, sql: "SELECT work_id FROM editions WHERE id=?", arguments: [to])
            try d.execute(sql: "UPDATE items SET edition_id=? WHERE edition_id=?",
                          arguments: [to, from])
            // o que so a edicao que sai tinha passa para a que fica antes do
            // DELETE (que levava em cascata as capas registradas — a oficial
            // da Humble — e o que cada fonte disse dela)
            try d.execute(sql: """
                INSERT OR IGNORE INTO edition_covers(edition_id, source, url, selected)
                SELECT ?, source, url, 0 FROM edition_covers WHERE edition_id = ?
                """, arguments: [to, from])
            try d.execute(sql: """
                INSERT OR IGNORE INTO edition_isbns(edition_id, isbn13, isbn10, kind, label, source, created_at)
                SELECT ?, isbn13, isbn10, kind, label, source, created_at FROM edition_isbns WHERE edition_id = ?
                """, arguments: [to, from])
            try d.execute(sql: """
                UPDATE editions SET
                  publisher = COALESCE(NULLIF(publisher,''), (SELECT publisher FROM editions WHERE id = :from)),
                  pub_date = COALESCE(NULLIF(pub_date,''), (SELECT pub_date FROM editions WHERE id = :from)),
                  pages = COALESCE(pages, (SELECT pages FROM editions WHERE id = :from)),
                  isbn13 = COALESCE(NULLIF(isbn13,''), (SELECT isbn13 FROM editions WHERE id = :from)),
                  isbn10 = COALESCE(NULLIF(isbn10,''), (SELECT isbn10 FROM editions WHERE id = :from)),
                  language = COALESCE(NULLIF(language,''), (SELECT language FROM editions WHERE id = :from)),
                  place = COALESCE(NULLIF(place,''), (SELECT place FROM editions WHERE id = :from)),
                  extras = CASE WHEN COALESCE(json_extract(extras,'$.cover'),'') = ''
                                 AND COALESCE((SELECT json_extract(extras,'$.cover') FROM editions WHERE id = :from),'') <> ''
                           THEN json_set(COALESCE(extras,'{}'), '$.cover',
                                         (SELECT json_extract(extras,'$.cover') FROM editions WHERE id = :from))
                           ELSE extras END
                WHERE id = :to
                """, arguments: ["from": from, "to": to])
            try d.execute(sql: """
                INSERT OR IGNORE INTO field_candidates(subject, subject_id, field, source, value, at)
                SELECT subject, ?, field, source, value, at FROM field_candidates
                WHERE subject = 'edition' AND subject_id = ?
                """, arguments: [to, from])
            try d.execute(sql: "DELETE FROM field_candidates WHERE subject = 'edition' AND subject_id = ?",
                          arguments: [from])
            try d.execute(sql: "DELETE FROM editions WHERE id=?", arguments: [from])
            // a obra da edicao que saiu pode ficar sem edicao e ser podada:
            // sinopse/autores/serie que so ela tinha passam para a de destino
            if let fromWork, let toWork, fromWork != toWork, try Int.fetchOne(d, sql:
                "SELECT count(*) FROM editions WHERE work_id=?", arguments: [fromWork]) == 0 {
                try Self.absorbWork(d, from: fromWork, into: toWork)
            }
            try Self.pruneOrphans(d)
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
                       e.kind, e.language, w.description, e.extras,
                       \(Self.otherISBNsSQL("e")) AS other_isbns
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
            try Self.setSource(d, "manual")
            try d.execute(sql: """
                UPDATE editions SET publisher=?, pub_date=?,
                    isbn13=COALESCE(?, isbn13), isbn10=COALESCE(?, isbn10),
                    pages=?, place=?, language=?, kind=? WHERE id=?
                """, arguments: [n(publisher), n(pubDate),
                                 // cada campo só aceita o comprimento dele —
                                 // isbn-10 digitado no campo de 13 não grava
                                 // errado, é ignorado mantendo o valor atual
                                 n(isbn13).flatMap(Self.normalizeISBN)
                                     .flatMap { $0.count == 13 ? $0 : nil },
                                 n(isbn10).flatMap(Self.normalizeISBN)
                                     .flatMap { $0.count == 10 ? $0 : nil },
                                 pages, n(place), n(language),
                                 n(kind) == "print" ? "print" : "digital", id])
        }
        try rebuildFTS()
    }

    /// Mescla capa/toc/lugar/categorias/fonte numa edição existente —
    /// só preenche o que falta.
    func mergeEditionData(_ id: Int64, cover: String?, toc: [String], place: String?,
                          categories: [String] = [], sourceId: String? = nil,
                          source: String? = nil) throws {
        try db.write { d in
            try Self.setSource(d, source)
            let raw = try String.fetchOne(
                d, sql: "SELECT extras FROM editions WHERE id=?", arguments: [id])
            var dict = raw.flatMap {
                try? JSONSerialization.jsonObject(with: Data($0.utf8))
            } as? [String: Any] ?? [:]
            if let cover, (dict["cover"] as? String ?? "").isEmpty { dict["cover"] = cover }
            if !toc.isEmpty, (dict["toc"] as? [Any] ?? []).isEmpty { dict["toc"] = toc }
            if !categories.isEmpty,
               (dict["categories"] as? [Any] ?? []).isEmpty {
                dict["categories"] = categories
            }
            if let sourceId, !sourceId.isEmpty,
               (dict["source_id"] as? String ?? "").isEmpty {
                dict["source_id"] = sourceId
            }
            if let source, !source.isEmpty,
               (dict["source"] as? String ?? "").isEmpty {
                dict["source"] = source
            }
            if let data = try? JSONSerialization.data(withJSONObject: dict) {
                try d.execute(sql: "UPDATE editions SET extras=? WHERE id=?",
                              arguments: [String(data: data, encoding: .utf8), id])
            }
            // toda capa oferecida vira versao registrada — selecionada so
            // quando entrou em extras.cover (edicao nao tinha)
            if let cover, let u = URL(string: cover) {
                try CoverStore.registerCover(
                    d, editionId: id, source: CoverStore.source(for: u),
                    url: cover,
                    selected: (dict["cover"] as? String) == cover)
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
        try withSource("melhor capa candidata") { try backfillCoversUntagged() }
    }

    private func backfillCoversUntagged() throws -> Int {
        try db.write { d in
            try d.execute(sql: """
                UPDATE editions SET extras = json_set(COALESCE(extras,'{}'),'$.cover',
                    'https://covers.openlibrary.org/b/isbn/'
                    || COALESCE(NULLIF(isbn13,''), NULLIF(isbn10,'')) || '-L.jpg')
                WHERE COALESCE(NULLIF(isbn13,''), NULLIF(isbn10,'')) IS NOT NULL
                  AND COALESCE(json_extract(COALESCE(extras,'{}'),'$.cover'),'') = ''
                """)
            let n = d.changesCount
            // palpites -M (128px) viram -L (~800px); o prefetch baixa de novo
            try d.execute(sql: """
                UPDATE editions SET extras = replace(extras,'-M.jpg','-L.jpg')
                WHERE extras LIKE '%covers.openlibrary.org%-M.jpg%'
                """)
            // OR IGNORE: edicao que ja tem a linha -L.jpg nao pode
            // duplicar (unique edition_id+url) — senao aborta o enrich
            try d.execute(sql: """
                UPDATE OR IGNORE edition_covers
                SET url = replace(url,'-M.jpg','-L.jpg')
                WHERE url LIKE '%covers.openlibrary.org%-M.jpg%'
                """)
            // capas derivadas do ISBN entram no registro como selecionadas
            try d.execute(sql: """
                INSERT OR IGNORE INTO
                    edition_covers(edition_id,source,url,selected)
                SELECT id, 'openlibrary', json_extract(extras,'$.cover'), 1
                FROM editions
                WHERE COALESCE(json_extract(extras,'$.cover'),'')
                      LIKE 'https://covers.openlibrary.org/b/isbn/%'
                """)
            return n
        }
    }

    /// Escopo da passada de metadados por ISBN.
    private enum MetaPass {
        /// Obras sem sinopse — GB por ISBN + registro de edição do OL.
        case descriptions
        /// Edições sem lugar/sumário — só o registro de edição do OL.
        case openLibrary
        /// Ambos — um fetch de OL por ISBN cobre os dois lados (antes
        /// enrichDescriptions e enrichOpenLibrary chamavam o mesmo
        /// /isbn/{isbn}.json duas vezes por edição).
        case combined
    }

    /// Sinopse do Apple (rede). Trocavel em teste; no runner de teste a
    /// padrao nao sai na rede (os testes de passada usam fontes falsas).
    nonisolated(unsafe) static var appleSynopsisFetch:
        @Sendable (String, [String]) async throws -> String? = { title, authors in
            let runner = ProcessInfo.processInfo.processName
            if runner == "xctest" || runner.hasPrefix("swiftpm-testing") { return nil }
            return try await AppleBooks.synopsis(title: title, authors: authors)
        }
    private func appleSynopsis(_ title: String, _ authors: [String]) async throws -> String? {
        try await Self.appleSynopsisFetch(title, authors)
    }

    /// Preenche descrição/assuntos (nível de obra) e lugar/sumário
    /// (nível de edição) de UMA edição via ISBN. `prefetched` reaproveita
    /// o draft que o chamador já buscou (enrichItemCore) — sem fetch duplo.
    /// Flags `desc`/`ol` só são marcadas com dado real — falha transitória
    /// retenta na próxima passada. Retorna (escreveuDescrição, olRespondeu).
    @discardableResult
    private func enrichOneEdition(
        id: Int64, workId: Int64, isbn: String,
        needDesc: Bool, needOL: Bool,
        prefetched: EditionDraft? = nil,
        isbnFetch: @Sendable (String) async throws -> EditionDraft?,
        olFetch: @Sendable (String) async throws -> OpenLibraryData?
    ) async throws -> (desc: Bool, ol: Bool) {
        var mDesc: String?
        var mCats: [String] = []
        var mSid: String?
        var mSource: String?
        var d = prefetched
        // "a fonte RESPONDEU" (achou ou não) ≠ "falhou/bloqueada": só a
        // primeira conta como tentativa — ver noteMiss(.meta) no fim
        var responded = prefetched != nil
        // uma fonte que FALHOU (Google sem cota/sem chave) impede o "ja
        // tentei": o OpenLibrary dizer "sem sinopse" nao e o Google ter procurado
        var failed = false
        if d == nil, needDesc {
            do { d = try await isbnFetch(isbn); responded = true } catch { failed = true }
        }
        if let d {
            try await db.write { try Self.addDraftISBNs($0, editionId: id, d) }
            mDesc = d.description
            mCats = d.categories
            mSid = d.sourceId
            mSource = d.source.isEmpty ? nil : d.source
        }
        var ol: OpenLibraryData?
        // OL search não traz sinopse/assuntos — o registro de edição
        // (/isbn/{isbn}.json) cobre; e é a MESMA chamada que traz lugar/toc
        var olAnswer: OpenLibraryData??  // nil = não perguntou/falhou
        if (needDesc && ((mDesc?.isEmpty ?? true) || mCats.isEmpty)) || needOL {
            do { olAnswer = .some(try await olFetch(isbn)); responded = true }
            catch is SourceDisabled {} // desligado em Ajustes: nao perguntou, nao falhou
            catch { failed = true }
        }
        if let o = olAnswer ?? nil {
            ol = o
            if mDesc?.isEmpty ?? true, let od = o.description, !od.isEmpty {
                // sinopse veio do OL: a gravacao registra o OL, nao a fonte
                // que achou a edicao
                mDesc = od; mSource = "openlibrary"
            }
            if mCats.isEmpty { mCats = o.subjects }
            if mSid?.isEmpty ?? true, let k = o.key {
                mSid = k; mSource = "openlibrary"
            }
        }
        // ultima fonte de sinopse: Apple Books pelo titulo, so com autor
        // conhecido batendo (pickSynopsis). Sem autor na obra: nao arrisca.
        if needDesc, mDesc?.isEmpty ?? true {
            let (title, authors) = try await db.read { d -> (String?, [String]) in
                let t = try String.fetchOne(d, sql: "SELECT title FROM works WHERE id = ?",
                                            arguments: [workId])
                let a = try String.fetchAll(d, sql: """
                    SELECT a.name FROM work_authors wa JOIN authors a ON a.id = wa.author_id
                    WHERE wa.work_id = ? ORDER BY wa.position
                    """, arguments: [workId])
                return (t, a)
            }
            if let title, !authors.isEmpty {
                do {
                    if let s = try await appleSynopsis(title, authors) {
                        mDesc = s; mSource = "apple_books"
                    }
                    responded = true
                } catch is SourceDisabled {
                } catch {
                    failed = true // Apple fora/pausado: nao e "ninguem tem"
                }
            }
        }
        let desc = mDesc, cats = mCats, sid = mSid, src = mSource, olData = ol
        let wroteDesc = try await db.write { db -> Bool in
            try Self.setSource(db, src)
            var u = false
            if needDesc, let desc, !desc.isEmpty {
                try db.execute(sql: """
                    UPDATE works SET description = ? WHERE id = ?
                    AND COALESCE(description,'') = ''
                    """, arguments: [desc, workId])
                u = true
            }
            if needDesc, !cats.isEmpty {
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
                    """, arguments: [catsJson, id])
            }
            if let sid, !sid.isEmpty {
                try db.execute(sql: """
                    UPDATE editions SET extras = json_set(
                        COALESCE(extras,'{}'),
                        '$.source_id', ?, '$.source', ?)
                    WHERE id = ?
                      AND COALESCE(json_extract(COALESCE(extras,'{}'),
                        '$.source_id'),'') = ''
                    """, arguments: [sid, src ?? "", id])
            }
            // só marca quando veio dado de verdade: tentativa vazia
            // (sem quota, sem registro no OL) retenta no próximo run
            if u || (needDesc && !cats.isEmpty) {
                try db.execute(sql: """
                    UPDATE editions SET extras = json_set(
                        COALESCE(extras,'{}'),'$.desc',1)
                    WHERE id = ?
                    """, arguments: [id])
            }
            if olData != nil {
                try db.execute(sql: """
                    UPDATE editions SET extras = json_set(
                        COALESCE(extras,'{}'),'$.ol',1)
                    WHERE id = ?
                    """, arguments: [id])
            }
            return u
        }
        if let olData, (!olData.toc.isEmpty || olData.place != nil) {
            try mergeEditionData(id, cover: nil, toc: olData.toc,
                                 place: olData.place)
        }
        // a busca OL indexa first_publish_year (ano da OBRA) como data da
        // edição; quando o registro de edição traz publish_date real, ele
        // prevalece — mas só sobre ano solto, nunca sobre data completa.
        if let pd = olData?.pubDate {
            try await db.write { db in
                try Self.setSource(db, "openlibrary")
                try db.execute(sql: """
                    UPDATE editions SET pub_date = ? WHERE id = ?
                    AND (pub_date IS NULL OR length(pub_date) <= 4)
                    """, arguments: [pd, id])
            }
        }
        // fonte respondeu (com ou sem dado): marca a data. Antes só "achou"
        // marcava — edição que o OL não conhece era consultada de novo em
        // TODA rodada diária, para sempre: 841 chamadas ao OL por rodada.
        // metaPass pula pelo registro de buscas (espera crescente).
        // a cadeia segue quando o Google esta bloqueado e o OpenLibrary devolve
        // um rascunho SEM sinopse: isbnFetch nao lanca, mas o Google (a fonte da
        // sinopse) nunca procurou — nao e "procurei e nao achei"
        let googleBlocked = await RateGate.shared.isBlocked("www.googleapis.com")
        if needDesc, (desc ?? "").isEmpty, googleBlocked {
            failed = true
        }
        // uma linha por livro: o que veio, de onde, e por que nao veio
        let why = failed
            // "bloqueado/sem chave" junto fazia a chave boa parecer quebrada
            ? (googleBlocked ? (GoogleBooks.apiKey == nil
                                ? "Google sem chave (Ajustes → Metadados) — tenta de novo"
                                : "Google em pausa após erro do servidor — tenta de novo")
                             : "uma fonte falhou — tenta de novo")
            : (wroteDesc || olData != nil ? "" : "nenhuma fonte tem — espera registrada")
        Log.write("enrich", "ed.\(id) isbn \(isbn): sinopse "
                  + (wroteDesc ? "ok (\(src ?? "?"))" : "não")
                  + " · OL " + (olData != nil ? "ok" : "não")
                  + (why.isEmpty ? "" : " · \(why)"))
        if responded && !failed {
            // a espera vale para o que foi PERGUNTADO: sinopse (Google) ou so o
            // registro de edicao do OL — um nao esconde o livro do outro
            let step: LookupStep = needDesc ? .meta : .metaOL
            try await db.write { db in
                try Self.noteMiss(db, subject: "edition", id: id, step: step)
            }
        }
        return (wroteDesc, olData != nil)
    }

    /// Passada de metadados por ISBN, escopo parametrizado por `mode`.
    /// Um fetch de OL por edição cobre descrição/assuntos E lugar/sumário.
    /// Edicao ainda sem sinopse (e sem tentativa marcada) / sem lugar ou
    /// sumario do OpenLibrary — usadas pela passada e pelo enrichBook.
    static let needDescCond = """
        COALESCE(w.description,'') = ''
        AND COALESCE(json_extract(COALESCE(e.extras,'{}'),'$.desc'),0) = 0
        """
    static let needOLCond = """
        (e.place IS NULL
         OR json_extract(COALESCE(e.extras,'{}'),'$.toc') IS NULL)
        AND COALESCE(json_extract(COALESCE(e.extras,'{}'),'$.ol'),0) = 0
        """

    private func metaPass(
        _ mode: MetaPass,
        limit: Int = 50,
        isbnFetch: @Sendable (String) async throws -> EditionDraft?,
        olFetch: @Sendable (String) async throws -> OpenLibraryData?
    ) async throws -> (descriptions: Int, ol: Int) {
        struct E: Sendable {
            var id: Int64; var workId: Int64; var isbn: String
            var needDesc: Bool; var needOL: Bool
        }
        let needDescCond = Self.needDescCond
        let needOLCond = Self.needOLCond
        // esperas SEPARADAS: o OpenLibrary dizer "nao conheco" (lugar/sumario)
        // nao pode esconder o livro da passada de sinopse, que depende do Google
        let dueDesc = Self.dueSQL(subject: "edition", id: "e.id", step: .meta)
        let dueOL = Self.dueSQL(subject: "edition", id: "e.id", step: .metaOL)
        let wantDesc = "((\(needDescCond)) AND \(dueDesc))"
        let wantOL = "((\(needOLCond)) AND \(dueOL))"
        let whereExtra: String
        switch mode {
        case .descriptions: whereExtra = wantDesc
        case .openLibrary: whereExtra = wantOL
        case .combined: whereExtra = "\(wantDesc) OR \(wantOL)"
        }
        var descN = 0, olN = 0
        var cursor: Int64 = 0
        while true {
            let after = cursor
            let eds = try await db.read { d in
                try Row.fetchAll(d, sql: """
                    SELECT e.id, e.work_id,
                           COALESCE(NULLIF(e.isbn13,''), NULLIF(e.isbn10,'')) AS isbn,
                           \(wantDesc) AS need_desc,
                           \(wantOL) AS need_ol
                    FROM editions e
                    JOIN works w ON w.id = e.work_id
                    WHERE e.id > ?
                      AND COALESCE(NULLIF(e.isbn13,''), NULLIF(e.isbn10,'')) IS NOT NULL
                      -- esqueleto fica de fora: o ISBN dele veio da URL do Humble e
                      -- nao foi confirmado; o autor da conferencia vem do MESMO ISBN
                      -- e nao prova nada (revisao codex, 14/10)
                      AND COALESCE(json_extract(COALESCE(e.extras,'{}'),'$.skeleton'),0) = 0
                      AND (\(whereExtra))
                    ORDER BY e.id LIMIT ?
                    """, arguments: [after, limit])
                .map { E(id: $0["id"], workId: $0["work_id"],
                         isbn: $0["isbn"]!,
                         needDesc: $0["need_desc"], needOL: $0["need_ol"]) }
            }
            if eds.isEmpty { break }
            for e in eds {
                if Task.isCancelled { break }
                // OL barrado: cada edição seria só uma recusa
                if await RateGate.shared.isBlocked("openlibrary.org") { return (descN, olN) }
                cursor = max(cursor, e.id)
                let r = try await enrichOneEdition(
                    id: e.id, workId: e.workId, isbn: e.isbn,
                    // needOL passa direto: na passada de descrições a mesma
                    // chamada /isbn/ já aproveita e grava lugar/sumário
                    needDesc: e.needDesc && mode != .openLibrary,
                    needOL: e.needOL,
                    isbnFetch: isbnFetch, olFetch: olFetch)
                if r.desc { descN += 1 }
                if r.ol { olN += 1 }
                try? await Task.sleep(for: .milliseconds(300))
            }
        }
        return (descN, olN)
    }

    /// Sinopses: obras sem description com edição com ISBN → fetch por ISBN
    /// traz description + categories + source_id (GB sabe o volume). Quando
    /// o draft vem sem descrição (OL search, GB sem quota), o registro de
    /// edição do OpenLibrary cobre via description/subjects. Marca
    /// extras.desc=1 pra não re-tentar edição já coberta.
    @discardableResult
    public func enrichDescriptions(
        limit: Int = 50,
        isbnFetch: @Sendable (String) async throws -> EditionDraft? = MetadataSources.byISBN,
        olFetch: @Sendable (String) async throws -> OpenLibraryData? = OpenLibrary.fetch
    ) async throws -> Int {
        try await metaPass(.descriptions, limit: limit,
                           isbnFetch: isbnFetch, olFetch: olFetch).descriptions
    }

    /// `fetch` injetável. Re-rodável. O flag `ol` só é marcado quando o
    /// registro respondeu com dado — edição sem registro retenta depois.
    @discardableResult
    public func enrichOpenLibrary(
        limit: Int = 50,
        fetch: @Sendable (String) async throws -> OpenLibraryData? = OpenLibrary.fetch
    ) async throws -> Int {
        try await metaPass(.openLibrary, limit: limit,
                           isbnFetch: { _ in nil }, olFetch: fetch).ol
    }
}

/// Extrai og:image/og:description da página da editora (nostarch.com,
/// oreilly.com, packtpub.com…) — capa oficial em alta resolução e sinopse
/// quando GB/OL não cobrem. Backend de último recurso, não substitui o GB.
public enum PublisherMeta {
    /// URL do payload que vale buscar. O Humble manda so a pagina inicial
    /// para Pearson/Apress/O'Reilly ("informit.com/", "apress.com/us"):
    /// buscar a home "respondia" e gravava "nunca mais" sem dado nenhum
    /// (46 livros, 14/10). Home da InformIT vira a pagina do produto pelo
    /// ISBN; outra home → nil. Wiley vinha em http:// e era recusada.
    public static func usableURL(_ raw: String, isbn: String?) -> String? {
        var s = raw.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("http://") { s = "https://" + s.dropFirst("http://".count) }
        guard let c = URLComponents(string: s), let host = c.host?.lowercased() else { return nil }
        let path = c.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        // "" ou so locale ("us", "en-us", "gp") = pagina inicial
        let isHome = path.isEmpty || (path.count <= 5 && !path.contains("/") && c.query == nil)
        guard isHome else { return s }
        if host.hasSuffix("informit.com"), let isbn, !isbn.isEmpty {
            return "https://www.informit.com/store/product.aspx?isbn=\(isbn)"
        }
        return nil
    }

    public struct Result: Sendable {
        public var cover: String?
        public var description: String?
        /// JSON-LD (Book/Product) e meta citation_*/book:* — dados de
        /// edicao da propria editora; gravados so onde falta
        public var title: String?
        public var isbn13: String?
        /// todos os ISBNs da pagina (workExample: um por formato)
        public var isbns: [(isbn: String, kind: ISBNCandidate.Kind)] = []
        public var authors: [String] = []
        public var pubDate: String?
        public var pages: Int?
        public var publisher: String?
        /// HTTP 200 recebido — página existe mas não tinha meta útil.
        /// Sem isso, falha de rede/Cloudflare viraria "nunca mais" e o
        /// item nunca mais seria tentado (mesmo bug das flags desc/ol).
        public var reached = false
    }

    public static func fetch(_ urlString: String) async -> Result {
        guard let url = URL(string: urlString),
              url.scheme == "https", // agente roda sozinho — http e MITMavel
              let host = url.host, host.contains("."),
              MetadataSourceGroup.publishers.isEnabled else { return Result() }
        var req = URLRequest(url: url, timeoutInterval: 20)
        req.setValue("text/html,application/xhtml+xml", forHTTPHeaderField: "Accept")
        req.setValue("HumbleBundleSearch/1.0", forHTTPHeaderField: "User-Agent")
        // pelo RateGate: 403/429 (Cloudflare) barra o HOST — antes cada
        // item do lote voltava a bater na mesma editora que já recusou
        let data: Data, resp: URLResponse, code: Int
        do {
            (data, resp) = try await RateGate.shared.data(for: req)
            code = 200
        } catch let e as RateGate.HTTPStatus {
            (data, resp, code) = (Data(), URLResponse(), e.code)
        } catch is RateGate.Blocked {
            // host em pausa: recusado sem rede. Uma linha por livro lotava o
            // log ("fetch falhou (bloqueado até…)" x centenas); o resumo
            // "rate:" do fim da passada ja conta as recusas
            return Result()
        } catch {
            Log.write("publisher", "\(host): fetch falhou (\(error))")
            return Result()
        }
        var r = Result()
        // só 404/410 são morte definitiva → "nunca mais" já. 403
        // (Cloudflare/anti-bot) e 429 (rate limit) são transitórios —
        // o contador de falhas para depois de 3 tentativas em vez de
        // nunca mais retentar
        if code == 404 || code == 410 {
            r.reached = true
            Log.write("publisher", "\(host): HTTP \(code) — URL morta")
            return r
        }
        guard code == 200 else {
            Log.write("publisher", "\(host): fetch falhou (HTTP \(code))")
            return r
        }
        // meta tags ficam no <head> — 200 KB cobrem sem baixar o resto.
        // `decoding:as:` tolera corte no meio de um caractere multibyte;
        // `encoding:` devolvia nil e o reached=true ficava sem nada
        let html = String(decoding: data.prefix(200_000), as: UTF8.self)
        // og:image relativo ("/img/x.jpg", "//cdn/x.jpg") quebrava a capa.
        // Resolve contra a URL FINAL — apos redirect "/old/book"→"/new/book",
        // um og:image "cover.jpg" pertence a /new/, nao a /old/
        return parse(html, base: resp.url ?? url)
    }

    /// HTML da pagina → Result. Separado pra teste sem rede.
    static func parse(_ html: String, base: URL) -> Result {
        var r = Result()
        r.reached = true
        // og("image") já cobre og:image e twitter:image; secure_url/url
        // são variantes que No Starch usa no lugar do og:image simples
        r.cover = og("image", in: html) ?? og("image:secure_url", in: html)
            ?? og("image:url", in: html)
        if let c = r.cover,
           let abs = URL(string: c, relativeTo: base)?.absoluteURL,
           abs.scheme == "https" { // prefetchCovers baixa sem supervisao
            r.cover = abs.absoluteString
        } else {
            r.cover = nil
        }
        if let c = r.cover, isGenericSocial(c) { r.cover = nil }
        r.description = og("description", in: html)
        // JSON-LD primeiro (O'Reilly, Packt, Manning, No Starch); meta
        // citation_*/book:* (Springer, Wiley, InformIT) cobre o que faltar
        let ld = jsonLDBook(html)
        r.title = (ld?["name"] as? String).map(unescape)
            ?? meta("citation_title", in: html) ?? meta("book:title", in: html)
        r.authors = ld.map { names($0["author"]) } ?? []
        if r.authors.isEmpty {
            r.authors = metaAll("citation_author", in: html) + metaAll("book:author", in: html)
        }
        let isbns = (ld.map { isbnValues($0) } ?? [])
            + ["citation_isbn", "book:isbn", "books:isbn"].compactMap { meta($0, in: html) }.map { ($0, .print) }
        r.isbn13 = isbns.lazy.compactMap { LibraryDatabase.isbn13Normalized($0.isbn) }.first
        r.isbns = isbns
        let date = (ld?["datePublished"] as? String) ?? meta("citation_publication_date", in: html)
            ?? meta("book:release_date", in: html)
        r.pubDate = date.flatMap { AmazonBooks.first(#"^\s*(\d{4}(?:-\d{2}(?:-\d{2})?)?)"#, in: $0) }
        let pages = ld?["numberOfPages"]
            ?? (ld?["workExample"] as? [[String: Any]])?.lazy.compactMap { $0["numberOfPages"] }.first
        r.pages = (pages as? Int) ?? (pages as? String).flatMap { Int($0.filter(\.isNumber)) }
        if let p = r.pages, p <= 0 { r.pages = nil }
        r.publisher = ld.flatMap { names($0["publisher"]).first }
            ?? meta("citation_publisher", in: html)
        return r
    }

    /// Primeiro no Book (senao Product) dos <script type="application/ld+json">;
    /// aceita objeto, lista e "@graph".
    static func jsonLDBook(_ html: String) -> [String: Any]? {
        guard let re = try? NSRegularExpression(
            pattern: #"<script[^>]*application/ld\+json[^>]*>(.*?)</script>"#,
            options: [.caseInsensitive, .dotMatchesLineSeparators]) else { return nil }
        var nodes: [[String: Any]] = []
        func collect(_ o: Any) {
            if let a = o as? [Any] { a.forEach(collect) }
            if let d = o as? [String: Any] { nodes.append(d); d["@graph"].map(collect) }
        }
        for m in re.matches(in: html, range: NSRange(html.startIndex..., in: html)) {
            guard let r = Range(m.range(at: 1), in: html),
                  let o = try? JSONSerialization.jsonObject(with: Data(html[r].utf8)) else { continue }
            collect(o)
        }
        func isType(_ n: [String: Any], _ t: String) -> Bool {
            let v = n["@type"]
            return (v as? String) == t || ((v as? [String])?.contains(t) ?? false)
        }
        return nodes.first { isType($0, "Book") } ?? nodes.first { isType($0, "Product") }
    }

    /// "Ana" | {"name":"Ana"} | [ ... ] → ["Ana"]
    static func names(_ v: Any?) -> [String] {
        if let s = v as? String { return [unescape(s)].filter { !$0.isEmpty } }
        if let d = v as? [String: Any] { return names(d["name"]) }
        if let a = v as? [Any] { return a.flatMap(names) }
        return []
    }

    /// isbn do no e das edicoes em workExample (O'Reilly lista um por
    /// formato), com o tipo pelo bookFormat ("EBook" = ebook; resto impresso)
    static func isbnValues(_ n: [String: Any]) -> [(isbn: String, kind: ISBNCandidate.Kind)] {
        func kind(_ x: [String: Any]) -> ISBNCandidate.Kind {
            ((x["bookFormat"] as? String) ?? "").lowercased().hasSuffix("ebook") ? .ebook : .print
        }
        let own = ((n["isbn"] as? String).map { [$0] } ?? (n["isbn"] as? [String]) ?? []).map { ($0, kind(n)) }
        let ex = (n["workExample"] as? [[String: Any]] ?? []).compactMap { x in
            (x["isbn"] as? String).map { ($0, kind(x)) }
        }
        return own + ex
    }

    /// Manning e cia expõem no og:image uma arte social genérica do site
    /// ("twitter.png", "logo", "share") — baixar isso como capa é pior que
    /// sem capa. Filtra palpites que claramente não são a capa do livro.
    private static func isGenericSocial(_ url: String) -> Bool {
        let u = url.lowercased()
        for bad in ["social-images", "/twitter", "logo", "placeholder",
                    "share", "og-default", "default-cover", "favicon"] {
            if u.contains(bad) { return true }
        }
        return false
    }

    /// &#039; &quot; &amp; &#8217; — editoras escapam entidades no meta
    /// content. Numéricas decimais/hex também saem cruas sem isso;
    /// &amp; por último pra não decodificar duas vezes.
    private static func unescape(_ s: String) -> String {
        var out = s
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#039;", with: "'")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
        out = numericEntitiesDecoded(out)
        return out.replacingOccurrences(of: "&amp;", with: "&")
    }

    /// &#8217; → ' — substitui codepoints decimais/hex por caracteres.
    private static func numericEntitiesDecoded(_ s: String) -> String {
        var out = s
        for pat in ["&#x([0-9a-fA-F]+);", "&#(\\d+);"] {
            guard let re = try? NSRegularExpression(pattern: pat) else { continue }
            let matches = re.matches(in: out,
                                     range: NSRange(out.startIndex..., in: out))
            for m in matches.reversed() {
                guard let whole = Range(m.range, in: out),
                      let r = Range(m.range(at: 1), in: out),
                      let cp = UInt32(out[r],
                                      radix: pat.hasPrefix("&#x") ? 16 : 10),
                      let scalar = Unicode.Scalar(cp) else { continue }
                out.replaceSubrange(whole, with: String(scalar))
            }
        }
        return out
    }

    /// <meta property="og:X" content="…"> — aceita as duas ordens de
    /// atributo e property/name.
    /// Valor de um atributo respeitando a aspa de abertura —
    /// `content="It's a guide"` para no '"' certo (a versão com
    /// `[^'"]+` truncava em apóstrofo e gravava "It" como sinopse).
    /// Sem percent-decode: og:image com %2F no path quebrava a URL.
    private static func attrValue(_ name: String, in tag: String) -> String? {
        // \\s antes do nome: sem ele "content=" casava dentro de
        // "data-content=" e gravava o atributo errado
        guard let r = tag.range(of: "\\s\(name)\\s*=\\s*[\"']",
                                options: [.regularExpression, .caseInsensitive])
        else { return nil }
        let q = tag[tag.index(before: r.upperBound)]
        guard let end = tag[r.upperBound...].firstIndex(of: q) else { return nil }
        let val = unescape(String(tag[r.upperBound..<end]))
        return val.isEmpty ? nil : val
    }

    private static func og(_ prop: String, in html: String) -> String? {
        meta("og:\(prop)", in: html) ?? meta("twitter:\(prop)", in: html)
    }

    static func meta(_ key: String, in html: String) -> String? {
        metaAll(key, in: html).first
    }

    /// Todos os <meta property|name="key" content> do <head> — citation_author
    /// vem uma tag por autor.
    static func metaAll(_ key: String, in html: String) -> [String] {
        // limita a busca ao <head> — a alternação de aspas balanceadas
        // em pagina patologica (200KB de aspas sem match) pode
        // backtrackar exponencial e travar o enrich
        let head = html.range(of: "</head>", options: .caseInsensitive)
            .map { String(html[..<$0.lowerBound]) } ?? html
        // atributos podem conter '>' literal — [^>]* cortava a tag no
        // primeiro '>' do content; a alternação casa aspas balanceadas.
        // \\s*=\\s* e caseInsensitive: "PROPERTY = 'og:image'" é válido
        let attr = "(?:[^>\"']|\"[^\"]*\"|'[^']*')*"
        let k = NSRegularExpression.escapedPattern(for: key)
        var out: [String] = []
        for a in ["property", "name"] {
            let pat = "<meta\\b\(attr)\(a)\\s*=\\s*['\"]\(k)['\"]\(attr)>"
            guard let re = try? NSRegularExpression(pattern: pat, options: .caseInsensitive) else { continue }
            for m in re.matches(in: head, range: NSRange(head.startIndex..., in: head)) {
                if let r = Range(m.range, in: head), let v = attrValue("content", in: String(head[r])) {
                    out.append(v)
                }
            }
        }
        return out
    }
}

/// OpenLibrary /isbn/{isbn}.json → lugar de publicação + sumário.
public struct OpenLibraryData: Sendable {
    /// Chave do registro de edição ("/books/OL…M") — proveniência do dado.
    public var key: String?
    public var place: String?
    public var description: String?
    /// publish_date do registro de EDIÇÃO — substitui o first_publish_year
    /// (ano da obra) que a busca indexa como se fosse data da edição.
    public var pubDate: String?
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
    /// O ISBN buscado vira o isbn do draft — senão o primeiro da lista é
    /// de uma edição qualquer da obra e corrompe o dedup por ISBN.
    public static func searchISBN(_ isbn: String) async throws -> EditionDraft? {
        for d0 in try await searchDocs(param: "isbn", value: isbn) ?? [] {
            if (d0["isbn"] as? [String])?.contains(where: {
                LibraryDatabase.isbnEq($0, isbn)
            }) == true {
                return draft(from: d0, preferring: isbn)
            }
        }
        return nil
    }

    /// GET pelo RateGate onde 404/410 = "não tem registro" (nil), como
    /// antes. Bloqueio e erro de rede propagam — não são "não existe".
    static func gatedOrNil(_ url: URL) async throws -> Data? {
        do { return try await RateGate.shared.data(from: url).0 }
        catch let e as RateGate.HTTPStatus where e.code == 404 || e.code == 410 {
            return nil
        }
    }

    private static func searchDocs(param: String, value: String)
        async throws -> [[String: Any]]? {
        var c = URLComponents(string: "https://openlibrary.org/search.json")!
        c.queryItems = [
            URLQueryItem(name: param, value: value),
            URLQueryItem(name: "limit", value: "5"),
            // sem fields= a resposta não traz isbn/publisher/páginas
            URLQueryItem(name: "fields", value:
                "key,title,subtitle,author_name,publisher,first_publish_year,publish_year,"
                + "number_of_pages_median,publish_place,language,isbn,cover_i"),
        ]
        let (data, _) = try await RateGate.shared.data(from: c.url!)
        return (try JSONSerialization.jsonObject(with: data)
            as? [String: Any])?["docs"] as? [[String: Any]]
    }

    private static func draft(from d0: [String: Any],
                              preferring preferredISBN: String? = nil) -> EditionDraft {
        var d = EditionDraft()
        d.source = "openlibrary"
        // "key" é /works/OL…W — link direto pro registro da obra no OL
        d.sourceId = d0["key"] as? String
        d.title = d0["title"] as? String
        d.subtitle = d0["subtitle"] as? String
        d.authors = (d0["author_name"] as? [String]) ?? []
        d.publisher = (d0["publisher"] as? [String])?.first
        if let y = d0["first_publish_year"] as? Int { d.pubDate = String(y) }
        d.publishYears = (d0["publish_year"] as? [Int]) ?? []
        d.workISBNs = (d0["isbn"] as? [String]) ?? []
        d.publishers = (d0["publisher"] as? [String]) ?? []
        d.pages = d0["number_of_pages_median"] as? Int
        d.place = (d0["publish_place"] as? [String]).flatMap { $0.isEmpty ? nil : $0.joined(separator: "; ") }
        d.language = (d0["language"] as? [String])?.first
        if let preferredISBN {
            if preferredISBN.count == 13 { d.isbn13 = preferredISBN }
            else { d.isbn10 = preferredISBN }
        }
        // o outro formato vem SÓ de derivação determinística (978↔10),
        // nunca de um ISBN qualquer da lista — a busca retorna OBRAS e
        // cada isbn ali pode ser de edição diferente (e-book vs. print);
        // aceitar um deles ligava o item à edição errada no dedup
        if let i13 = d.isbn13, d.isbn10 == nil {
            d.isbn10 = LibraryDatabase.isbn10Of13(i13)
        } else if let i10 = d.isbn10, d.isbn13 == nil {
            d.isbn13 = LibraryDatabase.isbn13Of10(i10)
        }
        if let ci = d0["cover_i"] as? Int {
            d.cover = "https://covers.openlibrary.org/b/id/\(ci)-L.jpg"
        }
        return d
    }

    /// Registro da EDIÇÃO (/isbn/<isbn>.json): editora, ano, páginas e idioma
    /// DESTE ISBN. É o voto do OpenLibrary na corroboração — a busca por obra
    /// (`searchISBN`) traz o ano da 1ª publicação, a mediana de páginas e a
    /// editora de qualquer edição, o que trocava "2020" por "2004" num livro
    /// de 3ª edição. 404 = sem registro (nil).
    public static func editionDraft(isbn: String) async throws -> EditionDraft? {
        guard let data = try await gatedOrNil(URL(string: "https://openlibrary.org/isbn/\(isbn).json")!),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        return parseEdition(obj, isbn: isbn)
    }

    static func parseEdition(_ obj: [String: Any], isbn: String) -> EditionDraft? {
        var d = EditionDraft()
        d.source = "openlibrary"
        d.title = obj["title"] as? String
        d.subtitle = obj["subtitle"] as? String
        d.publisher = (obj["publishers"] as? [String])?.first
        if let pd = obj["publish_date"] as? String,
           let r = pd.range(of: #"(1[5-9]|20)\d{2}"#, options: .regularExpression) {
            d.pubDate = String(pd[r])
        }
        d.pages = (obj["number_of_pages"] as? Int).flatMap { $0 > 0 ? $0 : nil }
        d.language = ((obj["languages"] as? [[String: Any]])?.first?["key"] as? String)
            .map { String($0.split(separator: "/").last ?? "") }.flatMap { $0.isEmpty ? nil : $0 }
        d.place = (obj["publish_places"] as? [String]).flatMap { $0.isEmpty ? nil : $0.joined(separator: "; ") }
        if isbn.count == 13 { d.isbn13 = isbn } else { d.isbn10 = isbn }
        d.normalizeISBNs()
        // o registro da edicao lista os ISBNs dela (impresso e as vezes o ebook)
        let pf = ((obj["physical_format"] as? String) ?? "").lowercased()
        let ebook = ["ebook", "e-book", "electronic"].contains { pf.contains($0) }
        for s in ((obj["isbn_13"] as? [String]) ?? []) + ((obj["isbn_10"] as? [String]) ?? []) {
            d.isbns.append((s, ebook ? .ebook : .print))
        }
        return d.title == nil ? nil : d
    }

    public static func fetch(isbn: String) async throws -> OpenLibraryData? {
        guard let data = try await gatedOrNil(
            URL(string: "https://openlibrary.org/isbn/\(isbn).json")!),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        var out = OpenLibraryData()
        out.key = obj["key"] as? String
        // a lista inteira: a 1a cidade em ordem alfabetica ("Beijing" da
        // O'Reilly) virava o local da edicao; PublicationPlace decide a exibicao
        let places = ((obj["publish_places"] as? [[String: Any]]) ?? []).compactMap { $0["name"] as? String }
            + ((obj["publish_place"] as? [String]) ?? [])
        var seen = Set<String>()
        let unique = places.filter { seen.insert($0).inserted }
        out.place = unique.isEmpty ? nil : unique.joined(separator: "; ")
        // "May 8, 2018" / "2018" / "2018-05" — o filtro de ano usa os 4
        // primeiros chars; datas com mês por extenso viram só o ano.
        if let pd = obj["publish_date"] as? String {
            if pd.hasPrefix("20") || pd.hasPrefix("19"), pd.count >= 4 {
                out.pubDate = pd
            } else if let r = pd.range(of: #"(19|20)\d{2}"#,
                                       options: .regularExpression) {
                out.pubDate = String(pd[r])
            }
        }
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
        guard let data = try await gatedOrNil(
            URL(string: "https://openlibrary.org\(key).json")!),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        var out = OpenLibraryData()
        if let s = obj["description"] as? String { out.description = s }
        else { out.description = (obj["description"] as? [String: Any])?["value"] as? String }
        out.subjects = ((obj["subjects"] as? [String]) ?? []).prefix(6).map { $0 }
        return out.description == nil && out.subjects.isEmpty ? nil : out
    }
}
