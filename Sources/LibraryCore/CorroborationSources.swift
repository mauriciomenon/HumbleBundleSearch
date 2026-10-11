import Foundation

/// Fontes consultadas pela CORROBORACAO (Refinement.swift): todas por ISBN,
/// para guardar o que cada uma diz do mesmo livro. Nenhuma decide sozinha —
/// o refinamento escolhe o valor visivel pela concordancia entre fontes.

/// Amazon: pagina de produto pelo ISBN (livro impresso: ASIN = ISBN-10);
/// se nao houver, a busca por ISBN-13 e o primeiro resultado conferido. ISBN
/// brasileiro (978-85/978-65) vai na amazon.com.br, o resto na .com.
public enum AmazonBooks {
    static let agent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 "
        + "(KHTML, like Gecko) Version/18.0 Safari/605.1.15"

    static func host(for isbn13: String) -> String {
        isbn13.hasPrefix("97885") || isbn13.hasPrefix("97865") ? "www.amazon.com.br" : "www.amazon.com"
    }

    public static func fetch(isbn: String) async throws -> EditionDraft? {
        guard let i13 = LibraryDatabase.normalizeISBN(isbn).flatMap({
            $0.count == 13 ? $0 : LibraryDatabase.isbn13Of10($0) }) else { return nil }
        let host = host(for: i13)
        if let i10 = LibraryDatabase.isbn10Of13(i13),
           let d = try await product(host: host, asin: i10), d.matches(i13) { return d }
        // ebook ou ISBN sem pagina propria: busca e confere o primeiro
        // primeiro resultado da busca pode ser patrocinado/"relacionado":
        // so vale se a pagina traz o MESMO ISBN (sem ISBN = nao confere)
        guard let search = try await page("https://\(host)/s?k=\(i13)&i=stripbooks", host: host),
              let asin = firstASIN(search),
              let d = try await product(host: host, asin: asin), d.isbn13Normalized == i13 else { return nil }
        return d
    }

    static func product(host: String, asin: String) async throws -> EditionDraft? {
        do {
            guard let html = try await page("https://\(host)/dp/\(asin)", host: host) else { return nil }
            return parseProduct(html)
        } catch let e as RateGate.HTTPStatus where e.code == 404 {
            return nil
        }
    }

    /// Paginas de produto por execucao: o diario confere 40 livros (≈ 40–80
    /// paginas); um `--corroborate 600` manual nao deve virar uma hora de
    /// trafego seguido da mesma origem. Passou do teto, a Amazon fica de
    /// fora ate a proxima execucao (as outras fontes seguem).
    actor Budget {
        static let shared = Budget()
        private var used = 0
        static let limit = 80
        func take() -> Bool { used += 1; return used <= Self.limit }
    }

    static func page(_ s: String, host: String) async throws -> String? {
        guard let url = URL(string: s) else { return nil }
        guard await Budget.shared.take() else {
            throw RateGate.Blocked(host: host, until: Date().addingTimeInterval(3600))
        }
        var r = URLRequest(url: url, timeoutInterval: 20)
        r.setValue(agent, forHTTPHeaderField: "User-Agent")
        r.setValue(host.hasSuffix(".br") ? "pt-BR,pt;q=0.9" : "en-US,en;q=0.9",
                   forHTTPHeaderField: "Accept-Language")
        r.setValue("1", forHTTPHeaderField: RateGate.noArchiveHeader)
        let (data, _) = try await RateGate.shared.data(for: r)
        let html = String(decoding: data, as: UTF8.self)
        // 200 com captcha: o site barrou — para por um tempo, sem insistir
        if html.contains("/errors/validateCaptcha") || html.contains("api-services-support@amazon.com") {
            await RateGate.shared.blockHost(host, for: 6 * 3600, reason: "captcha")
            throw RateGate.Blocked(host: host, until: Date().addingTimeInterval(6 * 3600))
        }
        return html
    }

    static func firstASIN(_ html: String) -> String? {
        first(#"data-asin="([A-Z0-9]{10})""#, in: html)
    }

    /// Pagina de produto → draft. Separado pra teste sem rede.
    static func parseProduct(_ html: String) -> EditionDraft? {
        let flat = html.replacingOccurrences(of: "\n", with: " ")
        var d = EditionDraft()
        d.source = "amazon"
        if let t = first(#"id="productTitle"[^>]*>\s*([^<]+?)\s*<"#, in: flat) {
            (d.title, d.subtitle) = splitTitle(decode(t))
        }
        // cartoes "rpi-attribute-book_details-<campo>" → valor
        var cards: [String: String] = [:]
        let re = try! NSRegularExpression(
            pattern: #"id="rpi-attribute-book_details-([a-z_0-9]+)".*?rpi-attribute-value">\s*<span>([^<]*)</span>"#)
        for m in re.matches(in: flat, range: NSRange(flat.startIndex..., in: flat)) {
            if let k = Range(m.range(at: 1), in: flat), let v = Range(m.range(at: 2), in: flat),
               cards[String(flat[k])] == nil {
                cards[String(flat[k])] = decode(String(flat[v]))
            }
        }
        d.isbn13 = cards["isbn13"].flatMap(LibraryDatabase.normalizeISBN)
        d.isbn10 = cards["isbn10"].flatMap(LibraryDatabase.normalizeISBN)
        d.publisher = cards["publisher"]
        d.pages = (cards["fiona_pages"] ?? cards["number_of_pages"] ?? cards["pages"])
            // "1,024 pages" / "1.024 páginas": separador de milhar
            .flatMap { first(#"(\d[\d.,]*)"#, in: $0) }.flatMap { Int($0.filter(\.isNumber)) }
        d.language = cards["language"]
        d.pubDate = cards["publication_date"].flatMap { first(#"(\d{4})"#, in: $0) }
        // autores: so os com papel "Autor"/"Author" (tradutor nao e autor)
        let authorRe = try! NSRegularExpression(
            pattern: #"<span class="author[^"]*".*?<a[^>]*>([^<]+)</a>.*?<span class="contribution"[^>]*>\s*<span[^>]*>\s*\(([^)]*)\)"#)
        for m in authorRe.matches(in: flat, range: NSRange(flat.startIndex..., in: flat)) {
            guard let n = Range(m.range(at: 1), in: flat), let r = Range(m.range(at: 2), in: flat) else { continue }
            let role = flat[r].lowercased()
            if role.contains("autor") || role.contains("author") {
                let name = decode(String(flat[n])).trimmingCharacters(in: .whitespaces)
                if !name.isEmpty, !d.authors.contains(name) { d.authors.append(name) }
            }
        }
        d.normalizeISBNs()
        return d.title == nil && d.isbn13 == nil ? nil : d
    }

    /// "Titulo: Subtitulo" → (titulo, subtitulo); tira o que a loja cola no
    /// titulo (" - Tradução de …", " (Portuguese Edition)", " (English Edition)").
    static func splitTitle(_ raw: String) -> (String, String?) {
        var t = raw
        for noise in [#"\s+-\s+Tradu[çc][ãa]o\b.*$"#, #"\s*\((Portuguese|English|Edição em|Edicao em)[^)]*\)\s*$"#] {
            t = t.replacingOccurrences(of: noise, with: "", options: [.regularExpression, .caseInsensitive])
        }
        guard let r = t.range(of: ": ") else { return (t, nil) }
        let sub = t[r.upperBound...].trimmingCharacters(in: .whitespaces)
        return (String(t[..<r.lowerBound]), sub.isEmpty ? nil : sub)
    }

    static func first(_ pattern: String, in s: String) -> String? {
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)),
              let r = Range(m.range(at: 1), in: s) else { return nil }
        return String(s[r])
    }

    static func decode(_ s: String) -> String {
        s.replacingOccurrences(of: "&amp;", with: "&").replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&lrm;", with: "")
            .replacingOccurrences(of: "&rlm;", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// BrasilAPI (/api/isbn/v1): agrega CBL (agencia brasileira do ISBN) e
/// Mercado Editorial — a fonte para livros brasileiros que Google/OpenLibrary
/// mal conhecem. So para ISBN 978-85 / 978-65.
public enum BrasilAPI {
    /// ISBN nao brasileiro: a fonte nem e consultada. Erro (nao nil) para
    /// nao contar como "respondeu" — offline, o nil daqui marcava o livro
    /// como conferido/sem resultado por 30–90 dias sem rede nenhuma.
    public struct NotApplicable: Error {}

    public static func fetch(isbn: String) async throws -> EditionDraft? {
        guard let i13 = LibraryDatabase.normalizeISBN(isbn).flatMap({
            $0.count == 13 ? $0 : LibraryDatabase.isbn13Of10($0) }),
              i13.hasPrefix("97885") || i13.hasPrefix("97865"),
              let url = URL(string: "https://brasilapi.com.br/api/isbn/v1/\(i13)?providers=cbl,mercado-editorial")
        else { throw NotApplicable() }
        do {
            let (data, _) = try await RateGate.shared.data(from: url)
            return parse(data)
        } catch let e as RateGate.HTTPStatus where e.code == 404 {
            return nil
        }
    }

    static func parse(_ data: Data) -> EditionDraft? {
        guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        var d = EditionDraft()
        d.source = "brasilapi:" + ((o["provider"] as? String) ?? "?")
        d.title = o["title"] as? String
        d.subtitle = o["subtitle"] as? String
        // o CBL junta "titulo: subtitulo" num campo so
        if d.subtitle == nil, let t = d.title, t.contains(": ") {
            (d.title, d.subtitle) = AmazonBooks.splitTitle(t)
        }
        d.authors = (o["authors"] as? [String]) ?? []
        d.publisher = o["publisher"] as? String
        d.description = (o["synopsis"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        d.pubDate = (o["year"] as? Int).map(String.init)
        // 0 = "nao sei" no CBL, nao um livro de zero paginas
        d.pages = (o["page_count"] as? Int).flatMap { $0 > 0 ? $0 : nil }
        d.place = o["location"] as? String
        d.isbn13 = o["isbn"] as? String
        d.cover = o["cover_url"] as? String
        d.normalizeISBNs()
        return d.title == nil ? nil : d
    }
}

extension EditionDraft {
    /// O draft fala do ISBN pedido (ou nao traz ISBN para conferir — ai so
    /// vale se a fonte foi consultada pelo proprio ISBN, o que e o caso).
    func matches(_ isbn13: String) -> Bool {
        guard let mine = isbn13Normalized else { return true }
        return mine == isbn13
    }

    var isbn13Normalized: String? {
        isbn13.flatMap(LibraryDatabase.normalizeISBN).flatMap {
            $0.count == 13 ? $0 : LibraryDatabase.isbn13Of10($0) }
    }
}
