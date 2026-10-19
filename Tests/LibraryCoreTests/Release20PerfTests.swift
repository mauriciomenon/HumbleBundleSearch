import Foundation
import Testing
import GRDB
@testable import LibraryCore

private func tempDir(_ tag: String) throws -> URL {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("hbs-r20-\(tag)-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

/// Banco em ARQUIVO (a copia de catalogo anexa a origem pelo caminho):
/// item com edicao/ISBN, capa, download com md5 e FTS montado.
private func fileLibrary(in dir: URL) async throws -> (LibraryDatabase, Int64) {
    let lib = try LibraryDatabase(path: dir.appendingPathComponent("library.sqlite").path)
    let s = try await lib.upsertStore(name: "humble")
    let p = try await lib.upsertPurchase(Purchase(storeId: s, remoteKey: "k", title: "B"))
    var it = Item(purchaseId: p, remoteName: "Learning Go", machineName: "lg")
    it.id = try await lib.upsertItem(it)
    var d = EditionDraft(); d.title = "Learning Go"; d.isbn13 = "9781492077213"; d.source = "openlibrary"
    try await lib.apply(d, to: it)
    _ = try await lib.upsertDownload(Download(itemId: it.id!, format: "EPUB", sizeBytes: 10,
                                              md5: "0123456789abcdef0123456789abcdef"))
    try await lib.db.write { d in
        try d.execute(sql: "INSERT INTO cover_blobs(key,url,data) VALUES('ck','u',?)", arguments: [Data("capa".utf8)])
    }
    try await lib.rebuildFTS()
    return (lib, it.id!)
}

// sincronos: dentro de teste async o q.read resolveria para a versao async
private func count(_ q: DatabaseQueue, _ table: String) throws -> Int {
    try q.read { try Int.fetchOne($0, sql: "SELECT count(*) FROM \"\(table)\"") ?? 0 }
}

private func strings(_ q: DatabaseQueue, _ sql: String, _ args: StatementArguments = []) throws -> [String] {
    try q.read { try String.fetchAll($0, sql: sql, arguments: args) }
}

/// A diaria leve so pula o dia sem mudanca se a copia de catalogo der o
/// MESMO arquivo byte a byte: duas copias do mesmo banco = mesmo sha256
/// (o caminho reserva com VACUUM nao entra aqui).
@Test func catalogCopyIsByteStable() async throws {
    let dir = try tempDir("hash")
    defer { try? FileManager.default.removeItem(at: dir) }
    let (lib, _) = try await fileLibrary(in: dir)
    let src = try #require(lib.path)
    let a = dir.appendingPathComponent("a.sqlite"), b = dir.appendingPathComponent("b.sqlite")
    try LibraryDatabase.catalogCopy(ofPath: src, to: a)
    try LibraryDatabase.catalogCopy(ofPath: src, to: b)
    #expect(try LibraryDatabase.sha256(of: a) == LibraryDatabase.sha256(of: b))
    #expect(!Backups.hasCovers(a))
}

/// n=22: copia sem capas = catalogo identico (contagens, md5s, FTS,
/// triggers, indices, migracoes), cover_blobs vazia, marca gravada; e a
/// restauracao dela com coversFrom devolve itens E capas.
@Test func catalogCopyOmitsCoversAndRestores() async throws {
    let dir = try tempDir("cat")
    defer { try? FileManager.default.removeItem(at: dir) }
    let (lib, itemId) = try await fileLibrary(in: dir)
    let copy = dir.appendingPathComponent("catalogo.sqlite")
    try LibraryDatabase.catalogCopy(ofPath: try #require(lib.path), to: copy)

    var cfg = Configuration(); cfg.readonly = true
    let c = try DatabaseQueue(path: copy.path, configuration: cfg)
    let tables = try strings(lib.db, """
        SELECT name FROM sqlite_master WHERE type='table' AND name NOT LIKE 'books_fts_%' AND name NOT LIKE 'sqlite_%'
        """)
    #expect(tables.contains("download_md5s") && tables.contains("books_fts"))
    for t in tables where t != "cover_blobs" && t != "app_prefs" {
        #expect(try count(c, t) == (try count(lib.db, t)), "\(t)")
    }
    #expect(try count(lib.db, "download_md5s") == 1)
    #expect(try count(lib.db, "cover_blobs") == 1)
    #expect(try count(c, "cover_blobs") == 0)
    #expect(try strings(c, "PRAGMA integrity_check") == ["ok"])
    let md5s = """
        SELECT download_id||'|'||md5||'|'||source||'|'||COALESCE(size_bytes,'')||'|'||COALESCE(first_seen,'')
        FROM download_md5s ORDER BY 1
        """
    #expect(try strings(c, md5s) == (try strings(lib.db, md5s)))
    #expect(try strings(c, "SELECT rowid FROM books_fts WHERE books_fts MATCH 'learning'") == ["\(itemId)"])
    let objects = "SELECT type||':'||name FROM sqlite_master WHERE type IN ('trigger','index','view') ORDER BY 1"
    let srcObjects = try strings(lib.db, objects)
    #expect(try strings(c, objects) == srcObjects)
    #expect(srcObjects.contains("trigger:downloads_md5_ins"))
    #expect(try await c.read { try Schema.migrator.hasCompletedMigrations($0) })
    #expect(try strings(c, "SELECT value FROM app_prefs WHERE key=?", [BackupPrefs.coversOmittedKey]) == ["true"])
    try c.close()

    // estado com capas (o antes-de-restaurar do app), depois o banco muda
    let full = dir.appendingPathComponent("antes-de-restaurar-x.sqlite")
    try await lib.snapshot(to: full)
    try await lib.db.write { d in
        try d.execute(sql: "UPDATE items SET remote_name='NOVO'")
        try d.execute(sql: "DELETE FROM cover_blobs")
    }
    try await lib.restore(from: copy, coversFrom: [full])
    #expect(try strings(lib.db, "SELECT remote_name FROM items") == ["Learning Go"])
    #expect(try strings(lib.db, "SELECT key FROM cover_blobs") == ["ck"])
    #expect(try await lib.pref(BackupPrefs.coversOmittedKey, as: Bool.self) == nil)
}

/// n=22: o guarda com a copia sem capas ainda mede e desfaz o dano.
@Test func guardWithCatalogCopyRevertsLostISBN() async throws {
    let dir = try tempDir("grd")
    defer { try? FileManager.default.removeItem(at: dir) }
    let (lib, itemId) = try await fileLibrary(in: dir)
    let snaps = dir.appendingPathComponent("backups")
    let (_, damage) = try await lib.guarded(snapshotDir: snaps, scopeItems: [itemId]) {
        try await lib.db.write { try $0.execute(sql: "UPDATE editions SET isbn13=NULL") }
    }
    #expect(!damage.isClean && damage.isbnLost == 1)
    #expect(try await lib.editionInfo(itemId: itemId)?.isbn13 == "9781492077213")
    let left = try FileManager.default.contentsOfDirectory(atPath: snaps.path)
    #expect(!left.contains { $0.hasPrefix("pre-enrich-") })
}

extension BackupPolicySuite {

/// n=23: diaria em banco de arquivo (conexao propria, fora do ator): a
/// leve sai sem capas e com os mesmos itens, o dia sem mudanca nao grava
/// (hash da copia de catalogo e estavel) e uma leitura concorrente nao
/// falha nem trava. NAO prova que a leitura termina ANTES da copia (o
/// backup do SQLite nao tem gancho para segurar no meio); isso foi medido
/// numa copia do banco real (guarda 0,1 s, diaria leve 0,1 s).
@Test func fileDailyBackupLightIsCatalogOnly() async throws {
    let dir = try tempDir("day")
    defer { try? FileManager.default.removeItem(at: dir) }
    let (lib, _) = try await fileLibrary(in: dir)
    let bk = dir.appendingPathComponent("backups")
    func at(_ day: Int) -> Date { Date(timeIntervalSince1970: 1_790_000_000 + Double(day) * 86400) }

    async let made = Task.detached { try lib.dailyBackup(dir: bk, now: at(0)) }.value
    _ = try await lib.stats()
    let full = try #require(try await made)
    #expect(full.lastPathComponent.hasPrefix("completa-"))

    try await lib.db.write { try $0.execute(sql: "UPDATE items SET remote_name='L2'") }
    let light = try #require(try lib.dailyBackup(dir: bk, now: at(1)))
    #expect(light.lastPathComponent.hasPrefix("library-"))
    let q = try DatabaseQueue(path: light.path)
    #expect(try count(q, "cover_blobs") == 0)
    #expect(try count(q, "items") == (try count(lib.db, "items")))
    #expect(try strings(q, "SELECT remote_name FROM items") == ["L2"])
    try q.close()
    #expect(try lib.dailyBackup(dir: bk, now: at(2)) == nil)
    #expect(!(try FileManager.default.contentsOfDirectory(atPath: bk.path)).contains { $0.hasPrefix(".tmp-") })
}

} // BackupPolicySuite
