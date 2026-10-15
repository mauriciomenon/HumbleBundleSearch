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
    /// Escolha entre os candidatos do arquivo (ebook do formato > impresso).
    public var isbnChoice: ISBNChoice?
    public var asin: String?
    /// Escolhido com rotulo; sem escolha, so quando ha exatamente um:
    /// livro que lista impresso + ebook sem rotulo nao diz qual e "o" dele.
    /// Numero solto (confianca baixa) nao conta.
    public var isbn: String? {
        if let c = isbnChoice { return c.confidence > .low ? c.isbn13 : nil }
        return Set(isbns).count == 1 ? isbns.first : nil
    }
}

public enum LocalMetadata {
    /// `filenameFallback`: sem metadado embutido, tenta o nome do arquivo
    /// (ultimo recurso — nome renomeado pelo organizador so ecoa o banco).
    public static func read(path: String, format: String, filenameFallback: Bool = true) -> LocalBookMeta? {
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        let m: LocalBookMeta?
        switch format.lowercased() {
        case "epub": m = epub(path)
        case "pdf": m = pdf(path)
        case "mobi", "azw", "azw3", "prc": m = mobi(path)
        default: return nil
        }
        return filenameFallback ? withFilename(m, path) : m
    }

    /// Completa so o que o arquivo nao trouxe.
    static func withFilename(_ m: LocalBookMeta?, _ path: String) -> LocalBookMeta? {
        let f = fromFilename(path)
        guard f.title != nil || !f.isbns.isEmpty else { return m }
        var out = m ?? LocalBookMeta()
        if out.title == nil && out.authors.isEmpty {
            out.title = f.title
            out.authors = f.authors
        }
        out.publisher = out.publisher ?? f.publisher
        out.date = out.date ?? f.date
        if out.isbnChoice?.verdict != .chosen && out.isbns.isEmpty && !f.isbns.isEmpty {
            out.isbns = f.isbns
            out.isbnChoice = f.isbnChoice
        }
        return out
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
        // so identificador que e numero (uuid/calibre:123 viravam "invalido")
        let cands = p.identifiers.filter {
            $0.range(of: #"^(urn:isbn:|isbn:?)?\s*[0-9Xx\- ]+$"#, options: [.regularExpression, .caseInsensitive]) != nil
        }.flatMap { candidates(inText: $0, assumeLabeled: true) }
        if !cands.isEmpty { m.isbnChoice = chooseISBN(cands, format: "epub") }
        if let t = m.title, isPlaceholder(t) { m.title = nil }
        return m
    }

    #if canImport(PDFKit)
    static func pdf(_ path: String) -> LocalBookMeta? {
        guard let doc = PDFDocument(url: URL(fileURLWithPath: path)) else { return nil }
        let n = doc.pageCount
        func text(_ pages: Range<Int>) -> String {
            pages.map { doc.page(at: $0)?.string ?? "" }.joined(separator: "\n")
        }
        // Subject/Keywords as vezes trazem o ISBN do ebook
        let attrs = doc.documentAttributes ?? [:]
        let meta = [PDFDocumentAttribute.subjectAttribute, .keywordsAttribute].compactMap { k -> String? in
            (attrs[k] as? String) ?? (attrs[k] as? [String])?.joined(separator: " ")
        }.joined(separator: "\n")
        var cands = candidates(inText: meta, assumeLabeled: true).map { c -> ISBNCandidate in
            var c = c; c.position = -1; return c
        }
        // a pagina de creditos fica nas primeiras; alguns poem no fim. O fim
        // so se o comeco nao tem ISBN valido: la ficam os "outros livros da
        // editora" (Packt), que virariam conflito. Intervalo do fim sem
        // sobrepor (PDF curto derrubava o processo com intervalo invertido)
        let front = min(n, 12)
        cands += candidates(inText: text(0..<front))
        if !cands.contains(where: \.valid) { cands += candidates(inText: text(max(front, n - 3)..<n)) }
        guard !cands.isEmpty else { return nil }
        var m = LocalBookMeta()
        m.isbns = cands.filter { $0.valid && $0.labeled }.map(\.isbn13).reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
        m.isbnChoice = chooseISBN(cands, format: "pdf")
        return m
    }
    #else
    static func pdf(_ path: String) -> LocalBookMeta? { nil }
    #endif

    static func mobi(_ path: String) -> LocalBookMeta? {
        guard let raw = try? Data(contentsOf: URL(fileURLWithPath: path), options: .alwaysMapped) else { return nil }
        return parseMOBI(raw)
    }

    /// EXTH do MOBI/AZW3 (mesmo parser da capa): 503 titulo, 100 autor,
    /// 101 editora, 106 data, 104 ISBN, 113 ASIN.
    public static func parseMOBI(_ raw: Data) -> LocalBookMeta? {
        guard let f = BookCoverExtractor.MobiFile(raw) else { return nil }
        var m = LocalBookMeta()
        m.title = (f.strings(503).first ?? f.fullName).map { cleanTitle(clean($0)) }
        if let t = m.title, t.isEmpty || isPlaceholder(t) { m.title = nil }
        var seen = Set<String>()
        m.authors = f.strings(100).flatMap { splitAuthors(clean($0)) }
            .filter { !isPlaceholder($0) && seen.insert($0.lowercased()).inserted }
        m.publisher = f.strings(101).first.map(clean).flatMap { $0.isEmpty ? nil : $0 }
        m.date = f.strings(106).first.map(clean).flatMap { $0.count >= 4 ? $0 : nil }
        m.asin = f.strings(113).first.map(clean)
        let cands = f.strings(104).flatMap { candidates(inText: $0, assumeLabeled: true) }
        m.isbns = cands.filter(\.valid).map(\.isbn13)
        if !cands.isEmpty { m.isbnChoice = chooseISBN(cands, format: "mobi") }
        return m == LocalBookMeta() ? nil : m
    }

    /// Ultimo recurso: "Autor - Titulo (Editora, 2021).pdf", "Titulo_ Subtitulo.epub",
    /// ISBN no nome. Slug sem espaco ("linuxcommandline_2e") nao vira titulo.
    public static func fromFilename(_ path: String) -> LocalBookMeta {
        var base = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        var m = LocalBookMeta()
        let cands = candidates(inText: base, assumeLabeled: true).filter(\.valid)
        if !cands.isEmpty {
            m.isbns = cands.map(\.isbn13)
            m.isbnChoice = chooseISBN(cands, format: (path as NSString).pathExtension)
            base = base.replacingOccurrences(of: #"(?:ISBN[-: ]*)?\d[\dXx\- ]{8,16}[\dXx]"#, with: "",
                                             options: [.regularExpression, .caseInsensitive])
        }
        base = base.replacingOccurrences(of: #"\bISBN[-: ]*"#, with: "", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: #"\[[^\]]*\]"#, with: "", options: .regularExpression)
        // "(Editora, 2021)" / "(2021)" no fim; parentese sem ano e lixo ("(Z-Library)")
        if let r = base.range(of: #"\s*\(([^()]*)\)\s*$"#, options: .regularExpression) {
            let inner = base[r].trimmingCharacters(in: CharacterSet(charactersIn: "() "))
            if let y = inner.range(of: #"(19|20)\d\d$"#, options: .regularExpression) {
                m.date = String(inner[y])
                let pub = clean(inner[..<y.lowerBound].trimmingCharacters(in: CharacterSet(charactersIn: ", ")))
                m.publisher = pub.isEmpty ? nil : pub
            }
            base.removeSubrange(r)
        }
        guard base.contains(" ") else { return m }
        let t = clean(base.replacingOccurrences(of: "_ ", with: ": ").replacingOccurrences(of: "_", with: " "))
            .trimmingCharacters(in: CharacterSet(charactersIn: " -:"))
        // ponytail: "A - B" = autor - titulo (convencao calibre) so quando A
        // parece nome (sem digito/":", ate 4 palavras); o padrao do
        // organizador e titulo - autor, por isso o enrich nao usa o nome
        let parts = t.components(separatedBy: " - ")
        if parts.count >= 2, parts[0].range(of: #"[\d:]"#, options: .regularExpression) == nil,
           parts[0].split(separator: " ").count <= 4 {
            m.authors = splitAuthors(parts[0])
            m.title = cleanTitle(parts.dropFirst().joined(separator: " - "))
        } else if !t.isEmpty {
            m.title = cleanTitle(t)
        }
        return m
    }

    /// "ISBN: 978-1-492-08689-5", "ISBN-13 9781492086895", "ISBN 1-4920-8689-X"
    /// — so com o rotulo ISBN perto (numero solto pode ser outra coisa) e
    /// checksum valido; ISBN-10 vira 13.
    public static func isbns(inText text: String) -> [String] {
        var out: [String] = []
        for c in candidates(inText: text) where c.valid && c.labeled && !out.contains(c.isbn13) {
            out.append(c.isbn13)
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
                WHERE dl.local_path IS NOT NULL
                  AND lower(dl.format) IN ('epub','pdf','mobi','azw','azw3','prc') \(filter)
                ORDER BY e.id, CASE lower(dl.format) WHEN 'epub' THEN 0 WHEN 'pdf' THEN 2 ELSE 1 END
                """).map { ($0["eid"], $0["wid"], $0["path"], $0["fmt"]) }
        }
        var done = Set<Int64>(), changed = 0, isbns = 0, covers = 0, more = 0
        for (eid, wid, path, fmt) in rows where !done.contains(eid) {
            if Task.isCancelled { break }
            // EPUB primeiro (ORDER BY), depois MOBI (EXTH), PDF por ultimo.
            // Nome do arquivo nao vota: renomeado pelo organizador so ecoa o banco
            guard let m = autoreleasepool(invoking: {
                LocalMetadata.read(path: path, format: fmt, filenameFallback: false)
            }) else { continue }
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
            // ebook e impresso que o arquivo lista: mesma leitura, sem reler
            // (o diario fica completo sem uma segunda passada nos arquivos)
            if let ch = m.isbnChoice {
                let r = try await db.write { try Self.storeFileISBNs($0, editionId: eid, choice: ch) }
                more += r.added
                if r.primary { isbns += 1 }
            }
            if !(try refine(editionId: eid)).isEmpty { changed += 1 }
        }
        covers = try await preferFileCovers(editionIds: editionIds)
        Log.write("enrich", "arquivos locais: \(done.count) livros lidos, \(changed) com dados corrigidos, "
                  + "\(isbns) ISBNs preenchidos, \(more) ISBNs a mais (ebook/impresso), "
                  + "\(covers) capas trocadas pela do arquivo")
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
