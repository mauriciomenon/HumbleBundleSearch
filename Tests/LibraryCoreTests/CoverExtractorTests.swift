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
    let cover = png(4, 6)
    // lixo do Finder e "jpg" que nao e imagem ordenam antes da capa
    try Data("junk".utf8).write(to: pages.appendingPathComponent("__MACOSX/._000.png"))
    try Data("not an image".utf8).write(to: pages.appendingPathComponent("000.jpg"))
    try cover.write(to: pages.appendingPathComponent("001.png"))
    try png(8, 8).write(to: pages.appendingPathComponent("002.png"))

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
