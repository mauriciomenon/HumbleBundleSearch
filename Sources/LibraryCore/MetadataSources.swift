import Foundation

/// A cadeia de fontes de metadados — UM lugar. Antes "Google, senao
/// OpenLibrary" estava copiado em 7 pontos do enrich e, quando o Google
/// ficou sem cota e o OpenLibrary nao conhecia os ISBNs de ebook, nao
/// havia mais nada atras: 197 livros ficaram so com o titulo do Humble.
///
/// Regras da cadeia:
/// - fontes em ordem; erro (host bloqueado, rede, quota) ou nada → proxima.
///   Uma fonte fora do ar nunca derruba a busca.
/// - resultado so vale se o titulo bate (titleMatches) — fonte que devolve
///   "o livro mais parecido" nao para a cadeia com o livro errado.
/// - nenhuma fonte exige chave: Google entra quando ha chave (Ajustes) e,
///   sem ela, e pulado pelo bloqueio do RateGate sem custo.
public enum MetadataSources {
    public typealias Source = @Sendable (String) async throws -> EditionDraft?

    /// Busca por titulo: Google → OpenLibrary → Apple Books → Amazon (por
    /// ultimo: pagina raspada, orcamento curto; desligavel em Ajustes).
    public static let titleChain: [(name: String, fetch: Source)] = [
        ("google", { try await GoogleBooks.fetch(title: $0) }),
        ("openlibrary", { try await OpenLibrary.search(title: $0) }),
        ("apple", { try await AppleBooks.search(title: $0) }),
        ("amazon", { try await AmazonBooks.search(title: $0) }),
    ]

    /// Busca por ISBN: Google → OpenLibrary (o Apple nao indexa ISBN de
    /// ebook — a busca por titulo cobre o resto).
    /// CBL (BrasilAPI) antes do OpenLibrary: para ISBN brasileiro o OL
    /// devolve o ORIGINAL em ingles ("Python Fluente" Novatec → "Fluent
    /// Python" O'Reilly). Para ISBN de fora o CBL nem faz requisicao.
    public static let isbnChain: [(name: String, fetch: Source)] = [
        ("google", { try await GoogleBooks.fetch(isbn: $0) }),
        ("brasilapi", { try await BrasilAPI.fetch(isbn: $0) }),
        ("openlibrary", { try await OpenLibrary.searchISBN($0) }),
    ]

    /// NENHUMA fonte respondeu (sem internet, todas barradas): nao e "livro
    /// nao encontrado". Quem marca "ja tentei" NAO pode marcar nesse caso —
    /// senao uma rodada offline trava centenas de livros por 30 dias.
    public struct Unreachable: Error, CustomStringConvertible {
        public init() {}
        // no log aparecia "Unreachable()" — parecia defeito do app
        public var description: String {
            "nenhuma fonte respondeu agora (fora do ar ou em pausa) — tenta de novo depois"
        }
    }

    public static func byTitle(_ title: String) async throws -> EditionDraft? {
        try await byTitle(title, payee: nil)
    }

    /// `payee` = editora que a Humble informa. Resultado de OUTRA editora
    /// e homonimo ("The Shape of Data", No Starch x "The Shape of the
    /// Data", outro livro no OpenLibrary): a cadeia segue pra proxima
    /// fonte em vez de parar no livro errado.
    public static func byTitle(_ title: String, payee: String?) async throws -> EditionDraft? {
        try await first(titleChain, title, accept: titleAccept(title, payee: payee))
    }

    /// Resultado e o livro pedido: titulo bate e editora nao conflita.
    /// Memoria entre fontes: livro recusado por ser de OUTRA editora nao
    /// volta por uma fonte seguinte que nao informa editora (Apple) —
    /// "Threat Modeling" O'Reilly: OpenLibrary trouxe o Shostack (Wiley),
    /// recusado; o Apple trazia o mesmo Shostack sem editora e passava.
    static func titleAccept(_ title: String, payee: String?) -> (EditionDraft) -> Bool {
        final class Seen { var rejectedAuthors = Set<String>() }
        let seen = Seen()
        func key(_ name: String) -> String { LibraryDatabase.normalizeTitle(name) }
        return { d in
            guard let t = d.title, LibraryDatabase.titleMatches(title, t) else { return false }
            let pubs = d.publishers + [d.publisher].compactMap { $0 }
            if LibraryDatabase.publisherConflicts(payee: payee, publishers: pubs) {
                seen.rejectedAuthors.formUnion(d.authors.map(key))
                return false
            }
            // mesmo(s) autor(es) do homonimo ja recusado = mesmo livro errado
            if !d.authors.isEmpty,
               !seen.rejectedAuthors.isDisjoint(with: d.authors.map(key)) {
                return false
            }
            return true
        }
    }

    /// O ISBN ja e a garantia de identidade (cada fonte confere o ISBN).
    public static func byISBN(_ isbn: String) async throws -> EditionDraft? {
        try await first(isbnChain, isbn) { _ in true }
    }

    /// Primeira fonte que responde algo aceitavel. Erro de uma fonte so
    /// passa a vez; se TODAS falharam sem responder, lanca `Unreachable`.
    static func first(_ chain: [(name: String, fetch: Source)], _ query: String,
                      accept: (EditionDraft) -> Bool) async throws -> EditionDraft? {
        var failed = false
        var asked = false
        for source in chain {
            if Task.isCancelled { return nil }
            do {
                let d = try await source.fetch(query)
                asked = true
                if let d, accept(d) { return d }
            } catch let e as RateGate.HTTPStatus where e.code == 404 || e.code == 410 {
                asked = true
                continue // "nao existe" e resposta
            } catch is SourceDisabled {
                continue // desligada em Ajustes: nao perguntou, nao falhou
            } catch is BrasilAPI.NotApplicable {
                continue // ISBN nao brasileiro: a fonte nao se aplica, nao falhou
            } catch {
                failed = true
                continue // bloqueio, rede, quota: proxima fonte
            }
        }
        // "nao achei" so vale quando NENHUMA fonte falhou: Google sem cota +
        // OpenLibrary sem o livro gravava 30 dias de espera para um livro que
        // o Google nunca chegou a procurar (341 pendentes sem nunca serem tentados).
        // Nenhuma perguntada (todas desligadas/nao se aplicam): tambem nao e
        // "ninguem tem" — senao o livro entrava em espera de ate 180 dias e
        // religar as fontes nao adiantava (revisao codex, 14/10).
        if failed || !asked { throw Unreachable() }
        return nil
    }
}

/// Apple Books (API publica do iTunes Search, sem chave). Catalogo de
/// ebooks — cobre Packt, O'Reilly, No Starch, Manning, Wiley que o
/// OpenLibrary nao tem. Medido em 20 obras sem autor: 17 acertos.
public enum AppleBooks {
    public static func search(title: String) async throws -> EditionDraft? {
        // titulo de uma palavra ("Rust") casa com qualquer livro do tema
        // e o Apple nao devolve editora pra desempatar — nao arrisca
        let words = title.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        guard words.count >= 2 else { throw BrasilAPI.NotApplicable() } // nao perguntou: nao conta como "ninguem tem"
        var c = URLComponents(string: "https://itunes.apple.com/search")!
        c.queryItems = [
            URLQueryItem(name: "term", value: title),
            URLQueryItem(name: "entity", value: "ebook"),
            URLQueryItem(name: "limit", value: "5"),
        ]
        let (data, _) = try await RateGate.shared.data(from: c.url!)
        return parse(data, title: title)
    }

    /// Sinopse do Apple para um livro que JA tem autor conhecido. Ultima
    /// fonte de sinopse: Google e OpenLibrary nao tem a de muito ebook
    /// Packt/Apress/Pearson (ensaio com rede, 14/10), o Apple tem.
    public static func synopsis(title: String, authors: [String]) async throws -> String? {
        let words = title.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        guard words.count >= 2, !authors.isEmpty else { return nil }
        var c = URLComponents(string: "https://itunes.apple.com/search")!
        c.queryItems = [
            URLQueryItem(name: "term", value: title),
            URLQueryItem(name: "entity", value: "ebook"),
            URLQueryItem(name: "limit", value: "5"),
        ]
        let (data, _) = try await RateGate.shared.data(from: c.url!)
        return pickSynopsis(data, title: title, authors: authors)
    }

    /// Titulo principal identico E pelo menos um autor em comum (sobrenome):
    /// o Apple nao informa editora, entao o autor e a trava contra pegar a
    /// sinopse de um homonimo. Varios candidatos que passam: o mais longo.
    static func pickSynopsis(_ data: Data, title: String, authors: [String]) -> String? {
        func lastNames(_ names: [String]) -> Set<String> {
            Set(names.compactMap { n in
                n.split(whereSeparator: { $0 == " " || $0 == "." }).last
                    .map { LibraryDatabase.normalizeTitle(String($0)) }
            }.filter { $0.count >= 2 })
        }
        let known = lastNames(authors)
        guard !known.isEmpty else { return nil }
        return drafts(data, title: title)
            .filter { !lastNames($0.authors).isDisjoint(with: known) }
            .compactMap { $0.description }
            .filter { $0.count >= 80 }
            .max(by: { $0.count < $1.count })
    }

    /// Resultado cujo titulo bate; separado pra teste sem rede. Dois
    /// resultados que batem com AUTORES diferentes = livros homonimos
    /// ("SQL Pocket Guide" da O'Reilly x autopublicado) e o Apple nao
    /// devolve editora pra desempatar: nao chuta, devolve nil.
    static func parse(_ data: Data, title: String) -> EditionDraft? {
        let matches = drafts(data, title: title)
        let authorSets = Set(matches.map {
            $0.authors.map { $0.lowercased() }.sorted().joined(separator: ";")
        })
        guard authorSets.count == 1 else { return nil }
        return matches.first
    }

    static func drafts(_ data: Data, title: String) -> [EditionDraft] {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = obj["results"] as? [[String: Any]] else { return [] }
        var out: [EditionDraft] = []
        for r in results {
            guard let name = r["trackName"] as? String else { continue }
            // Apple junta "Titulo: Subtitulo" no trackName; as outras
            // fontes devolvem o titulo sem subtitulo e o titleMatches e
            // estrito com sufixo longo — compara tambem so o titulo
            let parts = name.split(separator: ":", maxSplits: 1)
            // Apple nao devolve editora: so o titulo protege. "Contem /
            // esta contido" errou 3 em 84 ("The Android Malware Book" x
            // "Android Malware", "Microsoft Sentinel" x "... in Action").
            // Aqui o titulo principal tem que ser IGUAL (fora a edicao).
            guard sameMainTitle(title, name) else { continue }
            var d = EditionDraft()
            d.source = "apple_books"
            d.sourceId = (r["trackId"] as? Int).map(String.init)
            d.title = parts.first.map { $0.trimmingCharacters(in: .whitespaces) }
            if parts.count > 1 {
                d.subtitle = parts[1].trimmingCharacters(in: .whitespaces)
            }
            d.authors = splitAuthors(r["artistName"] as? String ?? "")
            if let rel = r["releaseDate"] as? String, rel.count >= 4 {
                d.pubDate = String(rel.prefix(4))
            }
            d.description = (r["description"] as? String).map(stripHTML)
            d.categories = ((r["genres"] as? [String]) ?? [])
                .filter { $0 != "Books" }.prefix(4).map { $0 }
            // artwork vem em 100px; o CDN entrega qualquer tamanho no path
            d.cover = (r["artworkUrl100"] as? String)?
                .replacingOccurrences(of: "100x100bb", with: "600x600bb")
            out.append(d)
        }
        return out
    }

    /// Titulo principal (antes do ":") igual, ignorando so o marcador de
    /// edicao: "Web Application Security, 2nd Edition" = "Web Application
    /// Security"; "Linux Basics for Hackers: Getting Started…" = "Linux
    /// Basics for Hackers"; "Microsoft Sentinel" ≠ "Microsoft Sentinel in
    /// Action".
    static func sameMainTitle(_ a: String, _ b: String) -> Bool {
        func core(_ s: String) -> String {
            // "Data Structures & Algorithms" = "Data Structures and Algorithms"
            let s = s.replacingOccurrences(of: " & ", with: " and ")
            var m = s.split(separator: ":", maxSplits: 1).first.map(String.init) ?? s
            m = m.replacingOccurrences(
                of: #"[,(\-–]?\s*(\d+(st|nd|rd|th)|first|second|third|fourth|fifth|sixth|seventh|eighth|ninth|tenth)\s+(edition|ed\.?)\)?"#,
                with: "", options: [.regularExpression, .caseInsensitive])
            m = m.replacingOccurrences(of: #",?\s*\d+/e\b"#, with: "",
                                       options: [.regularExpression, .caseInsensitive])
            return LibraryDatabase.normalizeTitle(m)
        }
        let x = core(a), y = core(b)
        return !x.isEmpty && x == y
    }

    /// "Laura Bell, Michael Brunton-Spall & Jim Bird" → 3 autores.
    static func splitAuthors(_ s: String) -> [String] {
        s.replacingOccurrences(of: " & ", with: ", ")
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    /// Sinopse do Apple vem com <b>, <br />, <i> — texto puro no banco.
    static func stripHTML(_ s: String) -> String {
        s.replacingOccurrences(of: "<br */?>", with: "\n", options: .regularExpression)
            .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
