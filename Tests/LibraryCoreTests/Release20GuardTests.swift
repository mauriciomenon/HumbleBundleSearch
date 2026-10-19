import Foundation
import Testing
import GRDB
@testable import LibraryCore

private func tempDir() throws -> URL {
    let u = FileManager.default.temporaryDirectory
        .appendingPathComponent("hbs-r20-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
    return u
}

// MARK: - n=24 nunca rebaixar edicao com ISBN

/// Biblioteca com "Learning Go" ligado a uma edicao com ISBN (de `title`).
private func linkedLearningGo(title: String, isbn13: String) async throws -> (LibraryDatabase, Item, Int64) {
    let lib = try LibraryDatabase()
    let s = try await lib.upsertStore(name: "humble")
    let p = try await lib.upsertPurchase(Purchase(storeId: s, remoteKey: "k", title: "B"))
    var it = Item(purchaseId: p, remoteName: "Learning Go", machineName: "lg")
    it.id = try await lib.upsertItem(it)
    var d = EditionDraft(); d.title = title; d.isbn13 = isbn13; d.source = "openlibrary"
    try await lib.apply(d, to: it)
    let eid = try #require(try await lib.editionInfo(itemId: it.id!)?.id)
    return (lib, it, eid)
}

/// Resultado sem ISBN (Google sem cota). pubDate diferente da edicao
/// gravada: sem ele o editionId reaproveitaria a mesma edicao e o teste
/// passaria mesmo sem a trava.
private func enrichWithoutISBN(_ lib: LibraryDatabase, _ itemId: Int64) async throws {
    _ = try await lib.enrichItemCore(itemId, fetch: { _, _ in
        var x = EditionDraft(); x.title = "Learning Go"; x.pubDate = "2024"
        x.description = "nova"; x.source = "google_books"; return x
    }, isbnFetch: { _ in nil }, olFetch: { _ in nil }, pubFetch: { _ in PublisherMeta.Result() })
}

private func workDescription(_ lib: LibraryDatabase, edition: Int64) async throws -> String? {
    try await lib.db.read {
        try String.fetchOne($0, sql: """
            SELECT w.description FROM works w JOIN editions e ON e.work_id=w.id WHERE e.id=?
            """, arguments: [edition])
    }
}

/// Incidente dos 96 ISBNs: re-enrich com resultado sem ISBN do MESMO livro
/// mantem a edicao (e o ISBN); so a sinopse que faltava e preenchida.
@Test func reenrichNeverDowngradesEditionWithISBN() async throws {
    let (lib, it, eid) = try await linkedLearningGo(title: "Learning Go", isbn13: "9781492077213")
    try await enrichWithoutISBN(lib, it.id!)
    let info = try #require(try await lib.editionInfo(itemId: it.id!))
    #expect(info.id == eid)
    #expect(info.isbn13 == "9781492077213")
    #expect(try await workDescription(lib, edition: eid) == "nova")
}

/// Sinopse que ja existe nao e trocada pela do resultado sem ISBN.
@Test func reenrichKeepsExistingSynopsis() async throws {
    let (lib, it, eid) = try await linkedLearningGo(title: "Learning Go", isbn13: "9781492077213")
    try await lib.db.write { try $0.execute(sql: "UPDATE works SET description='velha'") }
    try await enrichWithoutISBN(lib, it.id!)
    #expect(try await lib.editionInfo(itemId: it.id!)?.id == eid)
    #expect(try await workDescription(lib, edition: eid) == "velha")
}

/// Controle: item ligado a OUTRO livro (Programming Rust) continua podendo
/// ser religado, mesmo que o resultado venha sem ISBN.
@Test func reenrichRelinksItemBoundToAnotherBook() async throws {
    let (lib, it, eid) = try await linkedLearningGo(title: "Programming Rust", isbn13: "9781718503106")
    try await enrichWithoutISBN(lib, it.id!)
    let info = try #require(try await lib.editionInfo(itemId: it.id!))
    #expect(info.id != eid)
    #expect(info.isbn13 == nil)
}

// MARK: - n=25 restaurar copia de esquema antigo

/// pre-migracao-* sem app_prefs/field_sources: restaura, migra ate a ultima
/// versao e os triggers de proveniencia voltam. v9: a v10 faz UPDATE em
/// editions antes de field_sources existir — so passa se o restore tirou os
/// triggers prov_* antes de migrar (a partir da v12 nenhuma migracao
/// anterior a v14 mexe em editions/works).
@Test(arguments: ["v9-file-moves", "v12-original-name"])
func restoreOldSchemaCopyMigratesAndKeepsProvenance(upTo version: String) async throws {
    let dir = try tempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let old = dir.appendingPathComponent("pre-migracao-1.sqlite")
    let q = try DatabaseQueue(path: old.path)
    try Schema.migrator.migrate(q, upTo: version)
    try await q.write { d in
        #expect(try !d.tableExists("app_prefs") && !d.tableExists("field_sources"))
        try d.execute(sql: """
            INSERT INTO stores(id,name) VALUES(1,'humble');
            INSERT INTO purchases(id,store_id,remote_key,title) VALUES(1,1,'k','B');
            INSERT INTO works(id,title) VALUES(1,'W');
            INSERT INTO editions(id,work_id,kind) VALUES(1,1,'digital');
            INSERT INTO items(id,purchase_id,remote_name,machine_name,edition_id) VALUES(1,1,'W','w',1);
            """)
    }
    try q.close()

    let lib = try LibraryDatabase(path: dir.appendingPathComponent("lib.sqlite").path)
    let s = try await lib.upsertStore(name: "humble")
    let p = try await lib.upsertPurchase(Purchase(storeId: s, remoteKey: "k2", title: "Atual"))
    _ = try await lib.upsertItem(Item(purchaseId: p, remoteName: "Atual A", machineName: "a"))
    _ = try await lib.upsertItem(Item(purchaseId: p, remoteName: "Atual B", machineName: "b"))

    try await lib.restore(from: old)

    let (names, migrated, prefs, fs) = try await lib.db.read { d in
        (try String.fetchAll(d, sql: "SELECT remote_name FROM items"),
         try Schema.migrator.hasCompletedMigrations(d),
         try d.tableExists("app_prefs"), try d.tableExists("field_sources"))
    }
    #expect(names == ["W"])
    #expect(migrated)
    #expect(prefs && fs)
    try await lib.db.write { try $0.execute(sql: "UPDATE editions SET place='Sebastopol' WHERE id=1") }
    let tracked = try await lib.db.read {
        try Int.fetchOne($0, sql: """
            SELECT count(*) FROM field_sources WHERE subject='edition' AND subject_id=1 AND field='local'
            """)
    }
    #expect(tracked == 1)
}

// MARK: - n=26 conferencia do guarda que falha

/// Conferencia que nao roda (snapshot ilegivel): a copia de antes fica
/// como NAO-CONFERIDO, o erro sobe e o undo log sai da conexao.
@Test func guardKeepsSnapshotWhenCheckFails() async throws {
    let dir = try tempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let lib = try LibraryDatabase()
    let s = try await lib.upsertStore(name: "humble")
    let p = try await lib.upsertPurchase(Purchase(storeId: s, remoteKey: "k", title: "B"))
    var item = Item(purchaseId: p, remoteName: "Some Book", machineName: "m")
    item.id = try await lib.upsertItem(item)
    var d = EditionDraft(); d.title = "Some Book"; d.isbn13 = "9781593278557"
    try await lib.apply(d, to: item)

    let undoTriggers = """
        SELECT count(*) FROM temp.sqlite_master WHERE type='trigger' AND name LIKE 'undo\\_%' ESCAPE '\\'
        """
    await #expect(throws: (any Error).self) {
        _ = try await lib.guarded(snapshotDir: dir) {
            // o undo log estava ligado durante o trabalho (o 0 la embaixo nao e vacuo)
            #expect(try await lib.db.read { try Int.fetchOne($0, sql: undoTriggers) } ?? 0 > 0)
            let fm = FileManager.default
            for n in try fm.contentsOfDirectory(atPath: dir.path) where n.hasPrefix("pre-enrich-run-") {
                try Data(repeating: 0xFF, count: 4096).write(to: dir.appendingPathComponent(n))
            }
            return 1
        }
    }
    let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
    let kept = names.filter { $0.hasPrefix("pre-enrich-NAO-CONFERIDO-") }
    #expect(kept.count == 1)
    #expect(!names.contains { $0.hasPrefix("pre-enrich-run-") })
    #expect(kept.allSatisfy { BackupFile.kind(of: $0) == "Enriquecimento não conferido" })
    #expect(try await lib.db.read { try Int.fetchOne($0, sql: undoTriggers) } == 0)
}

// MARK: - n=30 recusa de copia corrompida

/// Copia que abre e conta itens, mas com um indice de OUTRA tabela
/// corrompido: so o integrity_check a recusa. A biblioteca nao muda.
@Test func restoreRefusesCorruptCopy() async throws {
    let dir = try tempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let lib = try LibraryDatabase(path: dir.appendingPathComponent("lib.sqlite").path)
    let s = try await lib.upsertStore(name: "humble")
    let p = try await lib.upsertPurchase(Purchase(storeId: s, remoteKey: "k", title: "B"))
    _ = try await lib.upsertItem(Item(purchaseId: p, remoteName: "Livro", machineName: "l"))
    let copy = dir.appendingPathComponent("copia.sqlite")
    try await lib.snapshot(to: copy)
    // biblioteca diferente da copia: restaurar por engano apareceria aqui
    try await lib.db.write { try $0.execute(sql: "UPDATE items SET remote_name='Atual'") }

    let q = try DatabaseQueue(path: copy.path)
    let (root, pageSize) = try await q.read { d in
        (try #require(try Int.fetchOne(d, sql: """
            SELECT rootpage FROM sqlite_master WHERE type='index' AND tbl_name NOT IN ('items')
              AND rootpage > 1 ORDER BY name LIMIT 1
            """)),
         try #require(try Int.fetchOne(d, sql: "PRAGMA page_size")))
    }
    try q.close()
    let fh = try FileHandle(forWritingTo: copy)
    try fh.seek(toOffset: UInt64((root - 1) * pageSize))
    try fh.write(contentsOf: Data(repeating: 0xFF, count: pageSize))
    try fh.close()

    // a copia ainda passa pela guarda de items > 0: quem recusa e a de integridade
    var ro = Configuration(); ro.readonly = true
    let check = try DatabaseQueue(path: copy.path, configuration: ro)
    #expect(try await check.read { try Int.fetchOne($0, sql: "SELECT count(*) FROM items") } == 1)
    try check.close()

    await #expect(throws: (any Error).self) { try await lib.restore(from: copy) }
    let names = try await lib.db.read { try String.fetchAll($0, sql: "SELECT remote_name FROM items") }
    #expect(names == ["Atual"])
}

// MARK: - n=28 / n=29 rotacao e limite (PrefStore global: suite serializada)

extension BackupPolicySuite {

/// Snapshot de rodada morta (kill -9) com mais de 2 dias vira NAO-CONFERIDO
/// "-orfa-" e entra na keepSafety; o recente (rodada em andamento) fica.
@Test func orphanEnrichSnapshotBecomesUnchecked() throws {
    PrefStore.shared.set(BackupPrefs.keepSafetyKey, 2)
    defer { PrefStore.shared.set(BackupPrefs.keepSafetyKey, 3) }
    let fm = FileManager.default
    let dir = try tempDir()
    defer { try? fm.removeItem(at: dir) }
    for (name, age) in [("pre-enrich-run-111-AAAAAAA.sqlite", 3 * 86_400.0),
                        ("pre-enrich-run-222-BBBBBBB.sqlite", 4 * 86_400),
                        ("pre-enrich-run-333-CCCCCCC.sqlite", 5 * 86_400),
                        ("pre-enrich-run-444-DDDDDDD.sqlite", 60)] {
        let u = dir.appendingPathComponent(name)
        try Data(count: 10).write(to: u)
        try fm.setAttributes([.modificationDate: Date().addingTimeInterval(-age)], ofItemAtPath: u.path)
    }
    LibraryDatabase.rotateBackups(in: dir)
    let names = try fm.contentsOfDirectory(atPath: dir.path)
    #expect(names.filter { $0.hasPrefix("pre-enrich-run-") } == ["pre-enrich-run-444-DDDDDDD.sqlite"])
    let orphans = names.filter { $0.hasPrefix("pre-enrich-NAO-CONFERIDO-") && $0.contains("-orfa-") }
    // o de 5 dias sai pela keepSafety=2
    #expect(Set(orphans.map { String($0.suffix(14)) }) == ["AAAAAAA.sqlite", "BBBBBBB.sqlite"])
    #expect(names.count == 3)
    #expect(orphans.allSatisfy { BackupFile.kind(of: $0) == "Enriquecimento não conferido" })
}

/// "Mais nova" no limite e pelo NOME (data no nome), nao pelo mtime —
/// Finder/Time Machine mudam o mtime de copia antiga.
@Test func limitPicksNewestByNameNotMtime() throws {
    let fm = FileManager.default
    func dirWith(_ files: [(String, Int, TimeInterval)]) throws -> URL {
        let dir = try tempDir()
        for (name, bytes, age) in files {
            let u = dir.appendingPathComponent(name)
            try Data(count: bytes).write(to: u)
            try fm.setAttributes([.modificationDate: Date().addingTimeInterval(-age)], ofItemAtPath: u.path)
        }
        return dir
    }
    func names(_ dir: URL) throws -> Set<String> { Set(try fm.contentsOfDirectory(atPath: dir.path)) }

    // completa antiga com mtime recente
    let full = try dirWith([("completa-2026-01-01.sqlite", 1000, 10), ("completa-2026-01-08.sqlite", 1000, 500)])
    defer { try? fm.removeItem(at: full) }
    let r = Backups.enforceLimit(in: full, maxBytes: 1500, minFull: 1)
    #expect(r.removed == ["completa-2026-01-01.sqlite"])
    #expect(try names(full) == ["completa-2026-01-08.sqlite"])

    // antes-de-restaurar (ficam 2): a mais antiga pelo nome sai, nao a de mtime mais velho
    let restore = try dirWith([("antes-de-restaurar-2026-01-01.sqlite", 100, 10),
                               ("antes-de-restaurar-2026-01-02.sqlite", 100, 300),
                               ("antes-de-restaurar-2026-01-03.sqlite", 100, 400)])
    defer { try? fm.removeItem(at: restore) }
    let r2 = Backups.enforceLimit(in: restore, maxBytes: 200, minFull: 1)
    #expect(r2.removed == ["antes-de-restaurar-2026-01-01.sqlite"])
}

} // BackupPolicySuite
