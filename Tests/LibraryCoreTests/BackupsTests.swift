import Foundation
import Testing
import GRDB
@testable import LibraryCore

/// PrefStore.shared e global: estes testes mudam BackupPrefs e nao podem
/// correr em paralelo uns com os outros (nem com dailyBackupOncePerDay…).
@Suite(.serialized)
struct BackupPolicySuite {

/// Copias: lista todo tipo, apaga a escolhida com -wal/-shm, nunca apaga
/// fora da pasta de copias (a biblioteca em uso fica fora dela); tipos sem
/// rotacao propria ficam nas keepSafety mais recentes.
@Test func backupsListDeleteAndPrune() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("hbs-bk-\(UUID().uuidString)")
    let dir = root.appendingPathComponent("backups")
    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }
    func make(_ name: String, age: TimeInterval) throws -> URL {
        let u = dir.appendingPathComponent(name)
        try Data("x".utf8).write(to: u)
        try fm.setAttributes([.modificationDate: Date().addingTimeInterval(-age)], ofItemAtPath: u.path)
        return u
    }
    let daily = try make("library-2026-10-12.sqlite", age: 100)
    try Data().write(to: URL(fileURLWithPath: daily.path + "-wal"))
    for i in 0..<5 { _ = try make("pre-migracao-2026101\(i).sqlite", age: Double(1000 + i)) }

    let all = Backups.list(in: dir)
    #expect(all.count == 6 && all.first?.kind == "Diária")
    #expect(all.filter { $0.kind == "Antes de atualizar o banco" }.count == 5)
    #expect(BackupFile.kind(of: "completa-2026-10-01.sqlite") == "Completa (com capas)")
    #expect(BackupFile.kind(of: "pre-capas-2026.sqlite") == "Antes de consertar capas")

    try Backups.delete(daily, in: dir)
    #expect(!fm.fileExists(atPath: daily.path) && !fm.fileExists(atPath: daily.path + "-wal"))

    let live = root.appendingPathComponent("library.sqlite")
    try Data("db".utf8).write(to: live)
    #expect(throws: (any Error).self) { try Backups.delete(live, in: dir) }
    #expect(throws: (any Error).self) {
        try Backups.delete(dir.appendingPathComponent("../library.sqlite"), in: dir)
    }
    #expect(fm.fileExists(atPath: live.path))

    Backups.pruneUnrotated(in: dir, keep: 3)
    let left = Backups.list(in: dir).map(\.url.lastPathComponent)
    #expect(left == ["pre-migracao-20261010.sqlite", "pre-migracao-20261011.sqlite", "pre-migracao-20261012.sqlite"])
}

private func backupDay(_ year: Int, _ month: Int, _ day: Int) -> Date {
    var c = DateComponents()
    c.year = year; c.month = month; c.day = day
    c.timeZone = TimeZone(secondsFromGMT: 0)
    return Calendar(identifier: .gregorian).date(from: c)!
}

/// Completa no 1o dia; diaria leve no 2o (sem capas + pref); 3o sem mudanca
/// nao cria; apos fullEveryDays nova completa; restaurar leve mantem capas.
@Test func backupFullThenLightSkipRotateAndRestoreCovers() async throws {
    PrefStore.shared.set(BackupPrefs.fullEveryDaysKey, 3)
    PrefStore.shared.set(BackupPrefs.keepFullKey, 2)
    PrefStore.shared.set(BackupPrefs.keepDailyKey, 3)
    PrefStore.shared.set(BackupPrefs.keepSafetyKey, 2)
    defer {
        PrefStore.shared.set(BackupPrefs.fullEveryDaysKey, 7)
        PrefStore.shared.set(BackupPrefs.keepFullKey, 2)
        PrefStore.shared.set(BackupPrefs.keepDailyKey, 14)
        PrefStore.shared.set(BackupPrefs.keepSafetyKey, 3)
    }

    let fm = FileManager.default
    let dir = fm.temporaryDirectory.appendingPathComponent("hbs-pol-\(UUID().uuidString)", isDirectory: true)
    defer { try? fm.removeItem(at: dir) }
    let lib = try LibraryDatabase()
    let store = try await lib.upsertStore(name: "humble")
    let pid = try await lib.upsertPurchase(Purchase(storeId: store, remoteKey: "k", title: "B"))
    let itemId = try await lib.upsertItem(Item(purchaseId: pid, remoteName: "Livro", machineName: "livro"))
    let coverBlob = Data("capa-bytes-de-teste".utf8)
    try await lib.db.write { d in
        try d.execute(sql: "INSERT INTO cover_blobs(key,url,data) VALUES(?,?,?)",
                      arguments: ["ck", "https://c/1", coverBlob])
    }

    let d0 = backupDay(2026, 1, 1)
    let full = try #require(try await lib.dailyBackup(dir: dir, now: d0))
    #expect(full.lastPathComponent == "completa-2026-01-01.sqlite")
    #expect(try await lib.dailyBackup(dir: dir, now: d0) == nil)

    let d1 = backupDay(2026, 1, 2)
    let light = try #require(try await lib.dailyBackup(dir: dir, now: d1))
    #expect(light.lastPathComponent == "library-2026-01-02.sqlite")
    let lightQ = try DatabaseQueue(path: light.path)
    defer { try? lightQ.close() }
    let coverCount = try await lightQ.read { try Int.fetchOne($0, sql: "SELECT count(*) FROM cover_blobs") }
    #expect(coverCount == 0)
    let omitted = try await lightQ.read {
        try String.fetchOne($0, sql: "SELECT value FROM app_prefs WHERE key=?",
                            arguments: [BackupPrefs.coversOmittedKey])
    }
    #expect(omitted == "true")

    let d2 = backupDay(2026, 1, 3)
    #expect(try await lib.dailyBackup(dir: dir, now: d2) == nil)

    let d3 = backupDay(2026, 1, 4) // 3 dias apos completa → nova completa
    let full2 = try #require(try await lib.dailyBackup(dir: dir, now: d3))
    #expect(full2.lastPathComponent == "completa-2026-01-04.sqlite")

    // rotacao: keepFull=2, keepDaily=3, keepSafety=2; pre-capas entra
    for i in 0..<5 {
        let u = dir.appendingPathComponent("pre-capas-2026010\(i).sqlite")
        try Data("x\(i)".utf8).write(to: u)
        try fm.setAttributes([.modificationDate: Date().addingTimeInterval(-Double(100 - i))],
                             ofItemAtPath: u.path)
    }
    for i in 0..<5 {
        try Data("d\(i)".utf8).write(to: dir.appendingPathComponent("library-2025-0\(i+1)-01.sqlite"))
    }
    LibraryDatabase.rotateBackups(in: dir, protect: full2.lastPathComponent)
    let names = try fm.contentsOfDirectory(atPath: dir.path).sorted()
    #expect(names.filter { $0.hasPrefix("completa-") }.count == 2)
    #expect(names.filter { $0.hasPrefix("pre-capas-") }.count == 2)
    #expect(names.contains("library-2026-01-02.sqlite"))
    // 1a de cada mes nos ultimos 6 (library-2025-01..05 + jan/2026)
    #expect(names.contains("library-2025-01-01.sqlite"))

    // restaurar diaria leve: catalogo da copia + capas de coversFrom
    try await lib.db.write { d in
        try d.execute(sql: "UPDATE items SET remote_name='NOVO' WHERE id=?", arguments: [itemId])
        try d.execute(sql: "DELETE FROM cover_blobs")
        try d.execute(sql: "INSERT INTO cover_blobs(key,url,data) VALUES(?,?,?)",
                      arguments: ["ck2", "https://c/2", Data("outra".utf8)])
    }
    // volta o catalogo + capas da completa original
    try await lib.restore(from: light, coversFrom: [full])
    let name = try await lib.db.read {
        try String.fetchOne($0, sql: "SELECT remote_name FROM items WHERE id=?", arguments: [itemId])
    }
    #expect(name == "Livro") // da diaria leve, nao "NOVO"
    let covers = try await lib.db.read {
        try String.fetchAll($0, sql: "SELECT key FROM cover_blobs ORDER BY key")
    }
    #expect(covers == ["ck"]) // da completa em coversFrom
    let stillOmitted = try await lib.pref(BackupPrefs.coversOmittedKey, as: Bool.self)
    #expect(stillOmitted == nil)
}

/// Dia 0 completa; dias 1..6 diarias leves (catalogo muda); sem .tmp.
@Test func dailyBackupOncePerDay() async throws {
    PrefStore.shared.set(BackupPrefs.fullEveryDaysKey, 7)
    PrefStore.shared.set(BackupPrefs.keepFullKey, 2)
    PrefStore.shared.set(BackupPrefs.keepDailyKey, 7)
    PrefStore.shared.set(BackupPrefs.keepSafetyKey, 3)
    defer {
        PrefStore.shared.set(BackupPrefs.fullEveryDaysKey, 7)
        PrefStore.shared.set(BackupPrefs.keepFullKey, 2)
        PrefStore.shared.set(BackupPrefs.keepDailyKey, 14)
        PrefStore.shared.set(BackupPrefs.keepSafetyKey, 3)
    }
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("hbs-bk-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let lib = try LibraryDatabase()
    let store = try await lib.upsertStore(name: "humble")
    let pid = try await lib.upsertPurchase(Purchase(storeId: store, remoteKey: "k", title: "B"))
    for day in 0..<7 {
        _ = try await lib.upsertItem(Item(purchaseId: pid, remoteName: "L\(day)", machineName: "l\(day)"))
        let when = Date(timeIntervalSince1970: 1_790_000_000 + Double(day) * 86400)
        #expect(try await lib.dailyBackup(dir: dir, now: when) != nil)
        #expect(try await lib.dailyBackup(dir: dir, now: when) == nil)
    }
    let files = try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted()
    #expect(files.filter { $0.hasPrefix("completa-") }.count == 1)
    #expect(files.filter { $0.hasPrefix("library-") }.count == 6)
    #expect(!files.contains { $0.hasPrefix(".tmp-") })
}

/// Red team 16/10: DETACH dentro da transacao falhava e "cov" ficava
/// anexado — a 2a fonte (completa) e a 2a restauracao da sessao voltavam
/// sem capas, com a tela dizendo "restaurada".
@Test func restoreLightTwiceAndFromSecondSourceKeepsCovers() async throws {
    let fm = FileManager.default
    let dir = fm.temporaryDirectory.appendingPathComponent("hbs-rt2-\(UUID().uuidString)", isDirectory: true)
    defer { try? fm.removeItem(at: dir) }
    let lib = try LibraryDatabase()
    let store = try await lib.upsertStore(name: "humble")
    let pid = try await lib.upsertPurchase(Purchase(storeId: store, remoteKey: "k", title: "B"))
    _ = try await lib.upsertItem(Item(purchaseId: pid, remoteName: "Livro", machineName: "livro"))
    try await lib.db.write { d in
        try d.execute(sql: "INSERT INTO cover_blobs(key,url,data) VALUES('ck','u',?)",
                      arguments: [Data("capa".utf8)])
    }
    _ = try #require(try await lib.dailyBackup(dir: dir, now: backupDay(2026, 2, 1))) // completa
    try await lib.db.write { try $0.execute(sql: "UPDATE items SET remote_name='L2'") }
    let light = try #require(try await lib.dailyBackup(dir: dir, now: backupDay(2026, 2, 2)))
    // 1a fonte sem capas (estado atual sem capas): a completa da pasta repoe
    let emptyUndo = dir.appendingPathComponent("antes-de-restaurar-vazio.sqlite")
    try await lib.db.write { try $0.execute(sql: "DELETE FROM cover_blobs") }
    try await lib.snapshot(to: emptyUndo)
    func covers() async throws -> Int {
        try await lib.db.read { try Int.fetchOne($0, sql: "SELECT count(*) FROM cover_blobs") ?? 0 }
    }
    try await lib.restore(from: light, coversFrom: [emptyUndo])
    #expect(try await covers() == 1)
    // 2a restauracao na mesma conexao
    try await lib.restore(from: light, coversFrom: [emptyUndo])
    #expect(try await covers() == 1)
    let attached = try await lib.db.read {
        try String.fetchAll($0, sql: "SELECT name FROM pragma_database_list")
    }
    #expect(!attached.contains("cov"))
}

/// Completa "no futuro" nao trava as novas; completa sem capas nao apaga
/// completas antigas; .tmp orfao com mais de 1 h some.
@Test func futureFullAndCoverlessFullKeepOldFulls() throws {
    let fm = FileManager.default
    let dir = fm.temporaryDirectory.appendingPathComponent("hbs-fut-\(UUID().uuidString)", isDirectory: true)
    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: dir) }
    try Data("x".utf8).write(to: dir.appendingPathComponent("completa-2099-01-01.sqlite"))
    #expect(LibraryDatabase.needsFullBackup(in: dir, day: "2026-03-01"))
    for d in ["2026-01-01", "2026-01-08", "2026-01-15"] {
        try Data(d.utf8).write(to: dir.appendingPathComponent("completa-\(d).sqlite"))
    }
    let tmp = dir.appendingPathComponent(".tmp-velho.sqlite")
    try Data("t".utf8).write(to: tmp)
    try fm.setAttributes([.modificationDate: Date().addingTimeInterval(-7200)], ofItemAtPath: tmp.path)
    LibraryDatabase.rotateBackups(in: dir, protect: "completa-2026-01-15.sqlite", keepAllFull: true)
    let names = try fm.contentsOfDirectory(atPath: dir.path)
    #expect(names.filter { $0.hasPrefix("completa-") }.count == 4)
    #expect(!names.contains(".tmp-velho.sqlite"))
}

/// Pasta temporaria com copias falsas de tamanho e idade controlados.
private func sizedDir(_ files: [(String, Int, TimeInterval)]) throws -> URL {
    let fm = FileManager.default
    let dir = fm.temporaryDirectory.appendingPathComponent("hbs-lim-\(UUID().uuidString)", isDirectory: true)
    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
    for (name, bytes, age) in files {
        let u = dir.appendingPathComponent(name)
        try Data(count: bytes).write(to: u)
        try fm.setAttributes([.modificationDate: Date().addingTimeInterval(-age)], ofItemAtPath: u.path)
    }
    return dir
}

private func names(in dir: URL) -> Set<String> {
    Set(Backups.list(in: dir).map(\.url.lastPathComponent))
}

@Test func limitBelowRemovesNothing() throws {
    let dir = try sizedDir([("completa-a.sqlite", 100, 300), ("library-a.sqlite", 100, 200),
                            ("pre-capas-a.sqlite", 100, 100)])
    defer { try? FileManager.default.removeItem(at: dir) }
    let r = Backups.enforceLimit(in: dir, maxBytes: 300, minFull: 1)
    #expect(r == .init(totalBefore: 300, totalAfter: 300, removed: [], overLimit: false))
    #expect(names(in: dir).count == 3)
}

/// Ordem: seguranca antiga (de qualquer tipo, mais antiga primeiro), depois
/// diaria antiga, depois completa alem do minimo; para assim que cabe.
@Test func limitRemovesSafetyThenDailyThenFull() throws {
    let dir = try sizedDir([
        ("antes-instalacao-a.sqlite", 100, 950),
        ("pre-migracao-1.sqlite", 100, 900),
        ("pre-capas-1.sqlite", 100, 850), // unica do tipo: fica
        ("pre-migracao-2.sqlite", 100, 800),
        ("library-2026-01-01.sqlite", 100, 700),
        ("library-2026-01-02.sqlite", 100, 600),
        ("completa-2026-01-01.sqlite", 100, 500),
        ("completa-2026-01-02.sqlite", 100, 400),
        ("antes-instalacao-b.sqlite", 100, 100),
    ])
    defer { try? FileManager.default.removeItem(at: dir) }
    let r = Backups.enforceLimit(in: dir, maxBytes: 650, minFull: 1)
    #expect(r.removed == ["antes-instalacao-a.sqlite", "pre-migracao-1.sqlite", "library-2026-01-01.sqlite"])
    #expect(r.totalBefore == 900 && r.totalAfter == 600 && !r.overLimit)

    // red team 17/10: o protegido sozinho ja passa do limite → NADA sai
    // (antes apagava todo o resto, todo dia, sem nunca caber)
    let r2 = Backups.enforceLimit(in: dir, maxBytes: 0, minFull: 1)
    #expect(r2.removed.isEmpty)
    #expect(r2.overLimit && r2.totalAfter == 600)
    #expect(names(in: dir).count == 6)
}

@Test func limitKeepsNewestFullsAndReportsOver() throws {
    let files = [("completa-a.sqlite", 1000, 300.0), ("completa-b.sqlite", 1000, 200), ("completa-c.sqlite", 1000, 100)]
    // a mais nova sozinha (1000) passa de 500: nada sai, so o aviso
    let dir = try sizedDir(files)
    defer { try? FileManager.default.removeItem(at: dir) }
    let r = Backups.enforceLimit(in: dir, maxBytes: 500, minFull: 1)
    #expect(r.removed.isEmpty && r.overLimit && r.totalAfter == 3000)
    #expect(names(in: dir).count == 3)
    // cabe apagando: sai da mais antiga ate caber, a mais nova fica
    let r1 = Backups.enforceLimit(in: dir, maxBytes: 1500, minFull: 1)
    #expect(r1.removed == ["completa-a.sqlite", "completa-b.sqlite"] && !r1.overLimit)
    #expect(names(in: dir) == ["completa-c.sqlite"])

    let dir2 = try sizedDir(files)
    defer { try? FileManager.default.removeItem(at: dir2) }
    let r2 = Backups.enforceLimit(in: dir2, maxBytes: 2000, minFull: 2)
    #expect(r2.removed == ["completa-a.sqlite"] && !r2.overLimit)
}

/// Ficam: diaria mais nova, as 2 antes-de-restaurar mais novas e o snapshot
/// de enriquecimento em andamento (que nem conta no total).
@Test func limitNeverRemovesNewestDailyRestoreOrEnrichRun() throws {
    let dir = try sizedDir([
        ("library-2026-01-01.sqlite", 10, 300), ("library-2026-01-02.sqlite", 10, 100),
        ("antes-de-restaurar-0.sqlite", 10, 400), ("antes-de-restaurar-1.sqlite", 10, 300),
        ("antes-de-restaurar-2.sqlite", 10, 100),
        ("pre-enrich-run-x.sqlite", 1000, 500), ("completa-1.sqlite", 10, 50),
    ])
    defer { try? FileManager.default.removeItem(at: dir) }
    #expect(!Backups.enforceLimit(in: dir, maxBytes: 100, minFull: 1).overLimit) // 60 sem o snapshot
    let r = Backups.enforceLimit(in: dir, maxBytes: 40, minFull: 1)
    #expect(r.totalBefore == 60)
    #expect(Set(r.removed) == ["library-2026-01-01.sqlite", "antes-de-restaurar-0.sqlite"])
    #expect(!r.overLimit)
    #expect(names(in: dir) == ["library-2026-01-02.sqlite", "antes-de-restaurar-1.sqlite",
                               "antes-de-restaurar-2.sqlite", "pre-enrich-run-x.sqlite", "completa-1.sqlite"])
}

/// Completa mais nova sem capas: a mais nova COM capas fica junto.
@Test func limitKeepsNewestFullWithCovers() throws {
    let dir = try sizedDir([("completa-3-sem-capas.sqlite", 0, 100)])
    defer { try? FileManager.default.removeItem(at: dir) }
    for (name, age) in [("completa-1.sqlite", 500.0), ("completa-2.sqlite", 300)] {
        let u = dir.appendingPathComponent(name)
        let q = try DatabaseQueue(path: u.path)
        try q.write { d in
            try d.execute(sql: "CREATE TABLE cover_blobs(key TEXT)")
            try d.execute(sql: "INSERT INTO cover_blobs VALUES('ck')")
        }
        try q.close()
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-age)], ofItemAtPath: u.path)
    }
    #expect(Backups.hasCovers(dir.appendingPathComponent("completa-2.sqlite")))
    #expect(!Backups.hasCovers(dir.appendingPathComponent("completa-3-sem-capas.sqlite")))
    // limite = so o que fica (a sem capas, 0 bytes, + a mais nova com capas)
    let keep = Int64((try FileManager.default.attributesOfItem(
        atPath: dir.appendingPathComponent("completa-2.sqlite").path)[.size] as? Int) ?? 0)
    let r = Backups.enforceLimit(in: dir, maxBytes: keep, minFull: 1)
    #expect(r.removed == ["completa-1.sqlite"] && !r.overLimit)
    #expect(names(in: dir) == ["completa-2.sqlite", "completa-3-sem-capas.sqlite"])
}

/// Completa sem capas e so uma diaria antiga (inteira) com capas: a diaria
/// com capas fica, mesmo nao sendo completa.
@Test func limitKeepsNewestCopyWithCoversOfAnyKind() throws {
    let dir = try sizedDir([("completa-2026-01-09.sqlite", 0, 50), ("library-2026-01-10.sqlite", 0, 10)])
    defer { try? FileManager.default.removeItem(at: dir) }
    let old = dir.appendingPathComponent("library-2026-01-01.sqlite")
    let q = try DatabaseQueue(path: old.path)
    try q.write { d in
        try d.execute(sql: "CREATE TABLE cover_blobs(key TEXT)")
        try d.execute(sql: "INSERT INTO cover_blobs VALUES('ck')")
    }
    try q.close()
    try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-500)], ofItemAtPath: old.path)
    let r = Backups.enforceLimit(in: dir, maxBytes: 1, minFull: 1)
    #expect(r.removed.isEmpty && r.overLimit)
    #expect(names(in: dir).contains("library-2026-01-01.sqlite"))
}

/// rotateBackups aplica o limite das prefs (arquivos esparsos: 1,2 GB sem ocupar disco).
@Test func rotateBackupsAppliesSizeLimit() throws {
    PrefStore.shared.set(BackupPrefs.maxGBKey, 2)
    PrefStore.shared.set(BackupPrefs.minFullKey, 1)
    defer {
        PrefStore.shared.set(BackupPrefs.maxGBKey, 3)
        PrefStore.shared.set(BackupPrefs.minFullKey, 1)
    }
    let dir = try sizedDir([("completa-2026-01-01.sqlite", 0, 200), ("completa-2026-01-08.sqlite", 0, 100)])
    defer { try? FileManager.default.removeItem(at: dir) }
    for (name, age) in [("completa-2026-01-01.sqlite", 200.0), ("completa-2026-01-08.sqlite", 100)] {
        let u = dir.appendingPathComponent(name)
        let fh = try FileHandle(forWritingTo: u)
        try fh.truncate(atOffset: 1_200_000_000)
        try fh.close()
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-age)], ofItemAtPath: u.path)
    }
    #expect(Backups.usage(in: dir).overLimit)
    LibraryDatabase.rotateBackups(in: dir)
    #expect(names(in: dir) == ["completa-2026-01-08.sqlite"])
    #expect(!Backups.usage(in: dir).overLimit)
}

} // BackupPolicySuite
