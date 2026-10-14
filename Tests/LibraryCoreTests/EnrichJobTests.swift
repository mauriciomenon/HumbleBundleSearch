import XCTest
import Testing
import GRDB
import PDFKit
import AppKit
@testable import LibraryCore

/// EnrichJob: o contrato do enrich persistente — execucao em job_runs que o
/// processo filho escreve e o app le, pid liveness pro Cancelar=kill,
/// e o flock que impede dois enriches ao mesmo tempo.
final class EnrichJobTests: XCTestCase {
    private var tmp: URL!

    override func setUp() {
        tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("enrichjob-\(UUID().uuidString)",
                                    isDirectory: true)
        try? FileManager.default.createDirectory(
            at: tmp, withIntermediateDirectories: true)
        EnrichJob.dirOverride = tmp
        // estado do job mora no banco (job_runs) — banco em memoria por teste
        SharedDatabase.attach(try! LibraryDatabase())
    }

    override func tearDown() {
        SharedDatabase.set(nil)
        EnrichJob.dirOverride = nil
        try? FileManager.default.removeItem(at: tmp)
    }

    /// Reserva das 09:30 pula se as 09:00 ja rodou; dia seguinte roda.
    func testClaimDailyOncePerDay() {
        let d1 = Date(timeIntervalSince1970: 1_791_000_000)
        XCTAssertTrue(EnrichJob.claimDaily(now: d1))
        XCTAssertFalse(EnrichJob.claimDaily(now: d1.addingTimeInterval(1800)))
        XCTAssertTrue(EnrichJob.claimDaily(now: d1.addingTimeInterval(86_400)))
    }

    /// O app le o que o "filho" escreveu — pid + fase preservados.
    func testStatusRoundTrip() {
        XCTAssertNil(EnrichJob.read())
        EnrichJob.update("Buscando metadados…")
        let st = EnrichJob.read()
        XCTAssertEqual(st?.pid, getpid())
        XCTAssertEqual(st?.phase, "Buscando metadados…")
        EnrichJob.clear()
        XCTAssertNil(EnrichJob.read())
    }

    /// O resumo de fim de job sobrevive a morte do processo — o app
    /// mostra no box quando o pid some.
    /// Execucao aberta de processo morto (crash/kill) fecha como
    /// "interrompido" — nao fica "rodando" pra sempre; a do proprio
    /// processo tambem fecha no clear.
    func testDeadRunClosedAsInterrupted() throws {
        let q = try XCTUnwrap(SharedDatabase.queue)
        try q.write { d in
            try d.execute(sql: """
                INSERT INTO job_runs(kind,pid,phase,started_at,updated_at)
                VALUES('enrich', 999999, 'x', datetime('now'), datetime('now'))
                """)
        }
        XCTAssertEqual(EnrichJob.read()?.pid, 999999)
        EnrichJob.clear()
        XCTAssertNil(EnrichJob.read())
        let outcome = try q.read { try String.fetchOne($0, sql: "SELECT outcome FROM job_runs") }
        XCTAssertEqual(outcome, "interrompido")
    }

    func testResultRoundTrip() {
        XCTAssertNil(EnrichJob.lastResult())
        EnrichJob.update("Iniciando…")
        EnrichJob.finish("12/30 com metadados · 4 capas")
        let r = EnrichJob.lastResult()
        XCTAssertEqual(r?.summary, "12/30 com metadados · 4 capas")
    }

    /// Cancelar=kill so mira um job real: pid vivo sem flock = pid
    /// reusado por outro processo (filho crashou) — nao conta como vivo.
    func testAlive() {
        XCTAssertFalse(EnrichJob.alive(getpid())) // vivo, mas sem lock
        let fd = EnrichJob.acquireLock()
        XCTAssertNotNil(fd)
        XCTAssertTrue(EnrichJob.alive(getpid()))
        XCTAssertFalse(EnrichJob.alive(0x3FFF_FFF0))
        close(fd!)
        XCTAssertFalse(EnrichJob.alive(getpid()))
    }

    /// O flock serializa enriches: segundo acquire falha enquanto o
    /// primeiro segura, e volta a funcionar depois do close.
    func testLockIsExclusive() {
        let fd = EnrichJob.acquireLock()
        XCTAssertNotNil(fd)
        XCTAssertNil(EnrichJob.acquireLock())
        close(fd!)
        let fd2 = EnrichJob.acquireLock()
        XCTAssertNotNil(fd2)
        close(fd2!)
    }
}

/// A fase nova do enrich: capa extraida do arquivo local vinculado
/// (EPUB/PDF) vira candidato "book" — commit por edicao, idempotente.
@Test func extractLocalCoversRegistersBookCover() async throws {
    let pdfURL = FileManager.default.temporaryDirectory
        .appendingPathComponent("hbs-test-\(UUID().uuidString).pdf")
    defer { try? FileManager.default.removeItem(at: pdfURL) }
    // pagina nao-vazia: PDFPage() em branco pode nao renderizar
    let img = NSImage(size: NSSize(width: 100, height: 100))
    img.lockFocus()
    NSColor.red.set()
    NSRect(x: 0, y: 0, width: 100, height: 100).fill()
    img.unlockFocus()
    let pdf = PDFDocument()
    pdf.insert(try #require(PDFPage(image: img)), at: 0)
    let wrote = pdf.write(to: pdfURL)
    try #require(wrote)

    let lib = try LibraryDatabase()
    let s = try await lib.upsertStore(name: "humble")
    let p = try await lib.upsertPurchase(
        Purchase(storeId: s, remoteKey: "a", title: "A"))
    var item = Item(purchaseId: p, remoteName: "Book", machineName: "x")
    item.id = try await lib.upsertItem(item)
    var d = EditionDraft(); d.title = "Book"
    try await lib.apply(d, to: item)
    _ = try await lib.upsertDownload(Download(
        itemId: try #require(item.id), format: "pdf",
        localPath: pdfURL.path))

    #expect(try await lib.extractLocalCovers() == 1)
    // candidato "book" ja existe — segunda passada nao re-renderiza
    #expect(try await lib.extractLocalCovers() == 0)
    let ed = try await lib.editionInfo(itemId: try #require(item.id))!
    #expect(ed.coverURL?.scheme == "book")
}
