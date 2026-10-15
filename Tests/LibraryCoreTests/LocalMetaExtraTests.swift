import Foundation
import GRDB
import Testing
@testable import LibraryCore

/// MOBI minimo: PalmDB com 1 registro; record 0 = PalmDOC(16) + header
/// MOBI(232) + EXTH + nome completo.
private func syntheticMOBI(_ exth: [(Int, String)], fullName: String = "Full Name") -> Data {
    func u32(_ v: Int) -> [UInt8] { [UInt8(v >> 24 & 0xFF), UInt8(v >> 16 & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)] }
    var ex: [UInt8] = []
    for (tag, s) in exth { ex += u32(tag) + u32(8 + s.utf8.count) + Array(s.utf8) }
    ex = Array("EXTH".utf8) + u32(12 + ex.count) + u32(exth.count) + ex
    while ex.count % 4 != 0 { ex.append(0) }
    var r0 = [UInt8](repeating: 0, count: 16 + 232)
    func put(_ o: Int, _ b: [UInt8]) { r0.replaceSubrange(o ..< o + b.count, with: b) }
    put(16, Array("MOBI".utf8)); put(20, u32(232)); put(28, u32(65001))
    put(84, u32(r0.count + ex.count)); put(88, u32(fullName.utf8.count))
    put(108, u32(0xFFFF_FFFF)); put(128, u32(0x40))
    r0 += ex + Array(fullName.utf8)
    var head = [UInt8](repeating: 0, count: 78)
    head[77] = 1
    return Data(head + u32(86) + [0, 0, 0, 0] + r0)
}

@Test func readsMOBIEXTH() throws {
    let raw = syntheticMOBI([(503, "Learning Go"), (100, "Jon Bodner"), (101, "O'Reilly Media"),
                             (106, "2021-03-02"), (104, "978-1-492-08689-5"), (113, "B08XYZ1234")])
    let m = try #require(LocalMetadata.parseMOBI(raw))
    #expect(m.title == "Learning Go" && m.authors == ["Jon Bodner"] && m.publisher == "O'Reilly Media")
    #expect(m.date == "2021-03-02" && m.asin == "B08XYZ1234")
    #expect(m.isbn == "9781492086895" && m.isbnChoice?.verdict == .chosen)
    // sem 503: titulo do header MOBI
    #expect(LocalMetadata.parseMOBI(syntheticMOBI([(100, "Ann Lee")], fullName: "Header Title"))?.title == "Header Title")
    #expect(LocalMetadata.parseMOBI(Data("not a mobi".utf8)) == nil)
}

/// Bytes do arquivo nao sao confiaveis: truncado, lixo, EXTH mentindo
/// tamanho/contagem e unicode estranho nao derrubam o processo.
@Test func survivesGarbageFileBytes() {
    let ok = syntheticMOBI([(503, "Go"), (104, "9781492086895")])
    for n in stride(from: 0, through: ok.count, by: 1) { _ = LocalMetadata.parseMOBI(ok.prefix(n)) }
    _ = LocalMetadata.parseMOBI(ok.dropFirst(3))           // Data com startIndex != 0
    var huge = ok
    let exth = huge.range(of: Data("EXTH".utf8))!.lowerBound
    huge.replaceSubrange(exth + 8 ..< exth + 12, with: [0xFF, 0xFF, 0xFF, 0xFF])   // contagem absurda
    huge.replaceSubrange(exth + 16 ..< exth + 20, with: [0x7F, 0xFF, 0xFF, 0xFF])  // tamanho absurdo
    #expect(LocalMetadata.parseMOBI(huge)?.isbns.isEmpty ?? true)
    var lying = ok
    lying.replaceSubrange(76 ..< 78, with: [0xFF, 0xFF])                         // registros alem do fim
    #expect(LocalMetadata.parseMOBI(lying) == nil)
    var rng = SystemRandomNumberGenerator()
    for _ in 0 ..< 200 {
        var junk = Data((0 ..< Int.random(in: 0 ... 600, using: &rng)).map { _ in UInt8.random(in: 0 ... 255, using: &rng) })
        if junk.count > 20 { junk.replaceSubrange(16 ..< 20, with: Array("MOBI".utf8)) }
        _ = LocalMetadata.parseMOBI(junk)
    }
    for s in ["ISBN 978-1-492-08689-5\u{301}", "ISBN \u{2013}\u{301}978-1-492-08689-5 (e\u{1F600}", "ISBN 978-1-492-0868",
              "ISBN\n", "(", "ISBN 978-1-492-08689-5 (" + String(repeating: "\u{1F600}", count: 40),
              String(repeating: "9", count: 50_000), "\u{0000}ISBN 0-596-00712-4\u{FFFF}"] {
        _ = LocalMetadata.chooseISBN(LocalMetadata.candidates(inText: s), format: "pdf")
        _ = LocalMetadata.fromFilename(s)
    }
    #expect(LocalMetadata.candidates(inText: String(repeating: "9", count: 50_000)).isEmpty)
}

@Test func parsesFilenameMetadata() {
    let a = LocalMetadata.fromFilename("/x/Neal Ford - Software Architecture_ The Hard Parts (O'Reilly Media, 2021).pdf")
    #expect(a.authors == ["Neal Ford"] && a.title == "Software Architecture: The Hard Parts")
    #expect(a.publisher == "O'Reilly Media" && a.date == "2021")
    let b = LocalMetadata.fromFilename("Learning Go_ An Idiomatic Approach.epub")
    #expect(b.title == "Learning Go: An Idiomatic Approach" && b.authors.isEmpty)
    let c = LocalMetadata.fromFilename("9781492086895.pdf")
    #expect(c.isbn == "9781492086895" && c.title == nil)
    let d = LocalMetadata.fromFilename("Learning Go - ISBN 978-1-492-08689-5.epub")
    #expect(d.isbn == "9781492086895" && d.title == "Learning Go")
    #expect(LocalMetadata.fromFilename("linuxcommandline_2e.pdf").title == nil)   // slug
    let z = LocalMetadata.fromFilename("The Linux Command Line (Z-Library).pdf")
    #expect(z.title == "The Linux Command Line" && z.date == nil && z.publisher == nil)
}

/// Conferencia: le o arquivo baixado e compara com a edicao, sem gravar.
@Test func auditsDownloadedFileISBNs() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let good = dir.appendingPathComponent("a.mobi"), other = dir.appendingPathComponent("b.mobi")
    try syntheticMOBI([(104, "9781492086895")]).write(to: good)
    try syntheticMOBI([(104, "9781617294136")]).write(to: other)
    // sem ISBN no EXTH: cai no nome do arquivo
    let named = dir.appendingPathComponent("Go 9781492090014.mobi")
    try syntheticMOBI([(503, "Go")]).write(to: named)
    let lib = try LibraryDatabase()
    try await lib.db.write { d in
        try d.execute(sql: "INSERT INTO stores (id, name) VALUES (1, 'humble')")
        try d.execute(sql: "INSERT INTO purchases (id, store_id, remote_key, title) VALUES (1, 1, 'k', 'b')")
        for (i, path) in [good, other, named].enumerated() {
            let id = i + 1
            try d.execute(sql: "INSERT INTO works (id, title) VALUES (?, 'w')", arguments: [id])
            try d.execute(sql: "INSERT INTO editions (id, work_id, isbn13) VALUES (?, ?, '9781492086895')",
                          arguments: [id, id])
            try d.execute(sql: "INSERT INTO items (id, purchase_id, edition_id, remote_name, machine_name) VALUES (?, 1, ?, 'x', ?)",
                          arguments: [id, id, "m\(id)"])
            try d.execute(sql: "INSERT INTO downloads (item_id, format, local_path) VALUES (?, 'MOBI', ?)",
                          arguments: [id, path.path])
        }
    }
    #expect(try lib.fileISBNCheck(itemId: 1).map(\.status) == [.match])
    let bad = try lib.auditFileISBNs()
    #expect(bad.map(\.itemId) == [2, 3] && bad.allSatisfy { $0.status == .mismatch })
    #expect(bad.map(\.choice.isbn13) == ["9781617294136", "9781492090014"])
    // nada gravado
    let isbns = try await lib.db.read { try String.fetchAll($0, sql: "SELECT isbn13 FROM editions") }
    #expect(Set(isbns) == ["9781492086895"])
}
