import CoreGraphics
import CoreText
import Foundation
import GRDB
import Testing
@testable import LibraryCore

/// EPUB minimo de verdade: zip com container.xml + OPF (dc:identifier ISBN).
private func makeEPUB(_ url: URL, title: String, author: String, isbn: String) throws {
    let fm = FileManager.default
    let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? fm.removeItem(at: dir) }
    try fm.createDirectory(at: dir.appendingPathComponent("META-INF"), withIntermediateDirectories: true)
    try """
    <?xml version="1.0"?>
    <container><rootfiles><rootfile full-path="content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>
    """.write(to: dir.appendingPathComponent("META-INF/container.xml"), atomically: true, encoding: .utf8)
    try """
    <?xml version="1.0"?>
    <package xmlns="http://www.idpf.org/2007/opf"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:title>\(title)</dc:title><dc:creator>\(author)</dc:creator><dc:publisher>O'Reilly Media</dc:publisher>
    <dc:identifier>urn:isbn:\(isbn)</dc:identifier></metadata></package>
    """.write(to: dir.appendingPathComponent("content.opf"), atomically: true, encoding: .utf8)
    let p = Process()
    p.executableURL = URL(filePath: "/usr/bin/zip")
    p.arguments = ["-qr", url.path, "."]
    p.currentDirectoryURL = dir
    try p.run(); p.waitUntilExit()
    #expect(p.terminationStatus == 0)
}

/// MOBI minimo (o mesmo de LocalMetaExtraTests): PalmDB + MOBI + EXTH.
private func makeMOBI(_ exth: [(Int, String)]) -> Data {
    func u32(_ v: Int) -> [UInt8] { [UInt8(v >> 24 & 0xFF), UInt8(v >> 16 & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)] }
    var ex: [UInt8] = []
    for (tag, s) in exth { ex += u32(tag) + u32(8 + s.utf8.count) + Array(s.utf8) }
    ex = Array("EXTH".utf8) + u32(12 + ex.count) + u32(exth.count) + ex
    while ex.count % 4 != 0 { ex.append(0) }
    var r0 = [UInt8](repeating: 0, count: 16 + 232)
    func put(_ o: Int, _ b: [UInt8]) { r0.replaceSubrange(o ..< o + b.count, with: b) }
    let name = "Full Name"
    put(16, Array("MOBI".utf8)); put(20, u32(232)); put(28, u32(65001))
    put(84, u32(r0.count + ex.count)); put(88, u32(name.utf8.count))
    put(108, u32(0xFFFF_FFFF)); put(128, u32(0x40))
    r0 += ex + Array(name.utf8)
    var head = [UInt8](repeating: 0, count: 78)
    head[77] = 1
    return Data(head + u32(86) + [0, 0, 0, 0] + r0)
}

/// PDF de uma pagina com o texto (CoreText: o PDFKit le de volta).
private func makePDF(_ url: URL, text: String) {
    var box = CGRect(x: 0, y: 0, width: 612, height: 792)
    let ctx = CGContext(url as CFURL, mediaBox: &box, nil)!
    ctx.beginPDFPage(nil)
    let font = CTFontCreateWithName("Helvetica" as CFString, 12, nil)
    let line = CTLineCreateWithAttributedString(NSAttributedString(
        string: text, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font]))
    ctx.textPosition = CGPoint(x: 72, y: 700)
    CTLineDraw(line, ctx)
    ctx.endPDFPage()
    ctx.closePDF()
}

@Test func storeKeyFoldsAccentsAndCase() {
    #expect(FolderImport.storeKey("  Casa do  Código ") == "casa do codigo")
    #expect(FolderImport.storeKey("O'Reilly") == "o'reilly")
}

@Test func importsLooseBookFolder() async throws {
    let fm = FileManager.default
    let dir = fm.temporaryDirectory.appendingPathComponent("hbs-folder-\(UUID().uuidString)")
    defer { try? fm.removeItem(at: dir) }
    for sub in ["Go", "app-downloads", ".baixando"] {
        try fm.createDirectory(at: dir.appendingPathComponent(sub), withIntermediateDirectories: true)
    }
    // mesmo nome = um livro em dois formatos
    try makeEPUB(dir.appendingPathComponent("Go/Learning Go.epub"),
                 title: "Learning Go", author: "Jon Bodner", isbn: "9781492086895")
    try makeMOBI([(503, "Learning Go"), (104, "9781492086895")]).write(to: dir.appendingPathComponent("Go/Learning Go.mobi"))
    // outro nome, mesmo ISBN: junta no mesmo livro
    makePDF(dir.appendingPathComponent("lgo-print.pdf"), text: "ISBN 978-1-492-08689-5")
    // ISBN de edicao que ja existe (comprada no Humble): vira outra copia
    makePDF(dir.appendingPathComponent("Rust.pdf"), text: "ISBN: 978-1-61729-413-6")
    try Data("not really a comic".utf8).write(to: dir.appendingPathComponent("Quadrinhos Livres.cbz"))
    // arquivo que o app ja conhece pelo md5 (download sem vinculo)
    let known = dir.appendingPathComponent("known.pdf")
    makePDF(known, text: "already in the library")
    // pasta de downloads do app e staging: fora
    makePDF(dir.appendingPathComponent("app-downloads/x.pdf"), text: "ISBN 978-0-13-468599-1")
    makePDF(dir.appendingPathComponent(".baixando/y.pdf"), text: "ISBN 978-0-13-468599-1")

    let lib = try LibraryDatabase()
    let hs = try await lib.upsertStore(name: "humble")
    let hp = try await lib.upsertPurchase(Purchase(storeId: hs, remoteKey: "gk", title: "Bundle"))
    let rustItem = try await lib.upsertItem(Item(purchaseId: hp, remoteName: "Rust in Action", machineName: "rust"))
    let knownItem = try await lib.upsertItem(Item(purchaseId: hp, remoteName: "Known", machineName: "known"))
    let knownDl = try await lib.upsertDownload(Download(itemId: knownItem, format: "pdf",
                                                        md5: LibraryDatabase.md5Hex(of: known)))
    let rustEd: Int64 = try await lib.db.write { d in
        try d.execute(sql: "INSERT INTO works (title) VALUES ('Rust in Action')")
        try d.execute(sql: "INSERT INTO editions (work_id, isbn13, kind) VALUES (?, '9781617294136', 'digital')",
                      arguments: [d.lastInsertedRowID])
        let e = d.lastInsertedRowID
        try d.execute(sql: "UPDATE items SET edition_id = ? WHERE id = ?", arguments: [e, rustItem])
        return e
    }

    let skip = [dir.appendingPathComponent("app-downloads").path]
    #expect(FolderImport.scan(dir, skipping: skip).count == 5)
    let r = try await lib.importFolder(dir, store: "Casa do Código", skipping: skip)
    #expect(r == .init(newBooks: 2, linkedCopies: 1, existing: 1, noISBN: 1, files: 5))

    struct Row: Decodable, FetchableRecord { var remoteName: String; var formats: String; var isbn: String?
                                             var authors: String?; var edition: Int64?; var date: String? }
    let rows = try await lib.db.read { d in
        try Row.fetchAll(d, sql: """
            SELECT i.remote_name AS remoteName, group_concat(dl.format, ',') AS formats, e.isbn13 AS isbn,
                   (SELECT group_concat(a.name) FROM work_authors wa JOIN authors a ON a.id = wa.author_id
                    WHERE wa.work_id = e.work_id) AS authors, i.edition_id AS edition, p.purchased_at AS date
            FROM items i JOIN purchases p ON p.id = i.purchase_id JOIN stores s ON s.id = p.store_id
            JOIN downloads dl ON dl.item_id = i.id AND dl.local_path IS NOT NULL AND dl.md5 IS NOT NULL
            LEFT JOIN editions e ON e.id = i.edition_id
            WHERE s.name = 'casa do codigo' GROUP BY i.id ORDER BY i.remote_name
            """)
    }
    #expect(rows.map(\.remoteName) == ["Learning Go", "Quadrinhos Livres", "Rust"])
    #expect(Set(rows[0].formats.split(separator: ",")) == ["epub", "mobi", "pdf"])
    #expect(rows[0].isbn == "9781492086895" && rows[0].authors == "Jon Bodner")
    #expect(rows[2].edition == rustEd)
    #expect(rows[1].isbn == nil && rows[1].edition != nil)
    #expect(rows.allSatisfy { $0.date?.count == 10 })
    // conhecido: nao duplica, so ganha o caminho
    let knownPath = try await lib.db.read { try String.fetchOne($0, sql: "SELECT local_path FROM downloads WHERE id = ?",
                                                                 arguments: [knownDl]) }
    #expect(knownPath?.hasSuffix("/known.pdf") == true)

    // de novo: nada novo
    func counts() async throws -> [Int] {
        try await lib.db.read { d in
            try ["purchases", "items", "downloads", "editions"].map {
                try Int.fetchOne(d, sql: "SELECT count(*) FROM \($0)")!
            }
        }
    }
    let before = try await counts()
    let again = try await lib.importFolder(dir, store: "casa do codigo", skipping: skip)
    #expect(again == .init(existing: 5))
    #expect(try await counts() == before)
}

/// Revisao 16/10: PDF sem ISBN importado pelo titulo; depois chega o EPUB
/// do mesmo livro com ISBN. A chave saia so dos arquivos novos (ISBN) e
/// criava uma segunda compra para o mesmo livro.
@Test func reimportAddsNewFormatToSameItem() async throws {
    let fm = FileManager.default
    let dir = fm.temporaryDirectory.appendingPathComponent("hbs-folder-\(UUID().uuidString)")
    defer { try? fm.removeItem(at: dir) }
    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
    makePDF(dir.appendingPathComponent("Livro X.pdf"), text: "sem numero aqui")
    let lib = try LibraryDatabase()
    _ = try await lib.importFolder(dir, store: "pasta")
    try makeEPUB(dir.appendingPathComponent("Livro X.epub"),
                 title: "Livro X", author: "Ana", isbn: "9781492086895")
    _ = try await lib.importFolder(dir, store: "pasta")
    let (purchases, downloads) = try await lib.db.read { d in
        (try Int.fetchOne(d, sql: "SELECT count(*) FROM purchases")!,
         try Int.fetchOne(d, sql: "SELECT count(DISTINCT item_id) FROM downloads")!)
    }
    #expect(purchases == 1)
    #expect(downloads == 1)
}
