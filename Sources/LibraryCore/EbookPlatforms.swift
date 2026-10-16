import Foundation
import GRDB

/// Livro de uma plataforma fechada (Kobo, Kindle, Apple Books) lido do
/// banco/cache local do app dela. So leitura: nada e gravado la.
public struct PlatformBook: Sendable, Equatable {
    /// Chave estavel da compra e do item ("kobo:<ContentID>", "kindle:<ASIN>",
    /// "applebooks:<ZASSETID>"): reimportar reencontra em vez de duplicar.
    public var key: String
    public var title: String
    public var authors: [String] = []
    public var publisher: String?
    public var isbn: String?
    /// Todos os ISBNs do registro (Google: ISBN_13 e ISBN_10) → edition_isbns.
    public var isbns: [String] = []
    public var subtitle: String?
    public var pages: Int?
    /// URL da capa (Google Play: imageLinks.thumbnail).
    public var cover: String?
    public var asin: String?
    public var description: String?
    public var language: String?
    public var genre: String?
    public var pubDate: String?
    public var purchasedAt: String?
    /// Arquivo local SEM DRM (com DRM nao adianta: nao abre fora do app).
    public var localFile: String?
    /// Audiolivro do Kobo: vai para Extras, como os jogos da Fanatical.
    public var notBook = false
    public init(key: String, title: String) { self.key = key; self.title = title }
}

/// As tres plataformas: onde o app delas guarda a biblioteca e como ler.
/// Formatos documentados (calibre, foruns); conferidos so com bancos
/// sinteticos — nenhum dos apps estava instalado nesta maquina (15/10).
public enum EbookPlatform: String, CaseIterable, Sendable {
    /// googleplay nao tem app no Mac: vem da API (GooglePlayBooks) ou do
    /// Takeout (GooglePlayTakeout), chave "googleplay:<volumeId>".
    case kobo, kindle, applebooks, googleplay

    /// As que leem o banco de um app local (menus e --import-<nome>).
    public static let localApps: [EbookPlatform] = [.kobo, .kindle, .applebooks]

    /// Nome da loja (stores.name) = rawValue.
    public var store: String { rawValue }

    public var displayName: String {
        switch self {
        case .kobo: "Kobo"
        case .kindle: "Kindle"
        case .applebooks: "Apple Books"
        case .googleplay: "Google Play Livros"
        }
    }

    /// Sem acesso ao arquivo (container de outro app protegido pelo macOS).
    public struct NoAccess: Error, LocalizedError {
        public let path: String
        public var errorDescription: String? {
            "Sem permissão para ler \(path). Dê ao app Acesso Total ao Disco em Ajustes do Sistema → "
            + "Privacidade e Segurança → Acesso Total ao Disco, ou copie o arquivo para outra pasta e use “Escolher arquivo…”."
        }
    }

    /// Arquivo que nao tem a tabela esperada (escolheram o arquivo errado).
    public struct NotRecognized: Error, LocalizedError {
        public let platform: String
        public var errorDescription: String? { "O arquivo escolhido não parece ser uma biblioteca do \(platform)." }
    }

    /// Onde o app guarda a biblioteca, na ordem de preferencia.
    public var knownPaths: [URL] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        func h(_ p: String) -> URL { home.appendingPathComponent(p) }
        switch self {
        case .kobo:
            return [h("Library/Application Support/Kobo/Kobo Desktop Edition/Kobo.sqlite"),
                    URL(fileURLWithPath: "/Volumes/KOBOeReader/.kobo/KoboReader.sqlite")]
        case .kindle:
            return [h("Library/Containers/com.amazon.Lassen/Data/Library/Protected/BookData.sqlite"),
                    h("Library/Containers/com.amazon.Kindle/Data/Library/Application Support/Kindle/Cache/KindleSyncMetadataCache.xml")]
        case .applebooks:
            return [h("Library/Containers/com.apple.iBooksX/Data/Documents/BKLibrary")]
        case .googleplay:
            return []
        }
    }

    /// Primeiro arquivo que existe nos caminhos conhecidos; nil = app nao
    /// instalado. Lanca NoAccess quando a pasta existe mas o macOS nega.
    public func defaultFile() throws -> URL? {
        let fm = FileManager.default
        if self == .applebooks, let dir = knownPaths.first {
            guard fm.fileExists(atPath: dir.path) else { return nil }
            let names: [URL]
            do {
                names = try fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])
            } catch { throw Self.isPermission(error) ? NoAccess(path: dir.path) : error }
            // BKLibrary-1-<n>.sqlite; mais de um = versoes antigas, vale o mais novo
            func mod(_ u: URL) -> Date {
                (try? u.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            }
            return names.filter { $0.lastPathComponent.hasPrefix("BKLibrary-1-") && $0.pathExtension == "sqlite" }
                .max { mod($0) < mod($1) }
        }
        return knownPaths.first { fm.fileExists(atPath: $0.path) }
    }

    /// Le a biblioteca de `url` (nil = caminho conhecido).
    /// `filesRoot`: so arquivos dentro dela viram download (padrao: pasta pessoal).
    public func read(_ url: URL? = nil, filesRoot: URL? = nil) throws -> [PlatformBook] {
        guard let url = try url ?? defaultFile() else {
            throw CocoaError(.fileNoSuchFile, userInfo: [NSLocalizedDescriptionKey:
                "Biblioteca do \(displayName) não encontrada neste Mac."])
        }
        switch self {
        case .kindle where url.pathExtension.lowercased() == "xml":
            let data: Data
            do { data = try Data(contentsOf: url) } catch {
                throw Self.isPermission(error) ? NoAccess(path: url.path) : error
            }
            return try Self.parseKindleXML(data)
        case .kobo:
            // kepub fica ao lado do banco (Desktop e aparelho): <pasta>/kepub/<ContentID>
            let kepubs = url.deletingLastPathComponent().appendingPathComponent("kepub")
            return try Self.withCopy(url) { try Self.readKobo($0, kepubDir: kepubs) }
        case .kindle:
            return try Self.withCopy(url) { try Self.readKindleSQLite($0) }
        case .applebooks:
            let root = filesRoot ?? FileManager.default.homeDirectoryForCurrentUser
            return try Self.withCopy(url) { try Self.readAppleBooks($0, filesRoot: root) }
        case .googleplay:
            // so metadados de uma pasta do Takeout ja extraida (o zip e os
            // arquivos enviados passam por importGooglePlayTakeout)
            return GooglePlayTakeout.scan(url).books
        }
    }

    static func isPermission(_ error: Error) -> Bool {
        let e = error as NSError
        if e.domain == NSCocoaErrorDomain, e.code == CocoaError.fileReadNoPermission.rawValue { return true }
        let posix = (e.userInfo[NSUnderlyingErrorKey] as? NSError) ?? e
        return posix.domain == NSPOSIXErrorDomain && [Int(EPERM), Int(EACCES)].contains(posix.code)
    }

    /// Abre uma COPIA so-leitura: o app da plataforma pode estar com o banco
    /// travado, e o -wal tem as mudancas recentes (vai junto).
    static func withCopy<T>(_ url: URL, _ body: (DatabaseQueue) throws -> T) throws -> T {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("hbs-platform-" + UUID().uuidString)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        let copy = dir.appendingPathComponent(url.lastPathComponent)
        do { try fm.copyItem(at: url, to: copy) } catch {
            throw isPermission(error) ? NoAccess(path: url.path) : error
        }
        for suffix in ["-wal", "-shm"] {
            let side = URL(fileURLWithPath: url.path + suffix)
            if fm.fileExists(atPath: side.path) {
                try? fm.copyItem(at: side, to: URL(fileURLWithPath: copy.path + suffix))
            }
        }
        var cfg = Configuration()
        cfg.readonly = true
        // banco de outro app: VIEW/trigger do arquivo nao chama funcoes
        cfg.prepareDatabase { try $0.execute(sql: "PRAGMA trusted_schema = OFF") }
        let q = try DatabaseQueue(path: copy.path, configuration: cfg)
        defer { try? q.close() }
        return try body(q)
    }

    // MARK: colunas defensivas — versoes do app tiram/poem colunas

    static func columns(_ d: Database, _ table: String) throws -> Set<String> {
        Set(try Row.fetchAll(d, sql: "PRAGMA table_info(\(table))").map { ($0["name"] as String).uppercased() })
    }

    /// "<primeira coluna que existe> AS alias", ou "NULL AS alias".
    static func pick(_ cols: Set<String>, _ alias: String, _ names: String...) -> String {
        (names.first { cols.contains($0.uppercased()) } ?? "NULL") + " AS " + alias
    }

    /// Texto de qualquer coluna (Core Data guarda numero onde se espera texto).
    static func text(_ row: Row, _ key: String) -> String? {
        let v: DatabaseValue = row[key]
        switch v.storage {
        case .string(let s):
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? nil : t
        case .int64(let i): return String(i)
        case .double(let x): return String(x)
        default: return nil
        }
    }

    /// Data do Core Data (segundos desde 2001) ou texto ISO como veio.
    static func date(_ row: Row, _ key: String) -> String? {
        let v: DatabaseValue = row[key]
        let secs: Double?
        switch v.storage {
        case .double(let x): secs = x
        case .int64(let i): secs = Double(i)
        case .string(let s): secs = Double(s)
        default: return nil
        }
        guard let secs else { return text(row, key) }
        guard secs != 0 else { return nil } // 0 = sem data
        return ISO8601DateFormatter().string(from: Date(timeIntervalSinceReferenceDate: secs))
    }

    /// "A, B & C" → [A, B, C]. Kindle (XML) ja vem separado.
    static func splitAuthors(_ s: String?) -> [String] {
        guard let s else { return [] }
        return s.replacingOccurrences(of: " & ", with: ";")
            .replacingOccurrences(of: ", ", with: ";")
            .split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    // MARK: Kobo

    /// Tabela `content` (driver Kobo do calibre): livro = ContentType 6 sem
    /// BookID (as outras linhas sao capitulos).
    static func readKobo(_ q: DatabaseQueue, kepubDir: URL) throws -> [PlatformBook] {
        try q.read { d in
            let c = try columns(d, "content")
            guard c.contains("CONTENTID"), c.contains("TITLE"), c.contains("CONTENTTYPE") else {
                throw NotRecognized(platform: "Kobo")
            }
            let hasKeys = try d.tableExists("content_keys")
                && columns(d, "content_keys").contains("VOLUMEID")
            let rows = try Row.fetchAll(d, sql: """
                SELECT ContentID AS id, Title AS title, \(pick(c, "author", "Attribution")),
                       \(pick(c, "publisher", "Publisher")), \(pick(c, "isbn", "ISBN")),
                       \(pick(c, "created", "DateCreated")), \(pick(c, "lastRead", "DateLastRead")),
                       \(pick(c, "language", "Language")), \(pick(c, "description", "Description")),
                       \(pick(c, "mime", "MimeType")), \(pick(c, "access", "Accessibility")),
                       \(pick(c, "image", "ImageId")),
                       \(hasKeys ? "EXISTS (SELECT 1 FROM content_keys k WHERE k.volumeId = content.ContentID)"
                                 : "0") AS drm
                FROM content
                WHERE CAST(ContentType AS INTEGER) = 6
                  \(c.contains("BOOKID") ? "AND BookID IS NULL" : "")
                """)
            return rows.compactMap { r -> PlatformBook? in
                guard let id = text(r, "id"), let title = text(r, "title") else { return nil }
                // file:// = livro do proprio usuario posto no aparelho, nao compra Kobo
                if id.hasPrefix("file://") { return nil }
                // ponytail: Accessibility 6 = amostra/preview pelo calibre; nao conferido em banco real
                if text(r, "access") == "6" { return nil }
                var b = PlatformBook(key: "kobo:" + id, title: title)
                b.authors = splitAuthors(text(r, "author"))
                b.publisher = text(r, "publisher")
                b.isbn = text(r, "isbn")
                b.language = text(r, "language")
                b.description = text(r, "description")
                b.purchasedAt = text(r, "created") ?? text(r, "lastRead")
                b.notBook = text(r, "mime")?.lowercased().contains("audio") == true
                // capa pelo CDN do Kobo; ImageId vem do banco de outro app,
                // entao so letras/numeros/hifen entram na URL.
                // formato = image_url_template dos recursos do Kobo (visto
                // no calibre-web); nao conferido com conta real
                if let img = text(r, "image"), !img.isEmpty, img.count <= 80,
                   img.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }) {
                    b.cover = "https://cdn.kobo.com/book-images/\(img)/353/569/false/image.jpg"
                }
                // so o nome simples: ContentID com "/" ou ".." nao sai da pasta
                let file = kepubDir.appendingPathComponent(id).path
                if !id.contains("/"), !id.contains(".."), r["drm"] as Bool? != true,
                   let safe = safeBookFile(file, under: kepubDir), isDRMFreeEPUB(safe) {
                    b.localFile = safe
                }
                return b
            }
        }
    }

    /// Caminho vindo do banco de outro app vira download (o app abre/revela
    /// o arquivo): so arquivo comum de ebook cujo caminho REAL (symlink
    /// resolvido) fica dentro de `root` — nada de /etc, /Applications etc.
    static func safeBookFile(_ path: String, under root: URL,
                             exts: Set<String> = ["pdf", "epub", "mobi", "azw", "azw3", "kepub", ""]) -> String? {
        let real = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL
        let base = root.resolvingSymlinksInPath().standardizedFileURL.path
        guard real.path.hasPrefix(base.hasSuffix("/") ? base : base + "/"),
              exts.contains(real.pathExtension.lowercased()),
              let attrs = try? FileManager.default.attributesOfItem(atPath: real.path),
              attrs[.type] as? FileAttributeType == .typeRegular else { return nil }
        return real.path
    }

    /// EPUB que abre fora do app: zip valido sem rights.xml (Adobe) nem
    /// encryption.xml (Kobo/Apple). Ofuscacao de fonte tambem cai aqui —
    /// melhor nao ligar um arquivo bom que ligar um que nao abre.
    static func isDRMFreeEPUB(_ path: String) -> Bool {
        var dir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &dir), !dir.boolValue,
              BookCoverExtractor.unzipRead(path, "META-INF/container.xml") != nil else { return false }
        return BookCoverExtractor.unzipRead(path, "META-INF/rights.xml") == nil
            && BookCoverExtractor.unzipRead(path, "META-INF/encryption.xml") == nil
    }

    // MARK: Kindle

    /// ASIN dentro do id do app novo ("A:B00ABCDEFG-0") ou puro.
    static func asin(in s: String?) -> String? {
        guard let s = s?.uppercased(),
              let r = s.range(of: #"[A-Z0-9]{10}"#, options: .regularExpression) else { return nil }
        return String(s[r])
    }

    /// Amostra e documento pessoal (PDOC) nao sao compra.
    static func isKindlePurchase(_ type: String?) -> Bool {
        guard let t = type?.lowercased() else { return true }
        return !t.contains("pdoc") && !t.contains("personal") && !t.contains("sample")
    }

    /// App novo (Lassen): Core Data, tabela ZBOOK.
    static func readKindleSQLite(_ q: DatabaseQueue) throws -> [PlatformBook] {
        try q.read { d in
            let c = try columns(d, "ZBOOK")
            guard !c.isEmpty else { throw NotRecognized(platform: "Kindle") }
            let rows = try Row.fetchAll(d, sql: """
                SELECT \(pick(c, "title", "ZDISPLAYTITLE", "ZRAWTITLE", "ZTITLE")),
                       \(pick(c, "author", "ZDISPLAYAUTHOR", "ZRAWAUTHOR", "ZAUTHOR")),
                       \(pick(c, "bookId", "ZBOOKID", "ZRAWBOOKID", "ZASIN")),
                       \(pick(c, "publisher", "ZRAWPUBLISHER", "ZPUBLISHER")),
                       \(pick(c, "pubDate", "ZRAWPUBLICATIONDATE", "ZPUBLICATIONDATE")),
                       \(pick(c, "purchased", "ZRAWPURCHASEDATE", "ZPURCHASEDATE")),
                       \(pick(c, "language", "ZRAWLANGUAGE", "ZLANGUAGE")),
                       \(pick(c, "type", "ZRAWBOOKTYPE", "ZBOOKTYPE"))
                FROM ZBOOK
                """)
            return rows.compactMap { r -> PlatformBook? in
                guard isKindlePurchase(text(r, "type")),
                      let a = asin(in: text(r, "bookId")), let title = text(r, "title") else { return nil }
                var b = PlatformBook(key: "kindle:" + a, title: title)
                b.asin = a
                b.authors = splitAuthors(text(r, "author"))
                b.publisher = text(r, "publisher")
                b.pubDate = date(r, "pubDate").map { String($0.prefix(10)) }
                b.purchasedAt = date(r, "purchased")
                b.language = text(r, "language")
                return b
            }
        }
    }

    /// App antigo: KindleSyncMetadataCache.xml, um <meta_data> por livro.
    static func parseKindleXML(_ data: Data) throws -> [PlatformBook] {
        let doc: XMLDocument
        // nunca carrega entidade/DTD externa (XXE): o XML vem de arquivo escolhido pelo usuario
        do { doc = try XMLDocument(data: data, options: [.nodeLoadExternalEntitiesNever]) } catch { throw NotRecognized(platform: "Kindle") }
        return try doc.nodes(forXPath: "//meta_data").compactMap { node -> PlatformBook? in
            func val(_ path: String) -> String? {
                let s = (try? node.nodes(forXPath: path).first?.stringValue)?
                    .flatMap { $0 }?.trimmingCharacters(in: .whitespacesAndNewlines)
                return s?.isEmpty == false ? s : nil
            }
            // EBOK = livro comprado; PDOC (pessoal) e EBSP (amostra) ficam fora
            if let kind = val("cde_contenttype"), kind.uppercased() != "EBOK" { return nil }
            guard let a = asin(in: val("ASIN")), let title = val("title") else { return nil }
            var b = PlatformBook(key: "kindle:" + a, title: title)
            b.asin = a
            b.authors = ((try? node.nodes(forXPath: "authors/author")) ?? [])
                .compactMap { $0.stringValue?.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            b.publisher = val("publishers/publisher")
            b.pubDate = val("publication_date").map { String($0.prefix(10)) }
            b.purchasedAt = val("purchase_date")
            return b
        }
    }

    // MARK: Apple Books

    static let audioExtensions: Set<String> = ["m4b", "m4a", "mp3", "aax", "aac"]

    /// BKLibrary (Core Data): ZBKLIBRARYASSET, um registro por livro.
    static func readAppleBooks(_ q: DatabaseQueue, filesRoot: URL) throws -> [PlatformBook] {
        try q.read { d in
            let c = try columns(d, "ZBKLIBRARYASSET")
            guard c.contains("ZASSETID"), c.contains("ZTITLE") else { throw NotRecognized(platform: "Apple Books") }
            let rows = try Row.fetchAll(d, sql: """
                SELECT ZASSETID AS id, ZTITLE AS title, \(pick(c, "author", "ZAUTHOR")),
                       \(pick(c, "path", "ZPATH")), \(pick(c, "genre", "ZGENRE")),
                       \(pick(c, "purchased", "ZPURCHASEDATE")), \(pick(c, "created", "ZCREATIONDATE")),
                       \(pick(c, "storeId", "ZSTOREID")), \(pick(c, "sample", "ZISSAMPLE")),
                       \(pick(c, "audio", "ZISSTOREAUDIOBOOK")), \(pick(c, "ctype", "ZCONTENTTYPE")),
                       \(pick(c, "language", "ZLANGUAGE")), \(pick(c, "description", "ZBOOKDESCRIPTION"))
                FROM ZBKLIBRARYASSET
                """)
            return rows.compactMap { r -> PlatformBook? in
                guard let id = text(r, "id"), let title = text(r, "title"),
                      text(r, "sample") != "1", text(r, "audio") != "1",
                      // ZCONTENTTYPE 5 = serie ("The Expanse"), nao livro: visto
                      // na biblioteca real em 15/10 (livros eram 1)
                      text(r, "ctype") != "5" else { return nil }
                let path = text(r, "path")
                if let p = path, audioExtensions.contains((p as NSString).pathExtension.lowercased()) { return nil }
                var b = PlatformBook(key: "applebooks:" + id, title: title)
                b.authors = splitAuthors(text(r, "author"))
                b.genre = text(r, "genre")
                b.language = text(r, "language")
                b.description = text(r, "description")
                b.purchasedAt = date(r, "purchased") ?? date(r, "created")
                // da loja = FairPlay, nao abre fora do app. Do usuario: so arquivo
                // de verdade (.epub em pasta-pacote nao serve de download)
                // ZPATH vem do banco: so arquivo de ebook dentro da pasta do usuario
                if text(r, "storeId").map({ $0 == "0" }) ?? true, let p = path,
                   let safe = safeBookFile(p, under: filesRoot,
                                           exts: ["pdf", "epub", "mobi", "azw3"]) {
                    b.localFile = safe
                }
                return b
            }
        }
    }
}

extension LibraryDatabase {
    public struct PlatformResult: Sendable, Equatable {
        public var books = 0, files = 0
        public init(books: Int = 0, files: Int = 0) { self.books = books; self.files = files }
    }

    /// Grava como os avulsos da Fanatical: loja = plataforma, uma compra e
    /// um item por livro (chave estavel → idempotente). Com autor/editora/
    /// ISBN o livro ja entra com edicao de verdade; o resto vira esqueleto.
    @discardableResult
    public func importPlatform(_ p: EbookPlatform, _ books: [PlatformBook]) throws -> PlatformResult {
        var r = PlatformResult()
        let storeId = try upsertStore(name: p.store)
        for var b in books {
            if let k = try existingPlatformKey(storeId: storeId, store: p.store, b) { b.key = k }
            let pid = try upsertPurchase(Purchase(storeId: storeId, remoteKey: b.key,
                                                  title: b.title, purchasedAt: b.purchasedAt))
            var extras: [String: String] = [:]
            if b.notBook { extras["type"] = "game" }
            // ASIN fica para a Amazon (CorroborationSources) completar depois
            if let a = b.asin { extras["asin"] = a }
            if let pub = b.publisher { extras["payee"] = pub }
            let json = extras.isEmpty ? nil
                : (try? JSONSerialization.data(withJSONObject: extras)).flatMap { String(data: $0, encoding: .utf8) }
            let itemId = try upsertItem(Item(purchaseId: pid, remoteName: b.title,
                                             machineName: b.key, extras: json))
            r.books += 1
            if let f = b.localFile {
                let ext = (f as NSString).pathExtension.lowercased()
                let size = (try? FileManager.default.attributesOfItem(atPath: f)[.size] as? NSNumber)?.int64Value
                // kepub do Kobo nao tem extensao: e EPUB
                _ = try upsertDownload(Download(itemId: itemId, format: ext.isEmpty ? "epub" : ext,
                                                sizeBytes: size, localPath: f))
                r.files += 1
            }
            let linked = try db.read { d in
                try Int64.fetchOne(d, sql: "SELECT edition_id FROM items WHERE id = ?", arguments: [itemId])
            }
            guard linked == nil, !b.notBook,
                  !b.authors.isEmpty || b.publisher != nil || b.isbn != nil || b.description != nil
                    || !b.isbns.isEmpty
            else { continue }
            var d = EditionDraft()
            d.source = p.store
            d.title = b.title
            d.subtitle = b.subtitle
            d.pages = b.pages
            d.cover = b.cover
            d.isbns = b.isbns.map { (isbn: $0, kind: ISBNCandidate.Kind.unknown) }
            d.authors = b.authors
            d.publisher = b.publisher
            d.pubDate = b.pubDate
            d.language = b.language
            d.description = b.description
            d.categories = b.genre.map { [$0] } ?? []
            if let i = b.isbn.flatMap(Self.normalizeISBN) {
                if i.count == 13 { d.isbn13 = i } else { d.isbn10 = i }
            }
            try apply(d, to: Item(id: itemId, purchaseId: pid, remoteName: b.title,
                                  machineName: b.key, extras: json))
        }
        _ = try createSkeletalEditions()
        try rebuildFTS()
        try recordSync(source: p.store, purchasesSeen: r.books)
        Log.write("sync", "\(p.store): \(r.books) livros, \(r.files) arquivos sem DRM")
        return r
    }

    /// Chave da compra ja gravada nesta loja para o mesmo livro com outra
    /// chave — API (volumeId) e Takeout (ISBN ou titulo+autor) do mesmo
    /// livro viravam duas compras. Casa por ISBN da edicao ou pela chave
    /// fraca de titulo+autor. nil: livro novo (ou mesma chave).
    /// ponytail: Takeout so com titulo depois da API sem ISBN ainda duplica
    /// — casar por titulo+autor da obra se aparecer na exportacao real.
    func existingPlatformKey(storeId: Int64, store: String, _ b: PlatformBook) throws -> String? {
        let isbns = Array(Set((b.isbns + [b.isbn].compactMap { $0 })
            .compactMap(Self.isbn13Normalized)))
        let weak = "\(store):title:" + FolderImport.storeKey(b.title)
            + "|" + FolderImport.storeKey(b.authors.first ?? "")
        // dois volumeIds sao dois volumes da loja, mesmo com ISBN igual:
        // so junta quando um dos lados tem chave fraca (isbn:/title:)
        let isWeak = b.key.hasPrefix("\(store):isbn:") || b.key.hasPrefix("\(store):title:")
        return try db.read { d in
            if !isbns.isEmpty {
                let marks = Array(repeating: "?", count: isbns.count).joined(separator: ",")
                let args = StatementArguments([storeId, b.key, isWeak, store + ":isbn:%",
                                               store + ":title:%"] as [any DatabaseValueConvertible])
                    + StatementArguments(isbns) + StatementArguments(isbns)
                // ISBN igual com titulo diferente nao junta: o upsert regrava
                // o titulo e renomearia a compra — em duvida, dois registros
                let t = FolderImport.storeKey(b.title)
                let sameTitle = { (o: String) in !t.isEmpty && FolderImport.storeKey(o) == t }
                let rows = try Row.fetchAll(d, sql: """
                    SELECT p.remote_key, p.title FROM purchases p
                    JOIN items i ON i.purchase_id = p.id
                    JOIN editions e ON e.id = i.edition_id
                    WHERE p.store_id = ? AND p.remote_key <> ?
                      AND (? OR p.remote_key LIKE ? OR p.remote_key LIKE ?)
                      AND (e.isbn13 IN (\(marks))
                           OR EXISTS (SELECT 1 FROM edition_isbns x
                                      WHERE x.edition_id = e.id AND x.isbn13 IN (\(marks))))
                    ORDER BY p.id
                    """, arguments: args)
                if let r = rows.first(where: { sameTitle($0["title"]) }) { return r["remote_key"] }
            }
            guard weak != b.key, let pid = try Int64.fetchOne(d, sql: """
                SELECT id FROM purchases WHERE store_id = ? AND remote_key = ?
                """, arguments: [storeId, weak]) else { return nil }
            // mesmo titulo+autor com ISBNs que nao se cruzam e outro livro
            // (dois volumes da API nao podem cair na mesma compra fraca)
            let theirs = try String.fetchAll(d, sql: """
                SELECT e.isbn13 FROM items i JOIN editions e ON e.id = i.edition_id
                WHERE i.purchase_id = ? AND COALESCE(e.isbn13,'') <> ''
                UNION SELECT x.isbn13 FROM items i JOIN edition_isbns x ON x.edition_id = i.edition_id
                WHERE i.purchase_id = ?
                """, arguments: [pid, pid])
            if !isbns.isEmpty, !theirs.isEmpty, Set(theirs).isDisjoint(with: isbns) { return nil }
            return weak
        }
    }
}
