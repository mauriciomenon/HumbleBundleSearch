import Foundation
import GRDB
#if canImport(PDFKit)
import PDFKit
#endif

/// Metadados lidos do PROPRIO arquivo do livro, sem rede.
/// EPUB: o OPF que a editora escreveu (titulo, autores, editora, data,
/// idioma, sinopse, ISBN). PDF: so o ISBN impresso na pagina de creditos —
/// titulo/autor do PDF costumam ser lixo ("Microsoft Word - cap1.doc").
public struct LocalBookMeta: Sendable, Equatable {
    public var title: String?
    public var authors: [String] = []
    public var publisher: String?
    public var date: String?
    public var language: String?
    public var description: String?
    /// ISBN-13 validos achados (convertidos de ISBN-10 quando preciso).
    public var isbns: [String] = []
    /// Um ISBN so quando ha exatamente um: livro que lista impresso + ebook
    /// + outra edicao nao diz qual e "o" dele.
    public var isbn: String? { Set(isbns).count == 1 ? isbns.first : nil }
}

public enum LocalMetadata {
    public static func read(path: String, format: String) -> LocalBookMeta? {
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        switch format.lowercased() {
        case "epub": return epub(path)
        case "pdf": return pdf(path)
        default: return nil
        }
    }

    static func epub(_ path: String) -> LocalBookMeta? {
        guard let container = BookCoverExtractor.unzipRead(path, "META-INF/container.xml"),
              let opf = BookCoverExtractor.rootfilePath(from: container),
              let data = BookCoverExtractor.unzipRead(path, opf) else { return nil }
        return parseOPF(data)
    }

    /// OPF (EPUB 2 e 3) → metadados. Autores: dc:creator sem papel ou com
    /// papel "aut" (EPUB2 opf:role; EPUB3 <meta refines property="role">) —
    /// editor/ilustrador/tradutor nao viram autor.
    public static func parseOPF(_ data: Data) -> LocalBookMeta {
        let p = OPFParser()
        let x = XMLParser(data: data)
        x.shouldProcessNamespaces = true
        x.delegate = p
        x.parse()
        var m = LocalBookMeta()
        m.title = p.titles.first.map { cleanTitle(clean($0)) }
        var seen = Set<String>()
        m.authors = p.creators.filter { c in
            let role = (c.role ?? c.id.flatMap { p.roles[$0] })?.lowercased()
            return role == nil || role == "aut"
        }.flatMap { splitAuthors(clean($0.name)) }
         .filter { !$0.isEmpty && !isPlaceholder($0) && seen.insert($0.lowercased()).inserted }
        m.publisher = p.publisher.map(clean).flatMap { $0.isEmpty ? nil : $0 }
        m.date = p.date.map(clean).flatMap { $0.count >= 4 ? $0 : nil }
        m.language = p.language.map(clean)
        m.description = p.synopsis.map(stripHTML).flatMap { $0.count >= 40 ? $0 : nil }
        m.isbns = p.identifiers.compactMap(isbn13)
        if let t = m.title, isPlaceholder(t) { m.title = nil }
        return m
    }

    #if canImport(PDFKit)
    static func pdf(_ path: String) -> LocalBookMeta? {
        guard let doc = PDFDocument(url: URL(fileURLWithPath: path)) else { return nil }
        // a pagina de creditos fica nas primeiras; alguns poem no fim
        var text = ""
        let n = doc.pageCount
        // PDF curto (< 12 paginas): o intervalo do fim ficava invertido e
        // derrubava o processo — conjunto de indices validos, sem repetir
        let pages = Set(0..<min(n, 12)).union(Set(max(0, n - 3)..<max(0, n))).sorted()
        for i in pages { text += (doc.page(at: i)?.string ?? "") + "\n" }
        var m = LocalBookMeta()
        m.isbns = isbns(inText: text)
        return m.isbns.isEmpty ? nil : m
    }
    #else
    static func pdf(_ path: String) -> LocalBookMeta? { nil }
    #endif

    /// "ISBN: 978-1-492-08689-5", "ISBN-13 9781492086895", "ISBN 1-4920-8689-X"
    /// — so com o rotulo ISBN perto (numero solto pode ser outra coisa) e
    /// checksum valido; ISBN-10 vira 13.
    public static func isbns(inText text: String) -> [String] {
        let re = try! NSRegularExpression(
            pattern: #"ISBN(?:-1[03])?[:\s]*((?:97[89][\s\-]?)?(?:\d[\s\-]?){9}[\dXx])"#)
        let ns = text as NSString
        var out: [String] = []
        for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            if let i = isbn13(ns.substring(with: m.range(at: 1))), !out.contains(i) { out.append(i) }
        }
        return out
    }

    /// "urn:isbn:978…", "978-…", "0-596-…" → ISBN-13 valido.
    static func isbn13(_ raw: String) -> String? {
        let s = raw.lowercased().replacingOccurrences(of: "urn:isbn:", with: "")
        guard let n = LibraryDatabase.normalizeISBN(s) else { return nil }
        return n.count == 13 ? n : LibraryDatabase.isbn13Of10(n)
    }

    static func clean(_ s: String) -> String {
        s.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// "Mastering X_Third Edition", "The Linux Command Line, 2nd Edition",
    /// "Y - Second Edition" → sem o sufixo de edicao (a edicao e outro dado).
    static func cleanTitle(_ s: String) -> String {
        let ordinal = #"(?:\d+(?:st|nd|rd|th)|first|second|third|fourth|fifth|sixth|seventh|eighth|ninth|tenth)"#
        let t = s.replacingOccurrences(of: #"[\s_,:\-–(]+"# + ordinal + #"\s+edition\)?\s*$"#,
                                       with: "", options: [.regularExpression, .caseInsensitive])
        let out = clean(t.replacingOccurrences(of: "_", with: " "))
        // sobrou 1 palavra ("The Second Edition" → "The"): era o titulo
        return out.split(separator: " ").count >= 2 ? out : clean(s.replacingOccurrences(of: "_", with: " "))
    }

    /// Um dc:creator com varios nomes ("A, B, and C", "A and B", "A | B",
    /// "A & B") vira a lista; "Mr."/"Dr." sai. "Sobrenome, Nome" (uma so
    /// virgula, sem "and") fica inteiro.
    static func splitAuthors(_ s: String) -> [String] {
        var parts = s.components(separatedBy: " | ")
        parts = parts.flatMap { p -> [String] in
            let hasAnd = p.range(of: #"\s(and|&)\s"#, options: .regularExpression) != nil
            guard hasAnd || p.filter({ $0 == "," }).count >= 2 else { return [p] }
            return p.replacingOccurrences(of: #",?\s+(and|&)\s+"#, with: ",", options: .regularExpression)
                .components(separatedBy: ",")
        }
        return parts.map {
            clean($0).replacingOccurrences(of: #"^(mr|mrs|ms|dr|prof)\.?\s+"#, with: "",
                                           options: [.regularExpression, .caseInsensitive])
        }.filter { !$0.isEmpty }
    }

    static func isPlaceholder(_ s: String) -> Bool {
        ["unknown", "untitled", "desconhecido", "sem titulo", "author", "anonymous"].contains(s.lowercased())
    }

    static func stripHTML(_ s: String) -> String {
        var t = s.replacingOccurrences(of: #"<br\s*/?>|</p>"#, with: "\n", options: [.regularExpression, .caseInsensitive])
        t = t.replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
        for (e, c) in ["&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&#39;": "'", "&apos;": "'", "&nbsp;": " "] {
            t = t.replacingOccurrences(of: e, with: c)
        }
        return t.split(separator: "\n").map { clean(String($0)) }.filter { !$0.isEmpty }.joined(separator: "\n")
    }
}

private final class OPFParser: NSObject, XMLParserDelegate {
    struct Creator { var name: String; var role: String?; var id: String? }
    var titles: [String] = [], creators: [Creator] = [], identifiers: [String] = []
    var publisher: String?, date: String?, language: String?, synopsis: String?
    var roles: [String: String] = [:]   // EPUB3: id do creator → papel
    private var text = "", inMetadata = false
    private var creatorRole: String?, creatorId: String?, metaRefines: String?, metaProperty: String?

    func parser(_ p: XMLParser, didStartElement el: String, namespaceURI: String?,
                qualifiedName: String?, attributes a: [String: String]) {
        if el == "metadata" { inMetadata = true }
        text = ""
        if el == "creator" {
            creatorRole = a["role"] ?? a["opf:role"]
            creatorId = a["id"]
        }
        if el == "meta" {
            metaRefines = a["refines"].map { String($0.drop { $0 == "#" }) }
            metaProperty = a["property"]
        }
    }

    func parser(_ p: XMLParser, foundCharacters s: String) { text += s }
    func parser(_ p: XMLParser, foundCDATA d: Data) { text += String(decoding: d, as: UTF8.self) }

    func parser(_ p: XMLParser, didEndElement el: String, namespaceURI: String?, qualifiedName: String?) {
        guard inMetadata else { return }
        let v = text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch el {
        case "title": if !v.isEmpty { titles.append(v) }
        case "creator": if !v.isEmpty { creators.append(.init(name: v, role: creatorRole, id: creatorId)) }
        case "publisher": publisher = publisher ?? v
        case "date": date = date ?? v
        case "language": language = language ?? v
        case "description": synopsis = synopsis ?? v
        case "identifier": identifiers.append(v)
        case "meta":
            if metaProperty == "role", let id = metaRefines { roles[id] = v }
        case "metadata": inMetadata = false
        default: break
        }
        text = ""
    }
}

extension LibraryDatabase {
    /// Livro com arquivo no disco: metadados do arquivo viram candidatos
    /// (fonte "arquivo") e o refinamento decide; ISBN ausente e preenchido
    /// pelo do arquivo; a capa do arquivo (alta resolucao, a da editora)
    /// vira a escolhida, menos onde voce escolheu outra a mao.
    @discardableResult
    public func enrichFromLocalFiles(editionIds: [Int64]? = nil) async throws
        -> (editions: Int, changed: Int, isbns: Int, covers: Int) {
        let rows: [(Int64, Int64, String, String)] = try await db.read { d in
            let filter = editionIds.map { "AND e.id IN (\($0.map(String.init).joined(separator: ",")))" } ?? ""
            return try Row.fetchAll(d, sql: """
                SELECT e.id AS eid, e.work_id AS wid, dl.local_path AS path, lower(dl.format) AS fmt
                FROM editions e JOIN items i ON i.edition_id = e.id
                JOIN downloads dl ON dl.item_id = i.id
                WHERE dl.local_path IS NOT NULL AND lower(dl.format) IN ('epub','pdf') \(filter)
                ORDER BY e.id, CASE lower(dl.format) WHEN 'epub' THEN 0 ELSE 1 END
                """).map { ($0["eid"], $0["wid"], $0["path"], $0["fmt"]) }
        }
        var done = Set<Int64>(), changed = 0, isbns = 0, covers = 0
        for (eid, wid, path, fmt) in rows where !done.contains(eid) {
            if Task.isCancelled { break }
            // EPUB primeiro (ORDER BY); sem metadado util, tenta o PDF
            guard let m = autoreleasepool(invoking: { LocalMetadata.read(path: path, format: fmt) }) else { continue }
            done.insert(eid)
            let filled = try await db.write { d -> Bool in
                let put = { (f: Refinement.Field, id: Int64, v: String?) in
                    if let v, !v.isEmpty { try Self.putCandidate(d, f, id: id, source: "arquivo", value: v) }
                }
                // titulo "X: Y" com Y = subtitulo ja gravado: vota so X
                // (senao a ficha mostrava o subtitulo duas vezes)
                let sub = try String.fetchOne(d, sql: "SELECT subtitle FROM works WHERE id = ?", arguments: [wid])
                try put(.title, wid, m.title.map { Self.titleWithoutSubtitle($0, subtitle: sub) })
                if !m.authors.isEmpty {
                    try put(.authors, wid, String(decoding: try JSONEncoder().encode(m.authors), as: UTF8.self))
                }
                try put(.publisher, eid, m.publisher)
                // ano NAO: dc:date do EPUB costuma ser a data de producao do
                // ebook (medido: 2003→2023, 2020→2025 numa copia do banco)
                // idioma so onde falta (OPF da Packt traz "bn-IN" em livro ingles)
                if try String.fetchOne(d, sql: "SELECT NULLIF(language,'') FROM editions WHERE id = ?",
                                       arguments: [eid]) == nil {
                    try put(.language, eid, m.language)
                }
                try put(.description, wid, m.description)
                // ISBN: so preenche o que falta (trocar ISBN e decisao de
                // casamento, nao de voto)
                guard let isbn = m.isbn, try String.fetchOne(d, sql: """
                    SELECT COALESCE(NULLIF(isbn13,''), NULLIF(isbn10,'')) FROM editions WHERE id = ?
                    """, arguments: [eid]) == nil else { return false }
                try Self.setSource(d, "arquivo")
                try d.execute(sql: "UPDATE editions SET isbn13 = ?, isbn10 = COALESCE(isbn10, ?) WHERE id = ?",
                              arguments: [isbn, LibraryDatabase.isbn10Of13(isbn), eid])
                return true
            }
            if filled { isbns += 1 }
            if !(try refine(editionId: eid)).isEmpty { changed += 1 }
        }
        covers = try await preferFileCovers(editionIds: editionIds)
        Log.write("enrich", "arquivos locais: \(done.count) livros lidos, \(changed) com dados corrigidos, "
                  + "\(isbns) ISBNs preenchidos, \(covers) capas trocadas pela do arquivo")
        return (done.count, changed, isbns, covers)
    }

    /// "Penetration Testing: A Hands-On Introduction" com subtitulo
    /// "A Hands-On Introduction" → "Penetration Testing".
    static func titleWithoutSubtitle(_ title: String, subtitle: String?) -> String {
        guard let sub = subtitle, !sub.isEmpty, let r = title.range(of: ": ") else { return title }
        let after = String(title[r.upperBound...])
        return normalizeTitle(after) == normalizeTitle(sub) ? String(title[..<r.lowerBound]) : title
    }

    /// Capa do arquivo como escolhida, menos onde a escolha foi manual.
    /// Extrai a capa de quem ainda nao tem a versao do arquivo.
    @discardableResult
    public func preferFileCovers(editionIds: [Int64]? = nil) async throws -> Int {
        _ = try await extractLocalCovers()
        let filter = editionIds.map { "AND c.edition_id IN (\($0.map(String.init).joined(separator: ",")))" } ?? ""
        let swaps: [(Int64, String)] = try await db.read { d in
            try Row.fetchAll(d, sql: """
                SELECT c.edition_id AS eid, c.url FROM edition_covers c
                WHERE c.source = 'book' AND c.selected = 0 \(filter)
                  AND NOT EXISTS (SELECT 1 FROM field_sources fs WHERE fs.subject = 'edition'
                                  AND fs.subject_id = c.edition_id AND fs.field = 'capa'
                                  AND fs.source LIKE '%manual%')
                GROUP BY c.edition_id
                """).map { ($0["eid"], $0["url"]) }
        }
        for (eid, url) in swaps { _ = try addCoverCandidate(eid, url: url, source: "book", select: true) }
        return swaps.count
    }
}
