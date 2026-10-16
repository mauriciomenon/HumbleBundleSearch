import Foundation
import GRDB
import Testing
@testable import LibraryCore

/// Google Play Livros: respostas da API e exportacoes do Takeout SINTETICAS
/// (formato da API pela documentacao; Takeout sem exemplo real).
private func tempDir() throws -> URL {
    let u = FileManager.default.temporaryDirectory.appendingPathComponent("gp-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
    return u
}

private let page1 = """
{"kind":"books#volumes","totalItems":4,"items":[
 {"id":"AAAAAAAAAAA1","volumeInfo":{"title":"Comprado","subtitle":"Com ISBN","authors":["Ann Smith","Bob Jones"],
  "publisher":"Editora X","publishedDate":"2020-05-01","description":"Sinopse","pageCount":321,"language":"pt",
  "categories":["Computers"],
  "industryIdentifiers":[{"type":"ISBN_13","identifier":"9780306406157"},{"type":"ISBN_10","identifier":"0131103628"}],
  "imageLinks":{"thumbnail":"http://books.google.com/books/content?id=A&zoom=1&edge=curl"}},
  "userInfo":{"acquiredTime":"2021-02-03T04:05:06.000Z","updated":"2024-01-01T00:00:00.000Z"},
  "accessInfo":{"epub":{"isAvailable":true}}},
 {"id":"UPLOADED0001","volumeInfo":{"title":"Meu PDF enviado"},"userInfo":{"isUploaded":true,"updated":"2022-01-01T00:00:00.000Z"}},
 {"id":"ONLYISBN10x1","volumeInfo":{"title":"So ISBN-10","industryIdentifiers":[{"type":"OTHER","identifier":"UOM:39015"},
  {"type":"ISBN_10","identifier":"0306406152"}]}}
]}
"""
private let page2 = """
{"kind":"books#volumes","totalItems":4,"items":[{"id":"PAGE2VOLUME1","volumeInfo":{"title":"Segunda pagina"}}]}
"""
/// Estante 1 repete um volume da 7.
private let shelf1 = """
{"totalItems":1,"items":[{"id":"AAAAAAAAAAA1","volumeInfo":{"title":"Comprado"}}]}
"""

private func fakeFetch(shelf1Fails: Bool = false) -> @Sendable (URL) async throws -> Data {
    { url in
        let s = url.absoluteString
        #expect(s.contains("maxResults=40"))
        if s.contains("/bookshelves/7/") {
            return Data((s.contains("startIndex=0") ? page1 : page2).utf8)
        }
        if shelf1Fails { throw RateGate.HTTPStatus(code: 404) }
        return Data(shelf1.utf8)
    }
}

@Test func mylibraryPaginatesDedupesAndMaps() async throws {
    let books = try await GooglePlayBooks.fetchAll(fakeFetch())
    #expect(books.map(\.key) == ["googleplay:AAAAAAAAAAA1", "googleplay:UPLOADED0001",
                                 "googleplay:ONLYISBN10x1", "googleplay:PAGE2VOLUME1"])
    let a = books[0]
    #expect(a.title == "Comprado" && a.subtitle == "Com ISBN")
    #expect(a.authors == ["Ann Smith", "Bob Jones"])
    #expect(a.isbns == ["9780306406157", "0131103628"])
    #expect(a.isbn == "9780306406157")
    #expect(a.pages == 321 && a.language == "pt" && a.genre == "Computers")
    #expect(a.cover == "https://books.google.com/books/content?id=A&zoom=3")
    #expect(a.purchasedAt == "2021-02-03T04:05:06.000Z") // acquiredTime antes de updated
    #expect(a.localFile == nil)
    #expect(books[1].purchasedAt == "2022-01-01T00:00:00.000Z" && books[1].isbns.isEmpty)
    #expect(books[2].isbns == ["0306406152"] && books[2].isbn == "0306406152")
    // estante 1 ausente nao derruba a 7
    #expect(try await GooglePlayBooks.fetchAll(fakeFetch(shelf1Fails: true)).count == 4)
}

@Test func mylibraryImportIsIdempotentWithAllISBNs() async throws {
    let books = try await GooglePlayBooks.fetchAll(fakeFetch())
    let lib = try LibraryDatabase()
    #expect(try await lib.importPlatform(.googleplay, books) == .init(books: 4, files: 0))
    #expect(try await lib.importPlatform(.googleplay, books) == .init(books: 4, files: 0))
    let (stores, purchases, downloads, isbns) = try await lib.db.read { d in
        (try String.fetchAll(d, sql: "SELECT name FROM stores"),
         try Int.fetchOne(d, sql: "SELECT count(*) FROM purchases")!,
         try Int.fetchOne(d, sql: "SELECT count(*) FROM downloads")!,
         try String.fetchAll(d, sql: """
            SELECT ei.isbn13 FROM edition_isbns ei JOIN items i ON i.edition_id = ei.edition_id
            WHERE i.machine_name = 'googleplay:AAAAAAAAAAA1' ORDER BY 1
            """))
    }
    #expect(stores == ["googleplay"])
    #expect(purchases == 4 && downloads == 0) // DRM ou so no app do Google: nada para baixar
    // ISBN_10 de outra edicao (impresso) tambem entra, convertido para 13
    #expect(isbns == ["9780131103627", "9780306406157"])
}

@Test func pkceMatchesRFC7636Vector() {
    #expect(GoogleOAuth.challenge(for: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk")
            == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
    let v = GoogleOAuth.makeVerifier()
    #expect(v.count == 43)
    #expect(v.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" })
    #expect(v != GoogleOAuth.makeVerifier())
    let u = GoogleOAuth.authorizationURL(clientId: "cid", redirect: "http://127.0.0.1:5000", challenge: "ch", state: "st")
    let q = URLComponents(url: u, resolvingAgainstBaseURL: false)!.queryItems!
    #expect(q.contains(.init(name: "code_challenge_method", value: "S256")))
    #expect(q.contains(.init(name: "scope", value: "https://www.googleapis.com/auth/books")))
}

@Test func loopbackCallbackParsing() throws {
    let ok = "GET /?state=abc&code=4%2F0AX-y&scope=x HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n"
    #expect(try GoogleOAuth.parseCallback(ok, expectedState: "abc") == "4/0AX-y")
    #expect(throws: GoogleOAuth.Failure.wrongState) { try GoogleOAuth.parseCallback(ok, expectedState: "zzz") }
    #expect(throws: GoogleOAuth.Failure.wrongState) {
        try GoogleOAuth.parseCallback("GET /?code=x HTTP/1.1\r\n\r\n", expectedState: "abc")
    }
    #expect(throws: GoogleOAuth.Failure.denied) {
        try GoogleOAuth.parseCallback("GET /?state=abc&error=access_denied HTTP/1.1\r\n\r\n", expectedState: "abc")
    }
    #expect(throws: GoogleOAuth.Failure.noCode) {
        try GoogleOAuth.parseCallback("GET /?state=abc HTTP/1.1\r\n\r\n", expectedState: "abc")
    }
    #expect(GoogleOAuth.tokenFailure("invalid_grant") == .revoked)
    #expect(GoogleOAuth.tokenFailure("invalid_client") == .invalidClient)
}

/// Servidor de verdade em 127.0.0.1: state conferido. State errado recebe
/// 404 e o login segue esperando o retorno certo (aqui, ate o tempo limite).
@Test func loopbackServerReceivesOneRequest() async throws {
    for (state, sent, expect) in [("s1", "s1", "c0de"), ("s2", "outro", nil)] {
        let server = try LoopbackServer(expectedState: state)
        let port = try await server.start()
        let url = URL(string: "http://127.0.0.1:\(port)/?state=\(sent)&code=c0de")!
        async let page = URLSession.shared.data(from: url)
        do {
            let code = try await server.receive(timeout: expect == nil ? 1 : 10)
            #expect(code == expect)
        } catch {
            #expect(expect == nil && error as? GoogleOAuth.Failure == .timeout)
        }
        let (body, resp) = try await page
        if expect == nil {
            #expect((resp as? HTTPURLResponse)?.statusCode == 404)
        } else {
            #expect(String(decoding: body, as: UTF8.self).contains("Pronto"))
        }
    }
}

// MARK: Takeout

private func write(_ s: String, _ url: URL) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try s.write(to: url, atomically: true, encoding: .utf8)
}

/// Pasta com varios formatos plausiveis + um arquivo enviado + lixo.
private func makeTakeout() throws -> URL {
    let root = try tempDir().appendingPathComponent("Takeout")
    let pb = root.appendingPathComponent("Play Livros")
    // 1. lista no formato da API
    try write("""
        [{"id":"AAAAAAAAAAA1","volumeInfo":{"title":"Comprado","authors":["Ann Smith"],
          "industryIdentifiers":[{"type":"ISBN_13","identifier":"9780306406157"}]},
          "userInfo":{"acquiredTime":"2021-02-03"}}]
        """, pb.appendingPathComponent("Library.json"))
    // 2. objeto com chaves "humanas"
    try write("""
        {"books":[{"Title":"Livro Dois","Author":"Carl Doe & Dana Roe","ISBN":"978-1-4028-9462-6",
                   "Acquired Time":"2020-01-01","chapters":[{"title":"Capitulo 1"}]}]}
        """, pb.appendingPathComponent("Livro Dois/metadata.json"))
    // 3. CSV: repete o volume 1 (completa autor) e traz um sem ISBN
    try write("""
        Title,Authors,ISBN,Volume ID,Purchase Date
        Comprado,Ann Smith,"9780306406157, 0131103628",AAAAAAAAAAA1,2021-02-03
        Sem Isbn,Eve Poe,,,2019-09-09
        """, pb.appendingPathComponent("library.csv"))
    // 4. HTML com tabela
    try write("""
        <html><body><table><tr><th>Título</th><th>Autor</th><th>ISBN</th></tr>
        <tr><td>Livro Html</td><td>Fay Lee</td><td>0306406152</td></tr></table></body></html>
        """, pb.appendingPathComponent("Biblioteca.html"))
    // ignorados
    try write("{\"settings\":{\"theme\":\"dark\"}}", pb.appendingPathComponent("settings.json"))
    try write("nada", pb.appendingPathComponent("leia-me.txt"))
    // arquivo enviado pelo usuario
    try write("%PDF-1.4\n%%EOF\n", pb.appendingPathComponent("Uploads/Meu Livro Enviado.pdf"))
    return root
}

@Test func takeoutParsesSeveralShapes() throws {
    let s = GooglePlayTakeout.scan(try makeTakeout())
    #expect(s.books.map(\.key).sorted() == ["googleplay:AAAAAAAAAAA1", "googleplay:isbn:9780306406157",
                                            "googleplay:isbn:9781402894626", "googleplay:title:sem isbn|eve poe"])
    let byTitle = Dictionary(uniqueKeysWithValues: s.books.map { ($0.title, $0) })
    #expect(byTitle["Comprado"]?.key == "googleplay:AAAAAAAAAAA1")
    #expect(byTitle["Comprado"]?.isbns == ["9780306406157", "0131103628"]) // CSV completou
    #expect(byTitle["Comprado"]?.purchasedAt == "2021-02-03")
    #expect(byTitle["Livro Dois"]?.authors == ["Carl Doe", "Dana Roe"])
    #expect(byTitle["Livro Dois"]?.key == "googleplay:isbn:9781402894626")
    #expect(byTitle["Livro Dois"]?.purchasedAt == "2020-01-01")
    #expect(byTitle["Capitulo 1"] == nil) // nao desce dentro de um livro
    #expect(byTitle["Sem Isbn"]?.key == "googleplay:title:sem isbn|eve poe")
    #expect(byTitle["Livro Html"]?.isbn == "0306406152")
    #expect(s.books.count == 4)
    #expect(s.bookFiles == 1)
    #expect(Set(s.ignored) == ["Play Livros/settings.json", "Play Livros/leia-me.txt"])
    #expect(s.recognized.count == 4)
}

@Test func takeoutImportFolderAndZipIdempotent() async throws {
    let root = try makeTakeout()
    let lib = try LibraryDatabase()
    let extract = try tempDir()
    let r = try await lib.importGooglePlayTakeout(root, extractRoot: extract)
    #expect(r.platform.books == 4 && r.folder.files == 1)
    let again = try await lib.importGooglePlayTakeout(root, extractRoot: extract)
    #expect(again.platform.books == 4)
    func counts() async throws -> (Int, Int, [String]) {
        try await lib.db.read { d in
            (try Int.fetchOne(d, sql: "SELECT count(*) FROM purchases")!,
             try Int.fetchOne(d, sql: "SELECT count(*) FROM downloads")!,
             try String.fetchAll(d, sql: "SELECT name FROM stores ORDER BY 1"))
        }
    }
    let first = try await counts()
    #expect(first.0 == 5 && first.1 == 1)
    #expect(first.2 == ["googleplay"]) // enviados na mesma loja, nao numa a parte

    // .zip: extraido na pasta do app, nunca ao lado do zip
    let zipDir = try tempDir()
    let zip = zipDir.appendingPathComponent("takeout-2026.zip")
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
    p.arguments = ["-c", "-k", "--keepParent", root.path, zip.path]
    try p.run(); p.waitUntilExit()
    let lib2 = try LibraryDatabase()
    let z = try await lib2.importGooglePlayTakeout(zip, extractRoot: extract)
    #expect(z.platform.books == 4 && z.folder.files == 1)
    #expect(try FileManager.default.contentsOfDirectory(atPath: zipDir.path) == ["takeout-2026.zip"])
    #expect(FileManager.default.fileExists(atPath: extract.appendingPathComponent("takeout-2026/Takeout/Play Livros/library.csv").path))
    _ = try await lib2.importGooglePlayTakeout(zip, extractRoot: extract)
    let n = try await lib2.db.read { try Int.fetchOne($0, sql: "SELECT count(*) FROM downloads")! }
    #expect(n == 1)
    // reimportar com o zip corrompido: falha, mas a pasta ja extraida (com
    // os livros vinculados) fica intacta e nao sobra pasta de preparo
    try Data("nao e zip".utf8).write(to: zip)
    #expect(throws: (any Error).self) {
        _ = try GooglePlayTakeout.prepare(zip, extractRoot: extract)
    }
    #expect(FileManager.default.fileExists(atPath: extract.appendingPathComponent("takeout-2026/Takeout/Play Livros/library.csv").path))
    #expect(try FileManager.default.contentsOfDirectory(atPath: extract.path).filter { $0.hasPrefix(".staging") }.isEmpty)
}

@Test func takeoutWithNothingUsefulIsRejected() async throws {
    let dir = try tempDir()
    try write("oi", dir.appendingPathComponent("x.txt"))
    let lib = try LibraryDatabase()
    await #expect(throws: EbookPlatform.NotRecognized.self) {
        try await lib.importGooglePlayTakeout(dir, extractRoot: try tempDir())
    }
}

/// Zip do Takeout: nome de pasta seguro; extracao feita pelo app (unzip -p),
/// entao link simbolico do zip nunca vira link e nada sai do destino
/// (revisao de seguranca, 15/10).
@Test func takeoutZipExtractsWithoutSymlinksOrEscape() throws {
    #expect(GooglePlayTakeout.safeFolderName("..") == "takeout")
    #expect(GooglePlayTakeout.safeFolderName("takeout-2026 (1)") == "takeout-2026 _1")
    #expect(GooglePlayTakeout.safeComponents("../a/./../b.json") == ["a", "b.json"])
    #expect(GooglePlayTakeout.safeComponents("/..//") == nil)
    #expect(GooglePlayTakeout.unzipPattern("x[1]*.json") == "x\\[1\\]\\*.json")

    let dir = try tempDir()
    let src = dir.appendingPathComponent("a")
    try FileManager.default.createDirectory(at: src, withIntermediateDirectories: true)
    try Data("{\"title\":\"Livro\"}".utf8).write(to: src.appendingPathComponent("f.json"))
    // link para fora do destino, com extensao aceita
    try FileManager.default.createSymbolicLink(atPath: src.appendingPathComponent("evil.json").path,
                                               withDestinationPath: dir.path)
    let zip = Process()
    zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
    zip.currentDirectoryURL = dir
    zip.arguments = ["-qry", "evil.zip", "a"]
    try zip.run(); zip.waitUntilExit()
    let root = dir.appendingPathComponent("extract")
    let out = try GooglePlayTakeout.prepare(dir.appendingPathComponent("evil.zip"), extractRoot: root)
    #expect(FileManager.default.fileExists(atPath: out.appendingPathComponent("a/f.json").path))
    // nenhum link simbolico criado em lugar nenhum do destino
    let e = FileManager.default.enumerator(at: out, includingPropertiesForKeys: [.isSymbolicLinkKey])
    var links = 0
    while let u = e?.nextObject() as? URL {
        if (try? u.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true { links += 1 }
    }
    #expect(links == 0)
}

/// O mesmo livro pela API (chave = volumeId) e pelo Takeout (sem volumeId:
/// chave por ISBN ou por titulo+autor) aparecia duas vezes. A segunda
/// importacao reaproveita a compra que ja existe na loja.
@Test func takeoutAndApiDoNotDuplicate() async throws {
    let lib = try LibraryDatabase()
    func purchases() async throws -> Int {
        try await lib.db.read { try Int.fetchOne($0, sql: "SELECT count(*) FROM purchases") ?? 0 }
    }
    // API primeiro, Takeout depois com o mesmo ISBN
    var api = PlatformBook(key: "googleplay:VOL123", title: "Livro A")
    api.authors = ["Ana"]; api.isbn = "9780134685991"; api.isbns = ["9780134685991"]
    _ = try await lib.importPlatform(.googleplay, [api])
    let tk = GooglePlayTakeout.make(title: "Livro A", authors: ["Ana"],
                                    isbns: ["0134685997"], volumeId: nil, fields: [:])
    #expect(tk.key != api.key)
    _ = try await lib.importPlatform(.googleplay, [tk])
    #expect(try await purchases() == 1)

    // Takeout primeiro so com titulo+autor, API depois com volumeId
    let weak = GooglePlayTakeout.make(title: "Livro  B", authors: ["Bia"],
                                      isbns: [], volumeId: nil, fields: [:])
    _ = try await lib.importPlatform(.googleplay, [weak])
    var api2 = PlatformBook(key: "googleplay:VOL456", title: "livro b")
    api2.authors = ["Bia"]
    _ = try await lib.importPlatform(.googleplay, [api2])
    #expect(try await purchases() == 2)

    // livro diferente continua entrando
    var other = PlatformBook(key: "googleplay:VOL789", title: "Livro C")
    other.authors = ["Ana"]
    _ = try await lib.importPlatform(.googleplay, [other])
    #expect(try await purchases() == 3)
}

/// Revisao 16/10: titulo que so comeca igual nao junta (o upsert renomearia
/// a compra) e dois volumes com mesmo titulo+autor mas ISBNs diferentes nao
/// caem na mesma compra fraca do Takeout.
@Test func platformDedupDoesNotRenameOrMergeDistinctVolumes() async throws {
    let lib = try LibraryDatabase()
    func titles() async throws -> [String] {
        try await lib.db.read { try String.fetchAll($0, sql: "SELECT title FROM purchases ORDER BY title") }
    }
    var a = PlatformBook(key: "googleplay:V1", title: "Livro B")
    a.authors = ["Ana"]; a.isbn = "9780134685991"; a.isbns = ["9780134685991"]
    _ = try await lib.importPlatform(.googleplay, [a])
    let longer = GooglePlayTakeout.make(title: "Livro B2", authors: ["Ana"],
                                        isbns: ["9780134685991"], volumeId: nil, fields: [:])
    _ = try await lib.importPlatform(.googleplay, [longer])
    #expect(try await titles() == ["Livro B", "Livro B2"])

    let weak = GooglePlayTakeout.make(title: "Mesmo", authors: ["Rui"],
                                      isbns: ["9780306406157"], volumeId: nil, fields: [:])
    _ = try await lib.importPlatform(.googleplay, [weak])
    var other = PlatformBook(key: "googleplay:V9", title: "Mesmo")
    other.authors = ["Rui"]; other.isbn = "9781402894626"; other.isbns = ["9781402894626"]
    _ = try await lib.importPlatform(.googleplay, [other])
    #expect(try await titles().filter { $0 == "Mesmo" }.count == 2)
}

/// Red team 16/10: favicon/sondagem na porta local (sem o state) encerrava
/// o login. Agora e ignorado e o retorno certo, depois, ainda vale.
@Test func loopbackIgnoresStrayRequests() async throws {
    let server = try LoopbackServer(expectedState: "st8")
    let port = try await server.start()
    async let code = server.receive(timeout: 10)
    let stray = URL(string: "http://127.0.0.1:\(port)/favicon.ico")!
    let (_, r1) = try await URLSession.shared.data(from: stray)
    #expect((r1 as? HTTPURLResponse)?.statusCode == 404)
    let good = URL(string: "http://127.0.0.1:\(port)/?state=st8&code=4/abc")!
    _ = try await URLSession.shared.data(from: good)
    #expect(try await code == "4/abc")
}


/// Revisao 16/10 (codex): reimportar Takeout com entrada que falha nao apaga
/// o arquivo que a importacao anterior tinha extraido.
@Test func takeoutReimportKeepsFilesMissingFromNewZip() throws {
    let fm = FileManager.default
    let old = try tempDir(), staging = try tempDir()
    defer { try? fm.removeItem(at: old); try? fm.removeItem(at: staging) }
    try fm.createDirectory(at: old.appendingPathComponent("Play Livros"), withIntermediateDirectories: true)
    try Data("%PDF-1.4 bom".utf8).write(to: old.appendingPathComponent("Play Livros/livro.pdf"))
    try Data("velho".utf8).write(to: old.appendingPathComponent("Play Livros/meta.json"))
    try fm.createDirectory(at: staging.appendingPathComponent("Play Livros"), withIntermediateDirectories: true)
    try Data("novo".utf8).write(to: staging.appendingPathComponent("Play Livros/meta.json"))
    try GooglePlayTakeout.keepMissing(from: old, into: staging)
    #expect(try Data(contentsOf: staging.appendingPathComponent("Play Livros/livro.pdf")) == Data("%PDF-1.4 bom".utf8))
    #expect(try Data(contentsOf: staging.appendingPathComponent("Play Livros/meta.json")) == Data("novo".utf8))
}
