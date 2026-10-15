import Foundation

/// Exportacao "Play Livros" do Google Takeout. O formato nao e documentado:
/// varre a pasta, livros enviados (pdf/epub) vao pelo FolderImport e
/// qualquer JSON/CSV/HTML com titulo vira PlatformBook (sem download).
/// Escrito contra formatos plausiveis — sem exportacao real conferida (15/10);
/// o log diz o que foi reconhecido para ajustar quando vier uma de verdade.
public enum GooglePlayTakeout {
    public struct Scan: Sendable {
        public var books: [PlatformBook] = []
        public var recognized: [String] = []
        public var ignored: [String] = []
        public var bookFiles = 0
    }

    public struct Result: Sendable {
        public var platform = LibraryDatabase.PlatformResult()
        public var folder = LibraryDatabase.FolderImportResult()
        public var recognized: [String] = []
        public var ignored: [String] = []
    }

    /// So letras, numeros, espaco, "-" e "_"; vazio vira "takeout".
    static func safeFolderName(_ raw: String) -> String {
        let ok = raw.unicodeScalars.map {
            CharacterSet.alphanumerics.contains($0) || " -_".unicodeScalars.contains($0) ? Character($0) : "_"
        }
        let s = String(ok).trimmingCharacters(in: CharacterSet(charactersIn: " _"))
        return s.isEmpty ? "takeout" : String(s.prefix(80))
    }

    /// Lista o zip (zipinfo) e recusa link simbolico, caminho absoluto e "..".
    static func rejectUnsafeZip(_ url: URL) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/zipinfo")
        p.arguments = ["-l", url.path]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = Pipe()
        try p.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else {
            throw CocoaError(.fileReadCorruptFile, userInfo: [NSLocalizedDescriptionKey:
                "Não foi possível ler \(url.lastPathComponent)."])
        }
        if let bad = unsafeZipEntry(String(decoding: data, as: UTF8.self)) {
            throw CocoaError(.fileReadCorruptFile, userInfo: [NSLocalizedDescriptionKey:
                "\(url.lastPathComponent) tem um item inseguro (\(bad)); não foi extraído."])
        }
    }

    /// Linha do `zipinfo -l`: permissao comeca com "l" = link simbolico;
    /// o nome e o ultimo campo. Devolve o primeiro item inseguro.
    static func unsafeZipEntry(_ listing: String) -> String? {
        for line in listing.split(separator: "\n") {
            let cols = line.split(separator: " ", maxSplits: 9, omittingEmptySubsequences: true)
            guard cols.count >= 10, let perm = cols.first, perm.count == 10 else { continue }
            let name = String(cols[9])
            if perm.hasPrefix("l") { return name }
            if name.hasPrefix("/") || name.split(separator: "/").contains("..") { return name }
        }
        return nil
    }

    /// Pasta → ela mesma. .zip → extraido em `extractRoot/<nome do zip>`
    /// (pasta do app, nunca ao lado do zip). Pasta do app e nao temporaria:
    /// os livros enviados viram download com caminho para la.
    public static func prepare(_ url: URL, extractRoot: URL) throws -> URL {
        guard url.pathExtension.lowercased() == "zip" else { return url }
        let fm = FileManager.default
        // nome da pasta gerado aqui, nunca o do zip cru: "...zip" virava ".."
        // e o removeItem abaixo apagaria a pasta de dados do app
        let dest = extractRoot.appendingPathComponent(safeFolderName(url.deletingPathExtension().lastPathComponent))
        let root = extractRoot.standardizedFileURL.path
        guard dest.standardizedFileURL.deletingLastPathComponent().path == root else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        // zip com link simbolico, caminho absoluto ou ".." escreve fora do
        // destino ja na extracao — recusa antes de extrair
        try rejectUnsafeZip(url)
        try? fm.removeItem(at: dest) // reimportar o mesmo zip substitui, nao duplica
        try fm.createDirectory(at: dest, withIntermediateDirectories: true)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        p.arguments = ["-x", "-k", url.path, dest.path]
        try p.run()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else {
            throw CocoaError(.fileReadCorruptFile, userInfo: [NSLocalizedDescriptionKey:
                "Não foi possível extrair \(url.lastPathComponent)."])
        }
        // link simbolico vindo do zip pode apontar para fora: fora com ele
        if let e = fm.enumerator(at: dest, includingPropertiesForKeys: [.isSymbolicLinkKey]) {
            for case let u as URL in e
            where (try? u.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true {
                try? fm.removeItem(at: u)
            }
        }
        return dest
    }

    /// Varre a pasta: metadados de livros + quantos arquivos de livro ha.
    public static func scan(_ dir: URL) -> Scan {
        var s = Scan()
        var byKey: [String: Int] = [:]
        let base = dir.resolvingSymlinksInPath().path
        guard let e = FileManager.default.enumerator(
            at: dir, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]) else { return s }
        for case let u as URL in e {
            let v = try? u.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard v?.isRegularFile == true else { continue }
            let ext = u.pathExtension.lowercased()
            // /var x /private/var: os dois lados resolvidos do mesmo jeito
            let rel = String(u.resolvingSymlinksInPath().path.dropFirst(base.count)).trimmingCharacters(in: ["/"])
            if FolderImport.formats.contains(ext) { s.bookFiles += 1; continue }
            var found: [PlatformBook] = []
            // 50 MB: metadado nao chega perto; arquivo maior e outra coisa
            if (v?.fileSize ?? 0) < 50_000_000, let data = try? Data(contentsOf: u) {
                switch ext {
                case "json": found = books(json: data)
                case "csv": found = books(table: LibraryDatabase.parseCSV(String(decoding: data, as: UTF8.self)))
                case "html", "htm": found = htmlTables(data).flatMap { books(table: $0) }
                default: break
                }
            }
            if found.isEmpty { s.ignored.append(rel); continue }
            s.recognized.append("\(rel) (\(found.count))")
            for b in found {
                if let i = byKey[b.key] { s.books[i] = merge(s.books[i], b) }
                else { byKey[b.key] = s.books.count; s.books.append(b) }
            }
        }
        Log.write("googleplay", "takeout: reconhecidos \(s.recognized.joined(separator: ", ")); "
                  + "ignorados \(s.ignored.joined(separator: ", ")); \(s.bookFiles) arquivos de livro")
        return s
    }

    /// Mesmo livro em dois arquivos: o que faltava num vem do outro.
    static func merge(_ a: PlatformBook, _ b: PlatformBook) -> PlatformBook {
        var m = a
        if m.authors.isEmpty { m.authors = b.authors }
        m.publisher = m.publisher ?? b.publisher
        m.isbn = m.isbn ?? b.isbn
        m.isbns += b.isbns.filter { !m.isbns.contains($0) }
        m.description = m.description ?? b.description
        m.language = m.language ?? b.language
        m.pubDate = m.pubDate ?? b.pubDate
        m.purchasedAt = m.purchasedAt ?? b.purchasedAt
        return m
    }

    // MARK: campos por nome (minusculo, so letras/digitos)

    static func norm(_ k: String) -> String {
        k.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased()
            .filter { $0.isLetter || $0.isNumber }
    }

    static let titleKeys = ["title", "booktitle", "volumetitle", "titulo", "nomedolivro"]
    static let authorKeys = ["authors", "author", "creator", "creators", "autor", "autores", "byline"]
    static let isbnKeys = ["isbn", "isbn13", "isbn10", "isbns", "industryidentifiers", "identifiers"]
    static let idKeys = ["volumeid", "googlevolumeid", "bookid", "googlebooksid"]
    static let dateKeys = ["acquiredtime", "acquisitiontime", "acquireddate", "dateacquired", "purchasedate",
                           "purchasetime", "purchased", "dateadded", "addedtime", "added", "datadacompra"]
    static let publisherKeys = ["publisher", "editora"]
    static let pubDateKeys = ["publisheddate", "publicationdate", "datadepublicacao"]
    static let languageKeys = ["language", "idioma"]
    static let descriptionKeys = ["description", "descricao", "synopsis"]

    /// Id do Google Books: 12 caracteres [A-Za-z0-9_-] ("zyTCAlFPjgYC").
    static func isVolumeId(_ s: String) -> Bool {
        s.count == 12 && s.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }
    }

    /// ISBNs de um texto ("978-…, 0306406152") — so os validos.
    static func isbns(in s: String) -> [String] {
        s.split(whereSeparator: { ",;| /".contains($0) }).compactMap { LibraryDatabase.normalizeISBN(String($0)) }
    }

    /// Monta o livro de campos ja achados; chave: volume > ISBN > titulo+autor.
    static func make(title: String, authors: [String], isbns: [String], volumeId: String?,
                     fields: [String: String]) -> PlatformBook {
        var uniq: [String] = []
        for i in isbns where !uniq.contains(i) { uniq.append(i) }
        let i13 = uniq.compactMap(LibraryDatabase.isbn13Normalized).first
        let key = volumeId.map { "googleplay:" + $0 }
            ?? i13.map { "googleplay:isbn:" + $0 }
            ?? "googleplay:title:" + FolderImport.storeKey(title) + "|" + FolderImport.storeKey(authors.first ?? "")
        var b = PlatformBook(key: key, title: title)
        b.authors = authors
        b.isbns = uniq
        b.isbn = uniq.first { $0.count == 13 } ?? uniq.first
        b.purchasedAt = fields["date"]
        b.publisher = fields["publisher"]
        b.pubDate = fields["pubDate"]
        b.language = fields["language"]
        b.description = fields["description"]
        return b
    }

    // MARK: JSON

    static func books(json data: Data) -> [PlatformBook] {
        guard let root = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else { return [] }
        var out: [PlatformBook] = []
        walk(root, &out)
        return out
    }

    /// Todo objeto com titulo e um livro; dentro dele nao desce (capitulo,
    /// anotacao). Formato da API ({id, volumeInfo}) e achatado antes.
    static func walk(_ node: Any, _ out: inout [PlatformBook]) {
        if let arr = node as? [Any] { arr.forEach { walk($0, &out) }; return }
        guard var obj = node as? [String: Any] else { return }
        if let info = obj["volumeInfo"] as? [String: Any] {
            obj.merge(info) { a, _ in a }
            if let u = obj["userInfo"] as? [String: Any] { obj.merge(u) { a, _ in a } }
            if let id = obj["id"] as? String, obj["volumeId"] == nil { obj["volumeId"] = id }
        }
        if let b = book(obj) { out.append(b); return }
        obj.values.forEach { walk($0, &out) }
    }

    static func book(_ obj: [String: Any]) -> PlatformBook? {
        var byNorm: [String: Any] = [:]
        for (k, v) in obj { byNorm[norm(k)] = v }
        func str(_ keys: [String]) -> String? {
            for k in keys {
                if let s = (byNorm[k] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty { return s }
                if let n = byNorm[k] as? NSNumber { return n.stringValue }
            }
            return nil
        }
        guard let title = str(titleKeys) else { return nil }
        var authors: [String] = []
        for k in authorKeys {
            if let s = byNorm[k] as? String { authors = EbookPlatform.splitAuthors(s) }
            else if let a = byNorm[k] as? [Any] {
                authors = a.compactMap { ($0 as? String) ?? (($0 as? [String: Any])?["name"] as? String) }
            }
            if !authors.isEmpty { break }
        }
        var isbns: [String] = []
        for k in isbnKeys {
            switch byNorm[k] {
            case let s as String: isbns += self.isbns(in: s)
            case let n as NSNumber: isbns += self.isbns(in: n.stringValue)
            case let a as [Any]:
                for x in a {
                    if let s = x as? String { isbns += self.isbns(in: s) }
                    else if let d = x as? [String: Any], let t = d["type"] as? String, t.uppercased().contains("ISBN"),
                            let id = d["identifier"] as? String { isbns += self.isbns(in: id) }
                }
            default: break
            }
        }
        var vid = str(idKeys)
        if vid == nil, let id = byNorm["id"] as? String, isVolumeId(id) { vid = id }
        if let v = vid, !isVolumeId(v) { vid = nil }
        var fields: [String: String] = [:]
        fields["date"] = str(dateKeys)
        fields["publisher"] = str(publisherKeys)
        fields["pubDate"] = str(pubDateKeys)
        fields["language"] = str(languageKeys)
        fields["description"] = str(descriptionKeys)
        return make(title: title, authors: authors, isbns: isbns, volumeId: vid, fields: fields)
    }

    // MARK: tabelas (CSV e HTML)

    /// Primeira linha = cabecalho; sem coluna de titulo, nada.
    static func books(table rows: [[String]]) -> [PlatformBook] {
        guard let header = rows.first?.map(norm) else { return [] }
        func col(_ keys: [String]) -> Int? { keys.lazy.compactMap { header.firstIndex(of: $0) }.first }
        guard let t = col(titleKeys) else { return [] }
        let a = col(authorKeys), iCols = isbnKeys.compactMap { header.firstIndex(of: $0) }
        let id = col(idKeys) ?? header.firstIndex(of: "id")
        let named: [(String, [String])] = [("date", dateKeys), ("publisher", publisherKeys),
                                           ("pubDate", pubDateKeys), ("language", languageKeys),
                                           ("description", descriptionKeys)]
        return rows.dropFirst().compactMap { r in
            func cell(_ i: Int?) -> String? {
                guard let i, r.indices.contains(i) else { return nil }
                let s = r[i].trimmingCharacters(in: .whitespacesAndNewlines)
                return s.isEmpty ? nil : s
            }
            guard let title = cell(t) else { return nil }
            var fields: [String: String] = [:]
            for (name, keys) in named { fields[name] = cell(col(keys)) }
            return make(title: title, authors: EbookPlatform.splitAuthors(cell(a)),
                        isbns: iCols.flatMap { cell($0).map(isbns(in:)) ?? [] },
                        volumeId: cell(id).flatMap { isVolumeId($0) ? $0 : nil }, fields: fields)
        }
    }

    /// Cada <table> do HTML vira linhas de texto (th/td).
    static func htmlTables(_ data: Data) -> [[[String]]] {
        // de String, nao de Data: sem <meta charset> o tidy le os bytes como
        // ASCII e "Título" vira "Ttulo"
        guard let doc = try? XMLDocument(xmlString: String(decoding: data, as: UTF8.self),
                                         options: [.documentTidyHTML, .nodeLoadExternalEntitiesNever]),
              // local-name: o tidy pode por o namespace do XHTML e //table nao casa
              let tables = try? doc.nodes(forXPath: "//*[local-name()='table']") else { return [] }
        return tables.map { t in
            ((try? t.nodes(forXPath: ".//*[local-name()='tr']")) ?? []).map { tr in
                ((try? tr.nodes(forXPath: "./*[local-name()='th' or local-name()='td']")) ?? []).map {
                    ($0.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
        }
    }
}

extension LibraryDatabase {
    /// Takeout do Play Livros: metadados → importPlatform; arquivos enviados
    /// → importFolder na mesma loja ("googleplay"), nao numa loja a parte.
    /// Onde o .zip e extraido: "Takeout" ao lado do banco (HBS_DB = ao lado
    /// da copia; banco em memoria = pasta temporaria).
    public nonisolated var takeoutRoot: URL {
        guard let path else { return FileManager.default.temporaryDirectory.appendingPathComponent("hbs-takeout") }
        return URL(fileURLWithPath: path).deletingLastPathComponent().appendingPathComponent("Takeout")
    }

    public func importGooglePlayTakeout(_ source: URL, extractRoot: URL? = nil,
                                        skipping: [String] = []) async throws -> GooglePlayTakeout.Result {
        let dir = try GooglePlayTakeout.prepare(source, extractRoot: extractRoot ?? takeoutRoot)
        let s = GooglePlayTakeout.scan(dir)
        guard !s.books.isEmpty || s.bookFiles > 0 else {
            throw EbookPlatform.NotRecognized(platform: "Google Play Livros (Takeout)")
        }
        var r = GooglePlayTakeout.Result(recognized: s.recognized, ignored: s.ignored)
        if !s.books.isEmpty { r.platform = try importPlatform(.googleplay, s.books) }
        if s.bookFiles > 0 {
            r.folder = try await importFolder(dir, store: EbookPlatform.googleplay.store, skipping: skipping)
        }
        return r
    }
}
