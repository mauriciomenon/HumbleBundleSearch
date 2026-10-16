import AppKit
import Foundation
import Testing
@testable import LibraryCore

private func tempDir() throws -> URL {
    let u = FileManager.default.temporaryDirectory.appendingPathComponent("cover-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
    return u
}

private func png(_ w: Int, _ h: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    return rep.representation(using: .png, properties: [:])!
}

@Test func pdfCoverRendersFirstPage() throws {
    let dir = try tempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let url = dir.appendingPathComponent("book.pdf")
    // PDF de 1 pagina em retrato (300x450 pt), gerado aqui
    var box = CGRect(x: 0, y: 0, width: 300, height: 450)
    let ctx = try #require(CGContext(url as CFURL, mediaBox: &box, nil))
    ctx.beginPDFPage(nil)
    ctx.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
    ctx.fill(box)
    ctx.endPDFPage()
    ctx.closePDF()

    let data = try #require(BookCoverExtractor.pdfCover(url.path))
    #expect(data.starts(with: [0x89, 0x50, 0x4E, 0x47]))
    let rep = try #require(NSBitmapImageRep(data: data))
    // ~900 de largura (thumbnail pode arredondar) e proporcao mantida
    #expect(abs(Double(rep.size.width) - 900) <= 2)
    #expect(abs(Double(rep.size.height) / Double(rep.size.width) - 1.5) < 0.02)
    #expect(BookCoverExtractor.pdfCover(dir.appendingPathComponent("nao-existe.pdf").path) == nil)
}

@Test func cbzCoverTakesFirstRealImage() throws {
    let dir = try tempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let pages = dir.appendingPathComponent("pages")
    try FileManager.default.createDirectory(at: pages.appendingPathComponent("__MACOSX"),
                                            withIntermediateDirectories: true)
    let cover = png(400, 600)
    // lixo do Finder e "jpg" que nao e imagem ordenam antes da capa
    try Data("junk".utf8).write(to: pages.appendingPathComponent("__MACOSX/._000.png"))
    try Data("not an image".utf8).write(to: pages.appendingPathComponent("000.jpg"))
    try cover.write(to: pages.appendingPathComponent("001.png"))
    try png(800, 800).write(to: pages.appendingPathComponent("002.png"))

    let cbz = dir.appendingPathComponent("comic.cbz")
    let p = Process()
    p.executableURL = URL(filePath: "/usr/bin/zip")
    p.currentDirectoryURL = pages
    p.arguments = ["-q", "-r", cbz.path, "."]
    try p.run(); p.waitUntilExit()
    #expect(p.terminationStatus == 0)

    #expect(BookCoverExtractor.cbzCover(cbz.path) == cover)
    #expect(BookCoverExtractor.extract(from: cbz.path, format: "cbz") == cover)
}

/// Logo da editora marcado como capa no EPUB (O'Reilly 400x79) nao e capa;
/// a limpeza tira a versao ruim e devolve a edicao a outra capa.
@Test func bannerIsNotACoverAndIsDropped() async throws {
    #expect(BookCoverExtractor.looksLikeCover(png(400, 79)) == false)
    #expect(BookCoverExtractor.looksLikeCover(png(40, 60)) == false)
    #expect(BookCoverExtractor.looksLikeCover(png(400, 600)) == true)
    #expect(BookCoverExtractor.looksLikeCover(png(500, 500)) == true)
    #expect(BookCoverExtractor.looksLikeCover(Data("lixo".utf8)) == false)

    let lib = try LibraryDatabase()
    let s = try await lib.upsertStore(name: "humble")
    let p = try await lib.upsertPurchase(Purchase(storeId: s, remoteKey: "a", title: "B"))
    let item = try await lib.upsertItem(Item(purchaseId: p, remoteName: "Livro", machineName: "l"))
    _ = try await lib.enrichMissing { t, _ in var d = EditionDraft(); d.title = t; return d }
    let eid = try #require(try await lib.items(purchaseId: p).first { $0.id == item }?.editionId)

    let good = "https://example.com/capa.jpg"
    let bad = "book://cover/banner"
    try await lib.db.write { d in
        try CoverStore.put(d, png(400, 600), URL(string: good)!)
        try CoverStore.put(d, png(400, 79), URL(string: bad)!)
    }
    _ = try await lib.addCoverCandidate(eid, url: good, source: "openlibrary")
    _ = try await lib.addCoverCandidate(eid, url: bad, source: "book", select: true)
    #expect(try await lib.editionInfo(itemId: item)?.coverURL?.absoluteString == bad)

    #expect(try await lib.dropBadBookCovers() == 1)
    #expect(try await lib.editionInfo(itemId: item)?.coverURL?.absoluteString == good)
    #expect(try await lib.dropBadBookCovers() == 0)
}

/// PDF de pagina unica com a cor de fundo e o tamanho dados.
private func onePagePDF(_ url: URL, _ w: CGFloat, _ h: CGFloat) throws {
    var box = CGRect(x: 0, y: 0, width: w, height: h)
    let ctx = try #require(CGContext(url as CFURL, mediaBox: &box, nil))
    ctx.beginPDFPage(nil)
    ctx.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1))
    ctx.fill(box)
    ctx.endPDFPage()
    ctx.closePDF()
}

/// Capa aberta de grafica (contracapa + lombada + capa, em paisagem): a
/// tela recusava a imagem larga e mostrava o selo. Fica so a capa, a direita.
@Test func landscapePDFKeepsFrontCover() throws {
    let dir = try tempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let url = dir.appendingPathComponent("wrap.pdf")
    try onePagePDF(url, 900, 556)

    let data = try #require(BookCoverExtractor.extract(from: url.path, format: "pdf"))
    let rep = try #require(NSBitmapImageRep(data: data))
    #expect(rep.pixelsHigh > rep.pixelsWide)
    #expect(BookCoverExtractor.looksLikeCover(data))
}

/// Edicao com EPUB/CBZ e PDF: a imagem de capa do container ganha da
/// pagina 1 do PDF, que pode ser a capa aberta ou uma folha de rosto.
@Test func containerCoverBeatsPDF() async throws {
    let dir = try tempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let pdf = dir.appendingPathComponent("b.pdf")
    try onePagePDF(pdf, 300, 450)
    let pages = dir.appendingPathComponent("pages")
    try FileManager.default.createDirectory(at: pages, withIntermediateDirectories: true)
    let cover = png(400, 600)
    try cover.write(to: pages.appendingPathComponent("001.png"))
    let cbz = dir.appendingPathComponent("b.cbz")
    let p = Process()
    p.executableURL = URL(filePath: "/usr/bin/zip")
    p.currentDirectoryURL = pages
    p.arguments = ["-q", "-r", cbz.path, "."]
    try p.run(); p.waitUntilExit()

    let lib = try LibraryDatabase()
    let s = try await lib.upsertStore(name: "humble")
    let pu = try await lib.upsertPurchase(Purchase(storeId: s, remoteKey: "a", title: "B"))
    let item = try await lib.upsertItem(Item(purchaseId: pu, remoteName: "Livro", machineName: "l"))
    _ = try await lib.enrichMissing { t, _ in var d = EditionDraft(); d.title = t; return d }
    let eid = try #require(try await lib.items(purchaseId: pu).first { $0.id == item }?.editionId)
    // PDF inserido primeiro: sem ordem explicita, ele vinha antes
    try await lib.db.write { d in
        try d.execute(sql: "INSERT INTO downloads (item_id, format, local_path) VALUES (?, 'PDF', ?)",
                      arguments: [item, pdf.path])
        try d.execute(sql: "INSERT INTO downloads (item_id, format, local_path) VALUES (?, 'CBZ', ?)",
                      arguments: [item, cbz.path])
    }
    let url = try #require(try await lib.extractEditionCover(editionId: eid))
    #expect(try await lib.db.read { try CoverStore.data($0, URL(string: url)!) } == cover)
}

/// Capa escolhida a mao fica, mesmo sem forma de capa: a limpeza
/// automatica nao passa por cima da escolha do usuario.
@Test func manualBookCoverSurvivesCleanup() async throws {
    let lib = try LibraryDatabase()
    let s = try await lib.upsertStore(name: "humble")
    let p = try await lib.upsertPurchase(Purchase(storeId: s, remoteKey: "a", title: "B"))
    let item = try await lib.upsertItem(Item(purchaseId: p, remoteName: "Livro", machineName: "l"))
    _ = try await lib.enrichMissing { t, _ in var d = EditionDraft(); d.title = t; return d }
    let eid = try #require(try await lib.items(purchaseId: p).first { $0.id == item }?.editionId)
    let wide = "book://cover/wide"
    try await lib.db.write { try CoverStore.put($0, png(900, 556), URL(string: wide)!) }
    _ = try await lib.addCoverCandidate(eid, url: wide, source: "book")
    try await lib.selectEditionCover(eid, url: wide)

    #expect(try await lib.dropBadBookCovers() == 0)
    #expect(try await lib.editionInfo(itemId: item)?.coverURL?.absoluteString == wide)
}

/// Revisao 16/10: capa de arquivo larga so sai com substituta VALIDA. A
/// unica outra versao e um icone 70x70 da loja (arquivo ilegivel nesta
/// rodada): a atual fica, em vez de a edicao cair no icone.
@Test func badBookCoverKeptWithoutValidReplacement() async throws {
    let lib = try LibraryDatabase()
    let s = try await lib.upsertStore(name: "humble")
    let p = try await lib.upsertPurchase(Purchase(storeId: s, remoteKey: "a", title: "B"))
    let item = try await lib.upsertItem(Item(purchaseId: p, remoteName: "Livro", machineName: "l"))
    _ = try await lib.enrichMissing { t, _ in var d = EditionDraft(); d.title = t; return d }
    let eid = try #require(try await lib.items(purchaseId: p).first { $0.id == item }?.editionId)
    let icon = "https://example.com/icon.png", wide = "book://cover/wide2"
    try await lib.db.write { d in
        try CoverStore.put(d, png(70, 70), URL(string: icon)!)
        try CoverStore.put(d, png(900, 556), URL(string: wide)!)
    }
    _ = try await lib.addCoverCandidate(eid, url: icon, source: "humble")
    _ = try await lib.addCoverCandidate(eid, url: wide, source: "book", select: true)
    #expect(try await lib.dropBadBookCovers() == 0)
    #expect(try await lib.editionInfo(itemId: item)?.coverURL?.absoluteString == wide)
}

/// Seguranca 16/10: toda gravacao de capa valida os bytes — pagina HTML de
/// erro ou lixo vindo da rede nunca vira capa nem sobrescreve uma boa.
@Test func coverStoreRejectsNonImages() async throws {
    let lib = try LibraryDatabase()
    let url = URL(string: "https://example.com/c.jpg")!
    try await lib.db.write { try CoverStore.put($0, png(300, 450), url) }
    await #expect(throws: (any Error).self) {
        try await lib.db.write { try CoverStore.put($0, Data("<html>erro</html>".utf8) + Data(count: 600), url) }
    }
    #expect(try await lib.coverData(url) == png(300, 450))
}

/// Red team 16/10: MOBI com offsets alternados (0,N,0,N…) fazia cada
/// registro valer o arquivo inteiro — a busca da capa copiava GBs. Agora
/// termina rapido e sem capa.
@Test func mobiWithHostileOffsetsFinishesFast() throws {
    let n = 4000
    var raw = [UInt8](repeating: 0, count: 78 + n * 8)
    raw[76] = UInt8(n >> 8); raw[77] = UInt8(n & 0xFF)
    let size = 78 + n * 8 + 300
    for i in 0 ..< n {
        let o = i % 2 == 0 ? 78 + n * 8 : size - 1
        raw[78 + i * 8 ..< 78 + i * 8 + 4] = [UInt8(o >> 24 & 0xFF), UInt8(o >> 16 & 0xFF), UInt8(o >> 8 & 0xFF), UInt8(o & 0xFF)][...]
    }
    var r0 = [UInt8](repeating: 0, count: 300)
    r0[16 ..< 20] = Array("MOBI".utf8)[...]
    raw += r0
    let start = Date()
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mobi-\(UUID().uuidString).mobi")
    try Data(raw).write(to: dir)
    defer { try? FileManager.default.removeItem(at: dir) }
    #expect(BookCoverExtractor.mobiCover(dir.path) == nil)
    #expect(Date().timeIntervalSince(start) < 2)
}

/// Conserto automatico ao abrir o app: troca a capa de arquivo ruim que tem
/// substituta valida, faz copia antes, e roda uma vez so por versao da regra.
@Test func repairBookCoversRunsOncePerRuleVersion() async throws {
    let dir = try tempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let lib = try LibraryDatabase(path: dir.appendingPathComponent("lib.sqlite").path)
    let s = try await lib.upsertStore(name: "humble")
    let p = try await lib.upsertPurchase(Purchase(storeId: s, remoteKey: "a", title: "B"))
    let item = try await lib.upsertItem(Item(purchaseId: p, remoteName: "Livro", machineName: "l"))
    _ = try await lib.enrichMissing { t, _ in var d = EditionDraft(); d.title = t; return d }
    let eid = try #require(try await lib.items(purchaseId: p).first { $0.id == item }?.editionId)
    let good = "https://example.com/capa.jpg", wide = "book://cover/aberta"
    try await lib.db.write { d in
        try CoverStore.put(d, png(400, 600), URL(string: good)!)
        try CoverStore.put(d, png(900, 556), URL(string: wide)!)
    }
    _ = try await lib.addCoverCandidate(eid, url: good, source: "openlibrary")
    _ = try await lib.addCoverCandidate(eid, url: wide, source: "book", select: true)

    let backups = dir.appendingPathComponent("backups")
    #expect(try await lib.repairBookCoversIfNeeded(backupDir: backups) == 1)
    #expect(try await lib.editionInfo(itemId: item)?.coverURL?.absoluteString == good)
    #expect(try FileManager.default.contentsOfDirectory(atPath: backups.path).contains { $0.hasPrefix("pre-capas-") })
    #expect(try await lib.repairBookCoversIfNeeded(backupDir: backups) == nil)
}
