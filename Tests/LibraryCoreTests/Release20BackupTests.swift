import Foundation
import Testing
import GRDB
@testable import LibraryCore

/// Mexe em PrefStore.shared (global): serializado.
@Suite(.serialized)
struct Release20BackupSuite {

private func day(_ year: Int, _ month: Int, _ day: Int) -> Date {
    var c = DateComponents()
    c.year = year; c.month = month; c.day = day
    c.timeZone = TimeZone(secondsFromGMT: 0)
    return Calendar(identifier: .gregorian).date(from: c)!
}

/// Arquivo esparso: tamanho grande sem ocupar disco.
private func sparse(_ u: URL, bytes: UInt64, age: TimeInterval) throws {
    try Data().write(to: u)
    let fh = try FileHandle(forWritingTo: u)
    try fh.truncate(atOffset: bytes)
    try fh.close()
    try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-age)], ofItemAtPath: u.path)
}

private func tempDir(_ tag: String) throws -> URL {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("hbs-r20-\(tag)-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

private func library() async throws -> LibraryDatabase {
    let lib = try LibraryDatabase()
    let store = try await lib.upsertStore(name: "humble")
    let pid = try await lib.upsertPurchase(Purchase(storeId: store, remoteKey: "k", title: "B"))
    _ = try await lib.upsertItem(Item(purchaseId: pid, remoteName: "Livro", machineName: "livro"))
    return lib
}

/// n=1: rotateBackups devolve o que o limite apagou.
@Test func rotateBackupsReturnsLimitRemovals() throws {
    let dir = try tempDir("rot")
    defer { try? FileManager.default.removeItem(at: dir) }
    // acima de qualquer maxGB que outro teste deixe (ate 3 GB)
    try sparse(dir.appendingPathComponent("library-2025-01-01.sqlite"), bytes: 3_500_000_000, age: 200)
    try sparse(dir.appendingPathComponent("library-2025-01-02.sqlite"), bytes: 10, age: 100)
    let r = LibraryDatabase.rotateBackups(in: dir)
    #expect(r.removed == ["library-2025-01-01.sqlite"])
    #expect(!r.overLimit)
}

/// n=1: a copia do dia que apagou pelo limite deixa o resumo no banco
/// (o agente nao tem tela; o app avisa na abertura).
@Test func dailyBackupRecordsLimitRemovals() async throws {
    let dir = try tempDir("daily")
    defer { try? FileManager.default.removeItem(at: dir) }
    try sparse(dir.appendingPathComponent("library-2025-01-01.sqlite"), bytes: 3_500_000_000, age: 200)
    try sparse(dir.appendingPathComponent("library-2025-01-02.sqlite"), bytes: 10, age: 100)
    let lib = try await library()
    #expect(try await lib.pref(BackupPrefs.lastLimitRemovedKey, as: String.self) == nil)
    _ = try #require(try await lib.dailyBackup(dir: dir, now: day(2026, 3, 1)))
    let msg = try await lib.pref(BackupPrefs.lastLimitRemovedKey, as: String.self)
    #expect(msg?.hasPrefix("1 cópia(s) antiga(s), ") == true)
    #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("library-2025-01-01.sqlite").path))
}

/// n=2: restaurar volta as opcoes, menos a politica de copias (que decide
/// o que a rotacao apaga) — fica a atual.
@Test func restoreKeepsCurrentBackupPolicy() async throws {
    let dir = try tempDir("pol")
    defer { try? FileManager.default.removeItem(at: dir) }
    let lib = try await library()
    try await lib.setPref(BackupPrefs.maxGBKey, 3)
    try await lib.setPref(BackupPrefs.lastOverWarnDayKey, "2026-01-01")
    try await lib.setPref("appTheme", "velho")
    let copy = dir.appendingPathComponent("copia.sqlite")
    try await lib.snapshot(to: copy)
    try await lib.setPref(BackupPrefs.maxGBKey, 20)
    try await lib.setPref(BackupPrefs.keepDailyKey, 60)
    try await lib.setPref(BackupPrefs.lastOverWarnDayKey, nil as String?)
    try await lib.setPref("appTheme", "novo")

    try await lib.restore(from: copy)
    #expect(try await lib.pref(BackupPrefs.maxGBKey, as: Int.self) == 20)
    #expect(try await lib.pref(BackupPrefs.keepDailyKey, as: Int.self) == 60)
    #expect(try await lib.pref(BackupPrefs.lastOverWarnDayKey, as: String.self) == nil)
    #expect(try await lib.pref("appTheme", as: String.self) == "velho")
    #expect(try await lib.pref(BackupPrefs.coversOmittedKey, as: Bool.self) == nil)
}

/// Volta automatica (restauracao que falhou): o undo tem a politica do
/// usuario; keepCurrentPolicy=false nao a troca pela da copia que falhou.
@Test func rollbackRestoreKeepsUndoPolicy() async throws {
    let dir = try tempDir("rb")
    defer { try? FileManager.default.removeItem(at: dir) }
    let lib = try await library()
    try await lib.setPref(BackupPrefs.maxGBKey, 20)
    let undo = dir.appendingPathComponent("antes-de-restaurar-x.sqlite")
    try await lib.snapshot(to: undo)
    // estado "meio restaurado": banco ja com a politica da copia antiga
    try await lib.setPref(BackupPrefs.maxGBKey, 3)
    try await lib.restore(from: undo, keepCurrentPolicy: false)
    #expect(try await lib.pref(BackupPrefs.maxGBKey, as: Int.self) == 20)
}

/// Biblioteca que sumiu com o app aberto: a copia de catalogo recusa (o
/// ATTACH criaria um banco vazio no lugar dela) e nao deixa arquivo.
@Test func catalogCopyRefusesMissingSource() throws {
    let dir = try tempDir("miss")
    defer { try? FileManager.default.removeItem(at: dir) }
    let src = dir.appendingPathComponent("sumiu.sqlite")
    let out = dir.appendingPathComponent("cat.sqlite")
    #expect(throws: (any Error).self) { try LibraryDatabase.catalogCopy(ofPath: src.path, to: out) }
    #expect(!FileManager.default.fileExists(atPath: src.path))
    #expect(!FileManager.default.fileExists(atPath: out.path))
}

/// n=3: restaurar diaria leve junta capas de TODAS as fontes — depois de
/// restaurar uma completa, o undo nao tem as capas que a completa da pasta tem.
@Test func restoreLightMergesCoversFromEverySource() async throws {
    let dir = try tempDir("cov")
    defer { try? FileManager.default.removeItem(at: dir) }
    let lib = try await library()
    try await lib.db.write { d in
        try d.execute(sql: "INSERT INTO cover_blobs(key,url,data) VALUES('b','u',?)", arguments: [Data("b".utf8)])
    }
    let full = try #require(try await lib.dailyBackup(dir: dir, now: day(2026, 3, 1)))
    #expect(full.lastPathComponent.hasPrefix("completa-"))
    try await lib.db.write { try $0.execute(sql: "UPDATE items SET remote_name='L2'") }
    let light = try #require(try await lib.dailyBackup(dir: dir, now: day(2026, 3, 2)))
    #expect(light.lastPathComponent.hasPrefix("library-"))
    try await lib.db.write { d in
        try d.execute(sql: "DELETE FROM cover_blobs")
        try d.execute(sql: "INSERT INTO cover_blobs(key,url,data) VALUES('a','u',?)", arguments: [Data("a".utf8)])
    }
    let undoA = dir.appendingPathComponent("antes-de-restaurar-A.sqlite")
    try await lib.snapshot(to: undoA)

    try await lib.restore(from: light, coversFrom: [undoA])
    let keys = try await lib.db.read { try String.fetchAll($0, sql: "SELECT key FROM cover_blobs ORDER BY key") }
    #expect(keys == ["a", "b"])
}

} // Release20BackupSuite

// PrefStore.shared global: na mesma suite serializada das outras politicas
extension BackupPolicySuite {

/// n=15: "manter pelo menos N completas" nunca promete mais que keepFull.
@Test func minFullNeverExceedsKeepFull() {
    PrefStore.shared.set(BackupPrefs.keepFullKey, 2)
    PrefStore.shared.set(BackupPrefs.minFullKey, 5)
    defer {
        PrefStore.shared.set(BackupPrefs.keepFullKey, 2)
        PrefStore.shared.set(BackupPrefs.minFullKey, 1)
    }
    #expect(BackupPrefs.minFull == 2)
    PrefStore.shared.set(BackupPrefs.keepFullKey, 6)
    #expect(BackupPrefs.minFull == 5)
}

} // BackupPolicySuite
