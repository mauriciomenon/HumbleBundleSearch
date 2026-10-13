import Foundation
import CryptoKit
import Testing
@testable import LibraryCore

private func md5(_ s: String) -> String {
    Insecure.MD5.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined()
}

private func tempDir() throws -> URL {
    let u = FileManager.default.temporaryDirectory
        .appendingPathComponent("hbs-dl-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
    return u
}

/// Rede falsa: o conteudo de cada URL e o proprio nome do arquivo.
private func fakeFetch(_ log: Log2? = nil, status: Int = 200) -> FileFetch {
    { url in
        log?.add(url.absoluteString)
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data(url.lastPathComponent.utf8).write(to: tmp)
        return (tmp, HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }
}

private final class Log2: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String] = []
    func add(_ s: String) { lock.lock(); items.append(s); lock.unlock() }
    var all: [String] { lock.lock(); defer { lock.unlock() }; return items }
}

/// Biblioteca com 2 bundles; "Go Book" nos dois (mesmo md5), pdf+epub.
private func seeded(urlExp: Int = 4_000_000_000) async throws -> (LibraryDatabase, [Int64]) {
    let lib = try LibraryDatabase()
    let s = try await lib.upsertStore(name: "humble")
    var ids: [Int64] = []
    for (k, key) in ["k1", "k2"].enumerated() {
        let p = try await lib.upsertPurchase(Purchase(storeId: s, remoteKey: key, title: "Bundle \(k)",
                                                      purchasedAt: "2024-0\(k + 1)-01"))
        var it = Item(purchaseId: p, remoteName: "Go Book", machineName: "go",
                      extras: #"{"payee":"O'Reilly Media"}"#)
        it.id = try await lib.upsertItem(it)
        for f in ["pdf", "epub"] {
            let name = "gobook.\(f)"
            ids.append(try await lib.upsertDownload(Download(
                itemId: it.id!, format: f, sizeBytes: 10,
                url: "https://cdn.humble.com/x/\(name)?t=st=1~exp=\(urlExp)~hmac=z",
                md5: md5(name))))
        }
        var d = EditionDraft(); d.title = "Go Book"; d.authors = ["Ann Lee"]
        d.publisher = "O'Reilly Media"; d.pubDate = "2022"; d.isbn13 = "9781492077213"
        try await lib.apply(d, to: it)
    }
    return (lib, ids)
}

@Test func downloadVerifiesDedupsAndResumes() async throws {
    let (lib, _) = try await seeded()
    let root = try tempDir()
    defer { try? FileManager.default.removeItem(at: root) }
    let calls = Log2()
    let settings = DownloadSettings(root: root.path, formats: ["pdf", "epub"])
    let r = try await lib.downloadBooks(settings, fetch: fakeFetch(calls), refresh: { _ in })
    // 4 linhas, 2 arquivos distintos: baixa 2, vincula a copia do outro bundle
    #expect(r.downloaded == 2 && r.linked == 2 && r.failures.isEmpty)
    #expect(calls.all.count == 2)
    let names = try FileManager.default.contentsOfDirectory(atPath: root.path).sorted()
    #expect(names == [".baixando", "gobook.epub", "gobook.pdf"])
    // segunda rodada: nada a baixar
    let r2 = try await lib.downloadBooks(settings, fetch: fakeFetch(calls), refresh: { _ in })
    #expect(r2.alreadyHad == 4 && r2.downloaded == 0 && calls.all.count == 2)
}

@Test func torrentFolderLinkedBeforeDownloadSkipsNetwork() async throws {
    let (lib, _) = try await seeded()
    let root = try tempDir(), torrents = try tempDir()
    defer {
        try? FileManager.default.removeItem(at: root)
        try? FileManager.default.removeItem(at: torrents)
    }
    // arquivos ja baixados por torrent, com outro nome, em subpasta
    let sub = torrents.appendingPathComponent("Humble Bundle/Go")
    try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
    try Data("gobook.pdf".utf8).write(to: sub.appendingPathComponent("Go Book (2022).pdf"))

    #expect(try await lib.linkLocalFiles(in: torrents) == 2)
    let calls = Log2()
    let r = try await lib.downloadBooks(
        DownloadSettings(root: root.path, formats: ["pdf"]),
        fetch: fakeFetch(calls), refresh: { _ in })
    #expect(r.downloaded == 0 && r.alreadyHad == 2 && calls.all.isEmpty)
}

@Test func downloadRejectsCorruptFile() async throws {
    let (lib, _) = try await seeded()
    let root = try tempDir()
    defer { try? FileManager.default.removeItem(at: root) }
    let corrupt: FileFetch = { url in
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data("lixo".utf8).write(to: tmp)
        return (tmp, HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }
    let r = try await lib.downloadBooks(DownloadSettings(root: root.path, formats: ["pdf"]),
                                        fetch: corrupt, refresh: { _ in })
    #expect(r.downloaded == 0 && r.failures.count == 2)
    // nada pela metade na pasta, nem na interna
    #expect(try FileManager.default.contentsOfDirectory(atPath: root.path) == [".baixando"])
    #expect(try FileManager.default.contentsOfDirectory(
        atPath: root.appendingPathComponent(".baixando").path).isEmpty)
}

@Test func downloadRefreshesExpiredLinks() async throws {
    let (lib, ids) = try await seeded(urlExp: 1000) // vencido
    let root = try tempDir()
    defer { try? FileManager.default.removeItem(at: root) }
    let refreshed = Log2()
    let r = try await lib.downloadBooks(
        DownloadSettings(root: root.path, formats: ["pdf"]), fetch: fakeFetch(),
        refresh: { key in
            refreshed.add(key)
            // o refresh real reimporta o pedido com link novo
            for id in ids {
                try await lib.db.write { d in
                    try d.execute(sql: "UPDATE downloads SET url=replace(url,'exp=1000','exp=4000000000') WHERE id=?",
                                  arguments: [id])
                }
            }
        })
    #expect(r.downloaded == 1 && r.linked == 1)
    #expect(refreshed.all == ["k1"]) // o segundo bundle so vinculou
    #expect(LibraryDatabase.isExpired("https://x/a.pdf?t=st=1~exp=1000~hmac=a"))
    #expect(!LibraryDatabase.isExpired("https://x/a.pdf?t=st=1~exp=4000000000~hmac=a"))
}

private actor Gauge {
    var now = 0, peak = 0
    func enter() { now += 1; peak = max(peak, now) }
    func leave() { now -= 1 }
}

/// Ate 3 simultaneos, nunca mais; todos os arquivos distintos baixados.
@Test func downloadRunsInParallelBounded() async throws {
    let lib = try LibraryDatabase()
    let s = try await lib.upsertStore(name: "humble")
    let p = try await lib.upsertPurchase(Purchase(storeId: s, remoteKey: "k", title: "B"))
    for i in 0..<8 {
        let id = try await lib.upsertItem(Item(purchaseId: p, remoteName: "Book \(i)", machineName: "b\(i)"))
        let name = "book\(i).pdf"
        _ = try await lib.upsertDownload(Download(itemId: id, format: "pdf", sizeBytes: 9,
            url: "https://cdn.humble.com/\(name)?t=st=1~exp=4000000000~hmac=z", md5: md5(name)))
    }
    let root = try tempDir()
    defer { try? FileManager.default.removeItem(at: root) }
    let gauge = Gauge()
    let inner = fakeFetch()
    let r = try await lib.downloadBooks(
        DownloadSettings(root: root.path, formats: ["pdf"]),
        fetch: { url in
            await gauge.enter()
            try await Task.sleep(for: .milliseconds(30))
            let out = try await inner(url)
            await gauge.leave()
            return out
        }, refresh: { _ in })
    #expect(r.downloaded == 8 && r.failures.isEmpty)
    let peak = await gauge.peak
    #expect(peak > 1 && peak <= 3)
}

/// So os livros escolhidos; preferencia antiga (sem o campo) segue valendo.
@Test func downloadOnlyChosenBooks() async throws {
    let lib = try LibraryDatabase()
    let s = try await lib.upsertStore(name: "humble")
    let p = try await lib.upsertPurchase(Purchase(storeId: s, remoteKey: "k", title: "B"))
    var ids: [Int64] = []
    for i in 0..<3 {
        let id = try await lib.upsertItem(Item(purchaseId: p, remoteName: "Book \(i)", machineName: "b\(i)"))
        ids.append(id)
        let name = "book\(i).pdf"
        _ = try await lib.upsertDownload(Download(itemId: id, format: "pdf", sizeBytes: 9,
            url: "https://cdn.humble.com/\(name)?t=st=1~exp=4000000000~hmac=z", md5: md5(name)))
    }
    let root = try tempDir()
    defer { try? FileManager.default.removeItem(at: root) }
    let chosen = DownloadSettings(root: root.path, formats: ["pdf"], onlyItems: [ids[0], ids[2]])
    #expect(try await lib.downloadSummary(formats: ["pdf"], items: chosen.onlyItems).files == 2)
    let r = try await lib.downloadBooks(chosen, fetch: fakeFetch(), refresh: { _ in })
    #expect(r.downloaded == 2)
    #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).sorted()
            == [".baixando", "book0.pdf", "book2.pdf"])
    // conjunto vazio = nada (nao "todos")
    #expect(try await lib.downloadPlan(formats: ["pdf"], items: []).isEmpty)

    let old = #"{"root":"/x","formats":["pdf"]}"#
    let decoded = try JSONDecoder().decode(DownloadSettings.self, from: Data(old.utf8))
    #expect(decoded.onlyItems == nil && decoded.root == "/x")
}

/// Link recusado (403) sem `exp` vencido: renova o pedido uma vez e baixa.
@Test func downloadRetriesAfterForbidden() async throws {
    let (lib, ids) = try await seeded()
    let root = try tempDir()
    defer { try? FileManager.default.removeItem(at: root) }
    let refreshes = Log2()
    let r = try await lib.downloadBooks(
        DownloadSettings(root: root.path, formats: ["pdf"]),
        fetch: { url in
            // so o link "novo" funciona
            guard url.absoluteString.contains("hmac=novo") else {
                let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                try Data().write(to: tmp)
                return (tmp, HTTPURLResponse(url: url, statusCode: 403, httpVersion: nil, headerFields: nil)!)
            }
            return try await fakeFetch()(url)
        },
        refresh: { key in
            refreshes.add(key)
            for id in ids {
                try await lib.db.write { d in
                    try d.execute(sql: "UPDATE downloads SET url=replace(url,'hmac=z','hmac=novo') WHERE id=?",
                                  arguments: [id])
                }
            }
        })
    #expect(r.downloaded == 1 && r.linked == 1 && r.failures.isEmpty)
    #expect(refreshes.all == ["k1"])
}

/// Fonte que da o distribuidor como editora: grava a editora da Humble.
@Test func distributorPublisherReplacedByPayee() async throws {
    let lib = try LibraryDatabase()
    let s = try await lib.upsertStore(name: "humble")
    let p = try await lib.upsertPurchase(Purchase(storeId: s, remoteKey: "k", title: "B"))
    var it = Item(purchaseId: p, remoteName: "Rust Book", machineName: "r",
                  extras: #"{"payee":"Packt"}"#)
    it.id = try await lib.upsertItem(it)
    var d = EditionDraft(); d.title = "Rust Book"; d.publisher = "de Gruyter GmbH, Walter"
    try await lib.apply(d, to: it)
    #expect(try await lib.editionInfo(itemId: it.id!)?.publisher == "Packt")
    // editora de verdade (nao distribuidor) fica como veio
    var it2 = Item(purchaseId: p, remoteName: "Go Book", machineName: "g",
                   extras: #"{"payee":"Packt"}"#)
    it2.id = try await lib.upsertItem(it2)
    var d2 = EditionDraft(); d2.title = "Go Book"; d2.publisher = "Packt Publishing"
    try await lib.apply(d2, to: it2)
    #expect(try await lib.editionInfo(itemId: it2.id!)?.publisher == "Packt Publishing")
}

/// Os dois casos reais: payee errado (Manning como Packt) e link errado
/// (O'Reilly com link da Packt). O bundle desempata.
@Test func payeeResolvedByLinkWhenBundleAgrees() {
    #expect(LibraryDatabase.resolvePayee(
        "Packt", url: "https://www.manning.com/books/rust-web-development",
        bundle: "Humble Tech Book Bundle: Serious Web Development by Manning") == "Manning Publications")
    #expect(LibraryDatabase.resolvePayee(
        "O'Reilly", url: "https://www.packtpub.com/big-data/tensorflow-deep-learning",
        bundle: "Humble Tech Book Bundle: Machine Learning, AI, and Bots by O'Reilly") == "O'Reilly")
    // concordam (selo da mesma casa): nada muda
    #expect(LibraryDatabase.resolvePayee("Springer", url: "https://www.apress.com/x", bundle: "by Apress") == "Springer")
    // sem payee: o dominio basta
    #expect(LibraryDatabase.resolvePayee(nil, url: "https://nostarch.com/x", bundle: nil) == "No Starch Press")
}

@Test func importStoresResolvedPayee() async throws {
    let lib = try LibraryDatabase()
    let order: [String: Any] = [
        "gamekey": "g1", "product": ["human_name": "Bundle by Manning"],
        "subproducts": [["machine_name": "rwd", "human_name": "Rust Web Development",
                         "url": "https://www.manning.com/books/rust-web-development",
                         "payee": ["human_name": "Packt"]]]]
    try await lib.importOrders([order], source: "test")
    let extras = try await lib.db.read { d in
        try String.fetchOne(d, sql: "SELECT extras FROM items")
    }
    #expect(LibraryDatabase.payeeInExtras(extras) == "Manning Publications")
    #expect(extras?.contains("payee_humble") == true)
    // o livro importado ja aparece em Obras (esqueleto), sem esperar o
    // enriquecimento
    let noEdition = try await lib.db.read { d in
        try Int.fetchOne(d, sql: "SELECT count(*) FROM items WHERE edition_id IS NULL")
    }
    #expect(noEdition == 0)
    #expect(try await lib.workRows().map(\.title) == ["Rust Web Development"])
}

@Test func previewRenameAndValidation() throws {
    let root = try tempDir()
    defer { try? FileManager.default.removeItem(at: root) }
    let r = root.path
    let a = FileMove(from: "\(r)/a.pdf", to: "\(r)/Packt/Livro A.pdf", downloadIds: [1])
    let b = FileMove(from: "\(r)/b.pdf", to: "\(r)/Packt/Livro B.pdf", downloadIds: [2])
    // extensao preservada, digitada ou nao; ":" higienizado
    #expect(BookOrganizer.renamed(a, to: "Meu: livro").to == "\(r)/Packt/Meu- livro.pdf")
    #expect(BookOrganizer.renamed(a, to: "Meu livro.PDF").to == "\(r)/Packt/Meu livro.pdf")
    #expect(BookOrganizer.validate([a, b], root: r).isEmpty)
    // renomear B pro nome de A: conflito (sem diferenciar caixa — APFS)
    let clash = BookOrganizer.renamed(b, to: "livro a")
    #expect(BookOrganizer.validate([a, clash], root: r) == ["livro a.pdf: dois arquivos com o mesmo nome",
                                                            "Livro A.pdf: dois arquivos com o mesmo nome"].sorted())
    // arquivo que fica ocupa o nome
    try Data().write(to: root.appendingPathComponent("fica.pdf"))
    let onto = FileMove(from: "\(r)/a.pdf", to: "\(r)/fica.pdf", downloadIds: [1])
    #expect(BookOrganizer.validate([onto], root: r) == ["fica.pdf: já existe um arquivo com esse nome"])
}

/// Sem dado confiavel, nao renomeia: cada motivo; o nome mantido e o original.
@Test func renameBlockedWithoutReliableMetadata() {
    func src(_ f: (inout OrganizeSource) -> Void) -> OrganizeSource {
        var s = OrganizeSource(path: "/r/x.pdf", downloadIds: [1], title: "Learning Go",
                               authors: ["Jon Bodner"], publisher: "O'Reilly", year: "2021",
                               isbn: "9781492077213", format: "pdf", bundle: "B",
                               originalName: "learninggo.pdf", remoteName: "Learning Go")
        f(&s); return s
    }
    let p = OrganizeOptions.defaultPattern
    #expect(BookOrganizer.renameBlock(src { _ in }, pattern: p) == nil)
    #expect(BookOrganizer.renameBlock(src { $0.hasEdition = false }, pattern: p) == "sem metadados")
    #expect(BookOrganizer.renameBlock(src { $0.skeleton = true }, pattern: p)?.hasPrefix("só o título") == true)
    #expect(BookOrganizer.renameBlock(src { $0.isbn = nil }, pattern: p)?.hasPrefix("confiança baixa") == true)
    // enriquecimento casou outro livro: titulo nao bate com o da Humble
    #expect(BookOrganizer.renameBlock(src { $0.title = "Programming Rust" }, pattern: p)?
            .contains("difere") == true)
    // subtitulo a mais nao e conflito
    #expect(BookOrganizer.renameBlock(src { $0.title = "Learning Go: An Idiomatic Approach" }, pattern: p) == nil)
    // campo do padrao vazio
    #expect(BookOrganizer.renameBlock(src { $0.authors = [] }, pattern: p) == "falta {autor}")
    #expect(BookOrganizer.renameBlock(src { $0.authors = [] }, pattern: "{titulo} ({ano})") == nil)

    // no plano: bloqueado vai pra pasta da editora com o nome ORIGINAL
    let root = URL(fileURLWithPath: "/r")
    let plan = BookOrganizer.plan([src { $0.isbn = nil; $0.path = "/r/Renomeado.pdf" }],
                                  root: root, options: OrganizeOptions())
    #expect(plan.first?.to == "/r/O'Reilly/learninggo.pdf")
    #expect(plan.first?.kept?.hasPrefix("confiança baixa") == true)
}

@Test func organizerNamesFromPattern() {
    let s = OrganizeSource(path: "/r/gobook.pdf", downloadIds: [1], title: "Go: The Book",
                           authors: ["Ann Lee", "Bo"], publisher: "O’Reilly Media, Inc.",
                           year: nil, isbn: nil, format: "pdf", bundle: "B")
    // ano vazio leva o "()" junto; ":" vira "-"
    #expect(BookOrganizer.name(for: s, pattern: OrganizeOptions.defaultPattern) == "Go- The Book - Ann Lee.pdf")
    #expect(BookOrganizer.name(for: s, pattern: "{editora} - {autores} - {original}") == "O'Reilly - Ann Lee, Bo - gobook.pdf")
    #expect(BookOrganizer.publisherFolder("O'Reilly Media, Inc.") == "O'Reilly")
    #expect(BookOrganizer.publisherFolder(nil) == "Sem editora")
}

@Test func organizeAppliesKeepsAndUndoes() async throws {
    let (lib, _) = try await seeded()
    let root = try tempDir()
    defer { try? FileManager.default.removeItem(at: root) }
    _ = try await lib.downloadBooks(DownloadSettings(root: root.path, formats: ["pdf", "epub"]),
                                    fetch: fakeFetch(), refresh: { _ in })
    let fm = FileManager.default
    // arquivo de fora que ja ocupa o nome alvo: plano desvia pra "(2)"
    try fm.createDirectory(at: root.appendingPathComponent("O'Reilly"), withIntermediateDirectories: true)
    try Data("x".utf8).write(to: root.appendingPathComponent("O'Reilly/Go Book - Ann Lee (2022).pdf"))

    // editora marcada como "manter nome": so entra na pasta, nome do Humble
    let keep = try await lib.organizePlan(root: root.path,
                                          options: OrganizeOptions(keepName: ["O'Reilly"]))
    #expect(keep.map { URL(fileURLWithPath: $0.to).lastPathComponent }.sorted()
            == ["gobook.epub", "gobook.pdf"])

    let opts = OrganizeOptions()
    let plan = try await lib.organizePlan(root: root.path, options: opts)
    #expect(plan.map { URL(fileURLWithPath: $0.to).lastPathComponent }.sorted()
            == ["Go Book - Ann Lee (2022) (2).pdf", "Go Book - Ann Lee (2022).epub"])
    #expect(plan.allSatisfy { $0.downloadIds.count == 2 }) // copia dos 2 bundles
    let res = try await lib.applyOrganize(plan)
    #expect(res.failures.isEmpty)
    #expect(fm.fileExists(atPath: root.appendingPathComponent("O'Reilly/Go Book - Ann Lee (2022).epub").path))
    // local_path seguiu o arquivo: rodar o download de novo nao rebaixa nada
    let again = try await lib.downloadBooks(DownloadSettings(root: root.path, formats: ["pdf", "epub"]),
                                            fetch: fakeFetch(), refresh: { _ in })
    #expect(again.alreadyHad == 4 && again.downloaded == 0)
    // replanejar com a mesma opcao: nada a mover
    #expect(try await lib.organizePlan(root: root.path, options: opts).isEmpty)

    // "manter" depois de renomeado: volta ao nome com que o arquivo CHEGOU
    let back2 = try await lib.organizePlan(root: root.path,
                                           options: OrganizeOptions(keepName: ["O'Reilly"]))
    #expect(back2.map { URL(fileURLWithPath: $0.to).lastPathComponent }.sorted()
            == ["gobook.epub", "gobook.pdf"])
    #expect(back2.allSatisfy { $0.kept == "editora marcada para manter o nome" })

    // desfazer devolve os arquivos e os caminhos no banco
    let undo = try await lib.undoLastOrganize()
    #expect(undo.restored == 2 && undo.failures.isEmpty)
    #expect(fm.fileExists(atPath: root.appendingPathComponent("gobook.pdf").path))
    #expect(try await lib.lastOrganizeBatch() == nil)
    let back = try await lib.downloadBooks(DownloadSettings(root: root.path, formats: ["pdf", "epub"]),
                                           fetch: fakeFetch(), refresh: { _ in })
    #expect(back.alreadyHad == 4)
}

/// Lote com troca (A→B e B→A): aplicar e desfazer passam por nomes
/// temporarios — antes o desfazer falhava sempre e travava a pilha. Arquivo
/// apagado por fora sai da pilha em vez de bloquear o desfazer.
@Test func organizeSwapUndoesAndMissingFileDoesNotBlock() async throws {
    let (lib, _) = try await seeded()
    let root = try tempDir()
    defer { try? FileManager.default.removeItem(at: root) }
    _ = try await lib.downloadBooks(DownloadSettings(root: root.path, formats: ["pdf", "epub"]),
                                    fetch: fakeFetch(), refresh: { _ in })
    let fm = FileManager.default
    let pdf = root.appendingPathComponent("gobook.pdf").path
    let epub = root.appendingPathComponent("gobook.epub").path
    let pdfData = try Data(contentsOf: URL(fileURLWithPath: pdf))
    let ids = try await lib.organizePlan(root: root.path, options: OrganizeOptions())
    let pdfIds = try #require(ids.first { $0.from == pdf }).downloadIds
    let epubIds = try #require(ids.first { $0.from == epub }).downloadIds
    let swap = [FileMove(from: pdf, to: epub, downloadIds: pdfIds),
                FileMove(from: epub, to: pdf, downloadIds: epubIds)]
    #expect(try await lib.applyOrganize(swap).failures.isEmpty)
    #expect(try Data(contentsOf: URL(fileURLWithPath: epub)) == pdfData)
    let undo = try await lib.undoLastOrganize()
    #expect(undo.restored == 2 && undo.failures.isEmpty, "\(undo.failures)")
    #expect(try Data(contentsOf: URL(fileURLWithPath: pdf)) == pdfData)
    #expect(try await lib.lastOrganizeBatch() == nil)

    // arquivo do lote apagado por fora: o resto volta, o lote sai da pilha
    let plan = try await lib.organizePlan(root: root.path, options: OrganizeOptions())
    #expect(try await lib.applyOrganize(plan).failures.isEmpty)
    try fm.removeItem(atPath: try #require(plan.first { $0.from == epub }).to)
    let undo2 = try await lib.undoLastOrganize()
    #expect(undo2.restored == 1 && undo2.failures.count == 1)
    #expect(fm.fileExists(atPath: pdf))
    #expect(try await lib.lastOrganizeBatch() == nil)
}

/// Sem md5 do Humble: tamanho diferente ou pagina HTML nao entram como livro.
@Test func fetchWithoutMD5ChecksSizeAndHTML() async throws {
    let staging = try tempDir()
    defer { try? FileManager.default.removeItem(at: staging) }
    func fetch(_ body: String, mime: String) -> FileFetch {
        { url in
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try Data(body.utf8).write(to: tmp)
            return (tmp, HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                         headerFields: ["Content-Type": mime])!)
        }
    }
    func file(size: Int64?) -> PlannedFile {
        PlannedFile(downloadId: 1, gamekey: "k", title: "T", format: "zip",
                    url: "https://cdn.humble.com/t.zip", md5: nil, sizeBytes: size, localPath: nil)
    }
    func isOK(_ o: LibraryDatabase.FetchOutcome) -> Bool { if case .ok = o { return true }; return false }
    let short = await LibraryDatabase.fetchVerified(file(size: 999), staging: staging,
                                                    fetch: fetch("abc", mime: "application/zip"))
    #expect(!isOK(short))
    let html = await LibraryDatabase.fetchVerified(file(size: nil), staging: staging,
                                                   fetch: fetch("<html>login</html>", mime: "text/html"))
    #expect(!isOK(html))
    let good = await LibraryDatabase.fetchVerified(file(size: 3), staging: staging,
                                                   fetch: fetch("abc", mime: "application/zip"))
    #expect(isOK(good))
}

/// md5 do Humble desatualizado (editora trocou o arquivo): aceita se o
/// arquivo bate com o ETag do CDN; sem ETag (ou ETag multipart) recusa.
/// Conexao perdida e tentada de novo.
@Test func staleHumbleMD5AcceptedByETagAndDropsRetried() async throws {
    let staging = try tempDir()
    defer { try? FileManager.default.removeItem(at: staging) }
    let calls = Counter()
    func fetch(etag: String?, dropFirst: Bool = false) -> FileFetch {
        { url in
            if dropFirst, await calls.next() == 1 { throw URLError(.networkConnectionLost) }
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try Data("novo".utf8).write(to: tmp)
            return (tmp, HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                         headerFields: etag.map { ["ETag": $0] } ?? [:])!)
        }
    }
    let f = PlannedFile(downloadId: 1, gamekey: "k", title: "T", format: "epub",
                        url: "https://cdn.humble.com/t.epub", md5: md5("velho"), sizeBytes: 5, localPath: nil)
    func isOK(_ o: LibraryDatabase.FetchOutcome) -> Bool { if case .ok = o { return true }; return false }
    #expect(isOK(await LibraryDatabase.fetchVerified(f, staging: staging,
                                                     fetch: fetch(etag: "\"\(md5("novo"))\""))))
    #expect(!isOK(await LibraryDatabase.fetchVerified(f, staging: staging, fetch: fetch(etag: nil))))
    #expect(!isOK(await LibraryDatabase.fetchVerified(f, staging: staging,
                                                      fetch: fetch(etag: "\"\(md5("outro"))\""))))
    #expect(!isOK(await LibraryDatabase.fetchVerified(f, staging: staging,
                                                      fetch: fetch(etag: "\"\(md5("novo"))-2\""))))
    #expect(isOK(await LibraryDatabase.fetchVerified(f, staging: staging,
                                                     fetch: fetch(etag: md5("novo"), dropFirst: true))))
    #expect(await calls.n == 2)

    // ETag multipart: so aceita se o arquivo reproduz o hash (partes de 1 MiB)
    let big = Data((0..<(3 << 19)).map { UInt8($0 % 251) }) // 1,5 MiB = 2 partes
    let parts = [big.prefix(1 << 20), big.dropFirst(1 << 20)]
    var outer = Insecure.MD5()
    for p in parts { outer.update(data: Data(Insecure.MD5.hash(data: p))) }
    let multi = outer.finalize().map { String(format: "%02x", $0) }.joined() + "-2"
    func bigFetch(_ body: Data) -> FileFetch {
        { url in
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try body.write(to: tmp)
            return (tmp, HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                         headerFields: ["ETag": "\"\(multi)\""])!)
        }
    }
    var corrupt = big; corrupt[10] ^= 0xFF // mesmo tamanho, 1 byte trocado
    #expect(isOK(await LibraryDatabase.fetchVerified(f, staging: staging, fetch: bigFetch(big))))
    #expect(!isOK(await LibraryDatabase.fetchVerified(f, staging: staging, fetch: bigFetch(corrupt))))
}

/// Arquivo em disco com md5 diferente do Humble: fica se reproduz o ETag,
/// vai pra quarentena (e volta pra fila) se nao; sem ETag nao mexe.
@Test func quarantineKeepsOnlyETagVerifiedFiles() async throws {
    let (lib, _) = try await seeded()
    let root = try tempDir()
    defer { try? FileManager.default.removeItem(at: root) }
    _ = try await lib.downloadBooks(DownloadSettings(root: root.path, formats: ["pdf", "epub"]),
                                    fetch: fakeFetch(), refresh: { _ in })
    let pdf = root.appendingPathComponent("gobook.pdf"), epub = root.appendingPathComponent("gobook.epub")
    try Data("pdf novo".utf8).write(to: pdf)   // editora trocou: ETag confere
    try Data("lixo".utf8).write(to: epub)      // ETag nao confere
    let r = try await lib.quarantineUnverified(root: root.path) { url in
        url.path.hasSuffix(".pdf") ? "\"\(md5("pdf novo"))\"" : "\"\(md5("epub certo"))\""
    }
    #expect(r.verified == 1 && r.quarantined == [epub.path] && r.unchecked.isEmpty)
    #expect(FileManager.default.fileExists(atPath: pdf.path))
    #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent(".nao-verificados/gobook.epub").path))
    let linked = try await lib.db.read {
        try Int.fetchOne($0, sql: "SELECT count(*) FROM downloads WHERE format='epub' AND local_path IS NOT NULL")
    }
    #expect(linked == 0)
    // os dois md5 ficam guardados (Humble antigo + servidor), nas 2 copias
    let pdfIds = try await lib.db.read { try Int64.fetchAll($0, sql: "SELECT id FROM downloads WHERE format='pdf'") }
    for id in pdfIds {
        #expect(try await lib.knownMD5s(id) == [md5("gobook.pdf"), md5("pdf novo")])
    }
    // pasta (torrent) com a versao NOVA vincula pelo md5 do servidor
    try await lib.db.write { try $0.execute(sql: "UPDATE downloads SET local_path=NULL WHERE format='pdf'") }
    let torrent = try tempDir()
    defer { try? FileManager.default.removeItem(at: torrent) }
    try Data("pdf novo".utf8).write(to: torrent.appendingPathComponent("x.pdf"))
    #expect(try await lib.linkLocalFiles(in: torrent) == 2)
    try Data("pdf novo".utf8).write(to: pdf)
    try await lib.db.write { try $0.execute(sql: "UPDATE downloads SET local_path=? WHERE format='pdf'", arguments: [pdf.path]) }
    // sem ETag (rede): nao mexe
    try Data("lixo".utf8).write(to: pdf)
    let r2 = try await lib.quarantineUnverified(root: root.path) { _ in nil }
    #expect(r2.unchecked == [pdf.path] && r2.quarantined.isEmpty)
    // strict: sem ETag tambem nao fica
    let r3 = try await lib.quarantineUnverified(root: root.path, strict: true) { _ in nil }
    #expect(r3.quarantined == [pdf.path] && !FileManager.default.fileExists(atPath: pdf.path))
}

/// Filtros da janela: programa nunca entra; limite por formato tira o
/// arquivo grande e diz por que; sem limite, entra.
@Test func downloadFiltersSkipProgramsAndOversize() async throws {
    func f(_ name: String, _ fmt: String, _ size: Int64) -> PlannedFile {
        PlannedFile(downloadId: 1, gamekey: "k", title: "T", format: fmt,
                    url: "https://cdn.humble.com/\(name)?t=1", md5: nil, sizeBytes: size, localPath: nil)
    }
    let s = DownloadSettings(formats: ["pdf", "installer", "zip"], maxMB: ["zip": 100])
    #expect(s.skipReason(f("BeamNG.exe", "installer", 21_000_000_000))?.contains(".exe") == true)
    #expect(s.skipReason(f("game.DMG", "zip", 10))?.contains(".dmg") == true)
    #expect(s.skipReason(f("codigo.zip", "zip", 150_000_000))?.contains("100 MB") == true)
    #expect(s.skipReason(f("codigo.zip", "zip", 90_000_000)) == nil)
    #expect(s.skipReason(f("livro.pdf", "pdf", 900_000_000)) == nil) // pdf sem limite

    let (lib, _) = try await seeded()
    let limited = DownloadSettings(formats: ["pdf", "epub"], maxMB: ["epub": 0]) // 0 = sem limite
    #expect(try await lib.downloadPlan(limited).skipped.isEmpty)
    let tiny = DownloadSettings(formats: ["pdf", "epub"], maxMB: ["pdf": 1])
    try await lib.db.write { try $0.execute(sql: "UPDATE downloads SET size_bytes = 5000000 WHERE format='pdf'") }
    let r = try await lib.downloadPlan(tiny)
    #expect(r.files.allSatisfy { $0.format == "epub" } && r.skipped.count == 2)
}

private actor Counter {
    var n = 0
    func next() -> Int { n += 1; return n }
}

/// Arquivo reorganizado DURANTE o download: a copia do outro bundle e
/// ligada ao caminho atual, nao ao que valia no inicio.
@Test func copyLinksToCurrentPathWhenMovedDuringDownload() async throws {
    let (lib, _) = try await seeded()
    let root = try tempDir()
    defer { try? FileManager.default.removeItem(at: root) }
    _ = try await lib.downloadBooks(DownloadSettings(root: root.path, formats: ["pdf"]),
                                    fetch: fakeFetch(), refresh: { _ in })
    let pdfIds = try await lib.db.read { try Int64.fetchAll($0, sql: "SELECT id FROM downloads WHERE format=? ORDER BY id", arguments: ["pdf"]) }
    let (owner, copy) = (pdfIds[0], pdfIds[1])
    // a copia volta a faltar; o dono continua em disco
    try await lib.db.write { try $0.execute(sql: "UPDATE downloads SET local_path=NULL WHERE id=?", arguments: [copy]) }
    let moved = root.appendingPathComponent("Movido/gobook.pdf").path
    let base = fakeFetch()
    let fetch: FileFetch = { url in
        // "organizar" no meio: o dono muda de lugar (disco + banco)
        let old = try await lib.db.read { try String.fetchOne($0, sql: "SELECT local_path FROM downloads WHERE id=?", arguments: [owner]) }
        if let old, FileManager.default.fileExists(atPath: old) {
            try FileManager.default.createDirectory(atPath: root.appendingPathComponent("Movido").path,
                                                    withIntermediateDirectories: true)
            try FileManager.default.moveItem(atPath: old, toPath: moved)
            try await lib.db.write { try $0.execute(sql: "UPDATE downloads SET local_path=? WHERE id=?", arguments: [moved, owner]) }
        }
        return try await base(url)
    }
    _ = try await lib.downloadBooks(DownloadSettings(root: root.path, formats: ["pdf", "epub"]),
                                    fetch: fetch, refresh: { _ in })
    let linked = try await lib.db.read { try String.fetchOne($0, sql: "SELECT local_path FROM downloads WHERE id=?", arguments: [copy]) }
    #expect(FileManager.default.fileExists(atPath: moved), "o arquivo foi movido no meio do download")
    #expect(linked == moved)
}

/// Subprodutos sem machine_name no mesmo pedido nao se sobrescrevem.
@Test func importWithoutMachineNameKeepsBothItems() async throws {
    let lib = try LibraryDatabase()
    let order: [String: Any] = [
        "gamekey": "g2", "product": ["human_name": "Bundle"],
        "subproducts": [["human_name": "Book One"], ["human_name": "Book Two"]]]
    try await lib.importOrders([order], source: "test")
    let names = try await lib.db.read { try String.fetchAll($0, sql: "SELECT remote_name FROM items ORDER BY 1") }
    #expect(names == ["Book One", "Book Two"])
}

/// Dois arquivos com o mesmo nome de formato no mesmo subproduto nao se
/// sobrescrevem.
@Test func importKeepsSameNamedDownloads() async throws {
    let lib = try LibraryDatabase()
    let order: [String: Any] = [
        "gamekey": "g3", "product": ["human_name": "Bundle"],
        "subproducts": [["machine_name": "sup", "human_name": "Supplement",
                         "downloads": [["platform": "ebook", "download_struct": [
                             ["name": "Download", "md5": "a", "url": ["web": "https://x/1"]],
                             ["name": "Download", "md5": "b", "url": ["web": "https://x/2"]]]]]]]]
    try await lib.importOrders([order], source: "test")
    let md5s = try await lib.db.read { try String.fetchAll($0, sql: "SELECT md5 FROM downloads ORDER BY md5") }
    #expect(md5s == ["a", "b"])
}

/// Exportar e reimportar na MESMA biblioteca nao duplica compras nem livros
/// (antes: chave da compra virava loja|bundle|data e o item ganhava outro
/// machine_name pelo titulo da obra).
@Test func csvRoundTripDoesNotDuplicate() async throws {
    let lib = try LibraryDatabase()
    let order: [String: Any] = [
        "gamekey": "g9", "product": ["human_name": "Bundle by Packt"], "created": "2024-05-01T10:00:00",
        "subproducts": [["machine_name": "pycook_3e", "human_name": "Python Cookbook, 3E",
                         "downloads": [["platform": "ebook", "download_struct": [["name": "PDF", "md5": "m"]]]]]]]
    try await lib.importOrders([order], source: "test")
    let id = try #require(try await lib.db.read { try Int64.fetchOne($0, sql: "SELECT id FROM items") })
    var d = EditionDraft(); d.title = "Python Cookbook"; d.isbn13 = "9781449340377"
    try await lib.apply(d, to: try #require(try await lib.db.read { try Item.fetchOne($0, key: id) }))
    let csv = try await lib.exportCSV()
    _ = try await lib.importCSV(Data(csv.utf8))
    let (items, purchases) = try await lib.db.read { d in
        (try Int.fetchOne(d, sql: "SELECT count(*) FROM items")!, try Int.fetchOne(d, sql: "SELECT count(*) FROM purchases")!)
    }
    #expect(items == 1)
    #expect(purchases == 1)
}

/// Renovar o pedido falhou (HTTP 500, sem sessao): vira falha daquele
/// pedido, o resto baixa — antes o erro parava o download inteiro.
@Test func refreshFailureDoesNotAbortDownloads() async throws {
    let (lib, _) = try await seeded(urlExp: 1000) // vencido → tenta renovar
    let root = try tempDir()
    defer { try? FileManager.default.removeItem(at: root) }
    struct Boom: Error {}
    let r = try await lib.downloadBooks(DownloadSettings(root: root.path, formats: ["pdf"]),
                                        fetch: fakeFetch(), refresh: { _ in throw Boom() })
    #expect(r.downloaded == 1)
    let r2 = try await lib.downloadBooks(DownloadSettings(root: root.path, formats: ["epub"]),
                                         fetch: fakeFetch(), refresh: { _ in throw DownloadError.noSession })
    #expect(r2.downloaded == 1)
    #expect(r2.failures.contains { $0.contains("sessão") })
}

/// Link que nao e https (CSV com file:///…) nao e buscado.
@Test func downloadRefusesNonHTTPSLinks() async throws {
    let (lib, _) = try await seeded()
    try await lib.db.write { try $0.execute(sql: "UPDATE downloads SET url = 'file:///etc/hosts', md5 = NULL") }
    let root = try tempDir()
    defer { try? FileManager.default.removeItem(at: root) }
    let calls = Log2()
    let r = try await lib.downloadBooks(DownloadSettings(root: root.path, formats: ["pdf"]),
                                        fetch: fakeFetch(calls), refresh: { _ in })
    #expect(r.downloaded == 0 && calls.all.isEmpty)
    #expect(r.failures.allSatisfy { $0.contains("https") })
}
