import Foundation
import Testing
import GRDB
@testable import LibraryCore

/// Bancos sinteticos com as colunas documentadas (calibre/foruns): nenhum
/// dos apps esta instalado aqui, entao o formato real nao foi conferido.
private func tempDir() throws -> URL {
    let u = FileManager.default.temporaryDirectory.appendingPathComponent("kk-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
    return u
}

private func makeDB(_ url: URL, _ sql: String) throws {
    let q = try DatabaseQueue(path: url.path)
    try q.write { try $0.execute(sql: sql) }
    try q.close()
}

/// EPUB minimo (zip com container.xml), com ou sem encryption.xml.
private func makeEPUB(at path: URL, encrypted: Bool) throws {
    let src = try tempDir()
    let meta = src.appendingPathComponent("META-INF")
    try FileManager.default.createDirectory(at: meta, withIntermediateDirectories: true)
    try "application/epub+zip".write(to: src.appendingPathComponent("mimetype"), atomically: true, encoding: .utf8)
    try "<container/>".write(to: meta.appendingPathComponent("container.xml"), atomically: true, encoding: .utf8)
    if encrypted {
        try "<encryption/>".write(to: meta.appendingPathComponent("encryption.xml"), atomically: true, encoding: .utf8)
    }
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
    p.currentDirectoryURL = src
    p.arguments = ["-qr", path.path, "."]
    try p.run(); p.waitUntilExit()
    // zip poe ".zip" quando o nome nao tem extensao (kepub do Kobo)
    let zipped = URL(fileURLWithPath: path.path + ".zip")
    if FileManager.default.fileExists(atPath: zipped.path) {
        try FileManager.default.moveItem(at: zipped, to: path)
    }
}

@Test func koboImportsBooksIdempotently() async throws {
    let dir = try tempDir()
    let dbURL = dir.appendingPathComponent("Kobo.sqlite")
    try makeDB(dbURL, """
        CREATE TABLE content (ContentID TEXT, ContentType TEXT, BookID TEXT, Title TEXT,
          Attribution TEXT, Publisher TEXT, ISBN TEXT, DateCreated TEXT, DateLastRead TEXT,
          Language TEXT, Description TEXT, ImageId TEXT, IsDownloaded TEXT, ___UserID TEXT,
          MimeType TEXT, Accessibility INTEGER);
        CREATE TABLE content_keys (volumeId TEXT, elementId TEXT, elementKey TEXT);
        INSERT INTO content VALUES ('aaa-1','6',NULL,'Livro Livre','Ann Smith & Bob Jones','Editora X',
          '978-0-306-40615-7','2021-03-04T10:00:00Z',NULL,'pt','Uma sinopse','f1e2d3c4-0000-4000-8000-000000000001','true','u1','application/x-kobo-epub+zip',1);
        INSERT INTO content VALUES ('aaa-1!ch1','9','aaa-1','Capitulo 1',NULL,NULL,NULL,NULL,NULL,NULL,NULL,NULL,NULL,'u1',NULL,1);
        INSERT INTO content VALUES ('bbb-2','6',NULL,'Livro Trancado','Carl Doe, Dana Roe',NULL,'123','2022-01-01T00:00:00Z',NULL,NULL,NULL,NULL,'true','u1',NULL,1);
        INSERT INTO content_keys VALUES ('bbb-2','x','k');
        INSERT INTO content VALUES ('file:///mnt/onboard/meu.epub','6',NULL,'Meu Arquivo',NULL,NULL,NULL,NULL,NULL,NULL,NULL,NULL,'true','',NULL,1);
        INSERT INTO content VALUES ('ccc-3','6',NULL,'Amostra',NULL,NULL,NULL,NULL,NULL,NULL,NULL,NULL,'true','u1',NULL,6);
        INSERT INTO content VALUES ('ddd-4','6',NULL,'Audiolivro',NULL,NULL,NULL,NULL,NULL,NULL,NULL,NULL,'true','u1','application/x-kobo-audiobook',1);
        """)
    let kepub = dir.appendingPathComponent("kepub")
    try FileManager.default.createDirectory(at: kepub, withIntermediateDirectories: true)
    try makeEPUB(at: kepub.appendingPathComponent("aaa-1"), encrypted: false)
    try makeEPUB(at: kepub.appendingPathComponent("bbb-2"), encrypted: false) // DRM pelo content_keys

    let books = try EbookPlatform.kobo.read(dbURL)
    #expect(books.map(\.key).sorted() == ["kobo:aaa-1", "kobo:bbb-2", "kobo:ddd-4"])
    let free = try #require(books.first { $0.key == "kobo:aaa-1" })
    #expect(free.authors == ["Ann Smith", "Bob Jones"])
    #expect(free.localFile == kepub.appendingPathComponent("aaa-1").path)
    // capa pelo CDN do Kobo a partir do ImageId; sem ImageId, sem capa
    #expect(free.cover == "https://cdn.kobo.com/book-images/f1e2d3c4-0000-4000-8000-000000000001/353/569/false/image.jpg")
    #expect(books.first { $0.key == "kobo:bbb-2" }?.cover == nil)
    #expect(books.first { $0.key == "kobo:bbb-2" }?.localFile == nil)
    #expect(books.first { $0.key == "kobo:bbb-2" }?.authors == ["Carl Doe", "Dana Roe"])
    #expect(books.first { $0.key == "kobo:ddd-4" }?.notBook == true)

    let lib = try LibraryDatabase()
    let r = try await lib.importPlatform(.kobo, books)
    #expect(r == .init(books: 3, files: 1))
    let again = try await lib.importPlatform(.kobo, try EbookPlatform.kobo.read(dbURL))
    #expect(again == r)

    let (purchases, items, downloads, isbn, authors, desc) = try await lib.db.read { d in
        (try Int.fetchOne(d, sql: "SELECT COUNT(*) FROM purchases"),
         try Int.fetchOne(d, sql: "SELECT COUNT(*) FROM items"),
         try Row.fetchAll(d, sql: "SELECT format, url FROM downloads")
            .map { [$0["format"] as String?, $0["url"] as String?] },
         try String.fetchOne(d, sql: """
            SELECT e.isbn13 FROM items i JOIN editions e ON e.id = i.edition_id
            WHERE i.machine_name = 'kobo:aaa-1'
            """),
         try String.fetchOne(d, sql: """
            SELECT GROUP_CONCAT(a.name, '; ') FROM items i JOIN editions e ON e.id = i.edition_id
            JOIN work_authors wa ON wa.work_id = e.work_id JOIN authors a ON a.id = wa.author_id
            WHERE i.machine_name = 'kobo:aaa-1' ORDER BY wa.position
            """),
         try String.fetchOne(d, sql: """
            SELECT w.description FROM items i JOIN editions e ON e.id = i.edition_id
            JOIN works w ON w.id = e.work_id WHERE i.machine_name = 'kobo:aaa-1'
            """))
    }
    #expect(purchases == 3 && items == 3)
    #expect(downloads.count == 1)
    // sem link de loja: so o arquivo local
    #expect(downloads.first == ["epub", nil])
    #expect(isbn == "9780306406157") // hifens fora; "123" invalido nao entra
    #expect(authors == "Ann Smith; Bob Jones")
    #expect(desc == "Uma sinopse")
    #expect(try await lib.storeNames() == ["kobo"])
    // audiolivro vai para Extras
    #expect(Set(try await lib.itemRows(scope: .extras).map(\.remoteName)) == ["Audiolivro"])
}

@Test func koboToleratesMissingColumns() async throws {
    let dir = try tempDir()
    let dbURL = dir.appendingPathComponent("KoboReader.sqlite")
    try makeDB(dbURL, """
        CREATE TABLE content (ContentID TEXT, ContentType INTEGER, Title TEXT);
        INSERT INTO content VALUES ('x-1', 6, 'So Titulo');
        INSERT INTO content VALUES ('x-1!c', 899, 'Parte');
        """)
    let books = try EbookPlatform.kobo.read(dbURL)
    #expect(books == [PlatformBook(key: "kobo:x-1", title: "So Titulo")])
    let lib = try LibraryDatabase()
    #expect(try await lib.importPlatform(.kobo, books).books == 1)

    // arquivo errado: mensagem clara em vez de erro de SQL
    let wrong = dir.appendingPathComponent("outro.sqlite")
    try makeDB(wrong, "CREATE TABLE t (a TEXT);")
    #expect(throws: EbookPlatform.NotRecognized.self) { try EbookPlatform.kobo.read(wrong) }
}

let kindleXML = """
<?xml version="1.0" encoding="UTF-8"?>
<response><sync_time>2024-01-01T00:00:00+0000</sync_time><add_update_list>
<meta_data><ASIN>B00ABCDEFG</ASIN><title pronunciation="x">Livro Kindle</title>
  <authors><author pronunciation="a">Ann Smith</author><author>Bob Jones</author></authors>
  <publishers><publisher>Editora K</publisher></publishers>
  <publication_date>2014-05-06T00:00:00+0000</publication_date>
  <purchase_date>2015-07-08T09:10:11+0000</purchase_date>
  <cde_contenttype>EBOK</cde_contenttype></meta_data>
<meta_data><ASIN>PDOCPDOC12</ASIN><title>Documento pessoal</title><cde_contenttype>PDOC</cde_contenttype></meta_data>
<meta_data><ASIN>B0SAMPLE01</ASIN><title>Amostra</title><cde_contenttype>EBSP</cde_contenttype></meta_data>
</add_update_list></response>
"""

@Test func kindleXMLImportKeepsASINAndSkipsPDOC() async throws {
    let dir = try tempDir()
    let xml = dir.appendingPathComponent("KindleSyncMetadataCache.xml")
    try kindleXML.write(to: xml, atomically: true, encoding: .utf8)
    let books = try EbookPlatform.kindle.read(xml)
    #expect(books.count == 1)
    let b = try #require(books.first)
    #expect(b.key == "kindle:B00ABCDEFG" && b.asin == "B00ABCDEFG")
    #expect(b.authors == ["Ann Smith", "Bob Jones"])
    #expect(b.publisher == "Editora K" && b.pubDate == "2014-05-06")
    #expect(b.purchasedAt == "2015-07-08T09:10:11+0000")

    let lib = try LibraryDatabase()
    try await lib.importPlatform(.kindle, books)
    try await lib.importPlatform(.kindle, books)
    let (n, asin, store) = try await lib.db.read { d in
        (try Int.fetchOne(d, sql: "SELECT COUNT(*) FROM items"),
         try String.fetchOne(d, sql: "SELECT json_extract(extras,'$.asin') FROM items"),
         try String.fetchOne(d, sql: "SELECT s.name FROM purchases p JOIN stores s ON s.id = p.store_id"))
    }
    #expect(n == 1 && asin == "B00ABCDEFG" && store == "kindle")
}

@Test func kindleSQLiteReadsZBOOK() throws {
    let dir = try tempDir()
    let dbURL = dir.appendingPathComponent("BookData.sqlite")
    // sem ZRAWPUBLISHER: coluna ausente nao quebra
    try makeDB(dbURL, """
        CREATE TABLE ZBOOK (Z_PK INTEGER PRIMARY KEY, ZDISPLAYTITLE TEXT, ZDISPLAYAUTHOR TEXT,
          ZBOOKID TEXT, ZRAWPUBLICATIONDATE REAL, ZRAWBOOKTYPE TEXT);
        INSERT INTO ZBOOK VALUES (1, 'Livro Novo', 'Ann Smith', 'A:B01ZZZZZZZ-0', 0, 'kindle.ebook');
        INSERT INTO ZBOOK VALUES (2, 'Pessoal', 'Eu', 'A:PDOCXXXXXX-0', NULL, 'kindle.pdoc');
        INSERT INTO ZBOOK VALUES (3, 'Sem ASIN', 'X', '', NULL, 'kindle.ebook');
        """)
    let books = try EbookPlatform.kindle.read(dbURL)
    #expect(books.map(\.key) == ["kindle:B01ZZZZZZZ"])
    #expect(books.first?.asin == "B01ZZZZZZZ" && books.first?.authors == ["Ann Smith"])
    #expect(books.first?.pubDate == nil) // 0 = sem data no Core Data
}

@Test func appleBooksSkipsSamplesAndLinksOnlyDRMFreeFiles() async throws {
    let dir = try tempDir()
    let pdf = dir.appendingPathComponent("meu.pdf")
    try Data("%PDF-1.4".utf8).write(to: pdf)
    let pkg = dir.appendingPathComponent("pacote.epub")
    try FileManager.default.createDirectory(at: pkg, withIntermediateDirectories: true)
    let dbURL = dir.appendingPathComponent("BKLibrary-1-0.sqlite")
    try makeDB(dbURL, """
        CREATE TABLE ZBKLIBRARYASSET (Z_PK INTEGER PRIMARY KEY, ZASSETID TEXT, ZTITLE TEXT, ZAUTHOR TEXT,
          ZPATH TEXT, ZGENRE TEXT, ZPURCHASEDATE INTEGER, ZCREATIONDATE REAL, ZSTOREID TEXT,
          ZISSAMPLE INTEGER, ZCONTENTTYPE INTEGER);
        INSERT INTO ZBKLIBRARYASSET VALUES (1,'S1','Da Loja','Ann Smith','\(pdf.path)','Ficção',600000000,NULL,'123456',0,1);
        INSERT INTO ZBKLIBRARYASSET VALUES (2,'U1','Meu PDF','Eu',  '\(pdf.path)',NULL,NULL,600000000,NULL,0,1);
        INSERT INTO ZBKLIBRARYASSET VALUES (3,'U2','Pacote','Eu','\(pkg.path)',NULL,NULL,NULL,NULL,0,1);
        INSERT INTO ZBKLIBRARYASSET VALUES (4,'S2','Amostra','X',NULL,NULL,NULL,NULL,'9',1,1);
        INSERT INTO ZBKLIBRARYASSET VALUES (5,'S3','Audio','X','/x/a.m4b',NULL,NULL,NULL,'8',0,1);
        INSERT INTO ZBKLIBRARYASSET VALUES (6,'S4','Uma Serie',NULL,NULL,NULL,423532242,NULL,'7',0,5);
        """)
    let books = try EbookPlatform.applebooks.read(dbURL, filesRoot: pdf.deletingLastPathComponent())
    #expect(books.map(\.key).sorted() == ["applebooks:S1", "applebooks:U1", "applebooks:U2"])
    let store = try #require(books.first { $0.key == "applebooks:S1" })
    #expect(store.localFile == nil) // FairPlay
    #expect(store.purchasedAt == "2020-01-06T10:40:00Z") // epoch 2001 do Core Data
    #expect(store.genre == "Ficção")
    #expect(books.first { $0.key == "applebooks:U1" }?.localFile == pdf.resolvingSymlinksInPath().path)
    // fora da pasta permitida (ou /etc via symlink): nao vira download
    let outside = try EbookPlatform.applebooks.read(dbURL, filesRoot: URL(fileURLWithPath: "/nonexistent"))
    #expect(outside.allSatisfy { $0.localFile == nil })
    #expect(books.first { $0.key == "applebooks:U2" }?.localFile == nil) // pasta-pacote

    let lib = try LibraryDatabase()
    #expect(try await lib.importPlatform(.applebooks, books) == .init(books: 3, files: 1))
    #expect(try await lib.importPlatform(.applebooks, books) == .init(books: 3, files: 1))
    let n = try await lib.db.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM downloads") }
    #expect(n == 1)
}

/// XML de Kindle com entidade externa (XXE): nunca le arquivo do disco.
@Test func kindleXMLDoesNotResolveExternalEntities() throws {
    let xml = """
    <?xml version="1.0"?>
    <!DOCTYPE response [<!ENTITY leak SYSTEM "file:///etc/hosts">]>
    <response><add_update_list><meta_data><ASIN>B00ABCDEFG</ASIN><title>T &leak;</title>
    <cde_contenttype>EBOK</cde_contenttype></meta_data></add_update_list></response>
    """
    let books = (try? EbookPlatform.parseKindleXML(Data(xml.utf8))) ?? []
    #expect(!books.contains { ($0.title).contains("localhost") })
}
