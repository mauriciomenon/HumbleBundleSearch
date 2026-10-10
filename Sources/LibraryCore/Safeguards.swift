import Foundation
import GRDB

/// Salvaguardas do banco do usuario: copias diarias e o guarda que
/// desfaz um enriquecimento que piorou dados.
///
/// Historico: em 2026-10-08 um enrich em massa apagou 96 ISBNs e so foi
/// notado depois; em 2026-10-09 cada mudanca foi protegida a mao (ensaio
/// numa copia + comparacao antes/depois). Isto e essa comparacao, feita
/// pelo proprio app em toda execucao.
extension LibraryDatabase {

    /// Copia consistente do banco inteiro (API de backup do SQLite —
    /// funciona com o app e o agente lendo/escrevendo ao mesmo tempo).
    public func snapshot(to url: URL) throws {
        try Self.standaloneCopy(of: db, to: url)
    }

    /// Copia consistente num ARQUIVO UNICO: a copia herda o modo WAL do
    /// original e ficava com -wal/-shm soltos (e nao abria so-leitura).
    /// Usada pela copia diaria, pelo guarda e pela copia pre-migracao.
    nonisolated static func standaloneCopy(of src: DatabaseQueue, to url: URL) throws {
        let fm = FileManager.default
        for side in ["", "-wal", "-shm"] { try? fm.removeItem(atPath: url.path + side) }
        try fm.createDirectory(at: url.deletingLastPathComponent(),
                               withIntermediateDirectories: true)
        let dst = try DatabaseQueue(path: url.path)
        try src.backup(to: dst)
        try dst.writeWithoutTransaction { try $0.execute(sql: "PRAGMA journal_mode = DELETE") }
        try dst.close()
        for side in ["-wal", "-shm"] { try? fm.removeItem(atPath: url.path + side) }
        // a copia tem o historico de compras inteiro — mesma perm do banco
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    /// Volta o banco ao conteudo de `url` (copia por cima, mesma API).
    public func restore(from url: URL) throws {
        let src = try DatabaseQueue(path: url.path)
        defer { try? src.close() }
        try src.backup(to: db)
    }

    /// O que piorou desde o snapshot. Enriquecer so deve ACRESCENTAR:
    /// qualquer contagem > 0 aqui e dado bom perdido ou trocado.
    public struct Damage: Sendable {
        public var isbnChanged = 0, isbnLost = 0, authorLost = 0
        public var descriptionLost = 0, editionLost = 0, itemsGone = 0
        public var examples: [String] = []
        public var isClean: Bool {
            isbnChanged + isbnLost + authorLost + descriptionLost
                + editionLost + itemsGone == 0
        }
        public var summary: String {
            [("ISBN trocado", isbnChanged), ("ISBN perdido", isbnLost),
             ("autor perdido", authorLost), ("sinopse perdida", descriptionLost),
             ("edição perdida", editionLost), ("itens sumidos", itemsGone)]
                .filter { $0.1 > 0 }.map { "\($0.1) \($0.0)" }
                .joined(separator: ", ")
        }
    }

    public func damage(since snapshotURL: URL) throws -> Damage {
        try db.writeWithoutTransaction { d in
            try d.execute(sql: "ATTACH DATABASE ? AS snap", arguments: [snapshotURL.path])
            defer { try? d.execute(sql: "DETACH DATABASE snap") }
            func n(_ sql: String) throws -> Int { try Int.fetchOne(d, sql: sql) ?? 0 }
            var r = Damage()
            r.isbnChanged = try n("""
                SELECT count(*) FROM snap.items ia
                JOIN snap.editions ea ON ea.id = ia.edition_id
                JOIN main.items ib ON ib.id = ia.id
                JOIN main.editions eb ON eb.id = ib.edition_id
                WHERE COALESCE(ea.isbn13,'') <> '' AND COALESCE(eb.isbn13,'') <> ''
                  AND eb.isbn13 <> ea.isbn13
                """)
            r.isbnLost = try n("""
                SELECT count(*) FROM snap.items ia
                JOIN snap.editions ea ON ea.id = ia.edition_id
                JOIN main.items ib ON ib.id = ia.id
                LEFT JOIN main.editions eb ON eb.id = ib.edition_id
                WHERE COALESCE(ea.isbn13, ea.isbn10, '') <> ''
                  AND COALESCE(eb.isbn13, eb.isbn10, '') = ''
                """)
            // por item: a obra pode ter sido trocada por outra (merge)
            r.authorLost = try n("""
                SELECT count(*) FROM snap.items ia
                JOIN snap.editions ea ON ea.id = ia.edition_id
                JOIN main.items ib ON ib.id = ia.id
                LEFT JOIN main.editions eb ON eb.id = ib.edition_id
                WHERE EXISTS (SELECT 1 FROM snap.work_authors x WHERE x.work_id = ea.work_id)
                  AND NOT EXISTS (SELECT 1 FROM main.work_authors y WHERE y.work_id = eb.work_id)
                """)
            r.descriptionLost = try n("""
                SELECT count(*) FROM snap.items ia
                JOIN snap.editions ea ON ea.id = ia.edition_id
                JOIN snap.works wa ON wa.id = ea.work_id
                JOIN main.items ib ON ib.id = ia.id
                LEFT JOIN main.editions eb ON eb.id = ib.edition_id
                LEFT JOIN main.works wb ON wb.id = eb.work_id
                WHERE COALESCE(wa.description,'') <> ''
                  AND COALESCE(wb.description,'') = ''
                """)
            r.editionLost = try n("""
                SELECT count(*) FROM snap.items ia JOIN main.items ib ON ib.id = ia.id
                WHERE ia.edition_id IS NOT NULL AND ib.edition_id IS NULL
                """)
            r.itemsGone = try n("""
                SELECT count(*) FROM snap.items ia
                WHERE NOT EXISTS (SELECT 1 FROM main.items ib WHERE ib.id = ia.id)
                """)
            if !r.isClean {
                r.examples = try String.fetchAll(d, sql: """
                    SELECT ia.remote_name FROM snap.items ia
                    JOIN snap.editions ea ON ea.id = ia.edition_id
                    JOIN main.items ib ON ib.id = ia.id
                    LEFT JOIN main.editions eb ON eb.id = ib.edition_id
                    WHERE (COALESCE(ea.isbn13, ea.isbn10, '') <> ''
                           AND COALESCE(eb.isbn13, eb.isbn10, '') <> COALESCE(ea.isbn13, ea.isbn10, ''))
                       OR ib.edition_id IS NULL
                    LIMIT 5
                    """)
            }
            return r
        }
    }

    /// Executa `work` (um enriquecimento) com rede de seguranca: snapshot
    /// antes; se ao final algo bom foi perdido/trocado, o banco volta ao
    /// snapshot inteiro e o retorno diz o que aconteceu. Nunca piora.
    public func guarded<T: Sendable>(
        snapshotDir: URL,
        _ work: @Sendable () async throws -> T
    ) async throws -> (result: T?, damage: Damage) {
        let snap = snapshotDir.appendingPathComponent("pre-enrich.sqlite")
        try snapshot(to: snap)
        defer {
            for side in ["", "-wal", "-shm"] {
                try? FileManager.default.removeItem(atPath: snap.path + side)
            }
        }
        let out = try await work()
        let dmg = try damage(since: snap)
        guard dmg.isClean else {
            try restore(from: snap)
            Log.write("guard", "enriquecimento DESFEITO — \(dmg.summary); ex.: "
                      + dmg.examples.joined(separator: " | "))
            return (nil, dmg)
        }
        return (out, dmg)
    }

    /// Copia diaria em `dir` (library-AAAA-MM-DD.sqlite), uma por dia,
    /// guardando as `keep` mais recentes. Re-chamar no mesmo dia nao faz
    /// nada. Retorna a copia criada (nil se a do dia ja existia).
    @discardableResult
    public func dailyBackup(dir: URL, keep: Int = 7, now: Date = Date()) throws -> URL? {
        let day = now.formatted(.iso8601.year().month().day())
        let url = dir.appendingPathComponent("library-\(day).sqlite")
        guard !FileManager.default.fileExists(atPath: url.path) else { return nil }
        try snapshot(to: url)
        let olds = ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [])
            .filter { $0.hasPrefix("library-") && $0.hasSuffix(".sqlite") }
            .sorted()
        for old in olds.dropLast(keep) {
            try? FileManager.default.removeItem(at: dir.appendingPathComponent(old))
        }
        Log.write("backup", "copia diaria: \(url.lastPathComponent)")
        return url
    }

    /// Copias antigas `library.sqlite.bak-<ts>` (ao lado do banco) vao pra
    /// pasta backups/ — todas as copias num lugar so. Mover, nunca apagar.
    nonisolated static func adoptLegacyBackups(dbPath: String, into dir: URL) {
        let fm = FileManager.default
        let home = URL(fileURLWithPath: dbPath).deletingLastPathComponent()
        let base = URL(fileURLWithPath: dbPath).lastPathComponent + ".bak-"
        let olds = ((try? fm.contentsOfDirectory(atPath: home.path)) ?? [])
            .filter { $0.hasPrefix(base) }
        guard !olds.isEmpty else { return }
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            for name in olds {
                let ts = String(name.dropFirst(base.count))
                try fm.moveItem(at: home.appendingPathComponent(name),
                                to: dir.appendingPathComponent("pre-migracao-\(ts).sqlite"))
            }
            Log.write("db", "\(olds.count) copia(s) .bak movidas para backups/")
        } catch {
            // copia continua onde estava — nada se perde
            Log.write("db", "falha ao mover copias .bak: \(error)")
        }
    }

    /// Pasta das copias, ao lado do banco.
    public static func backupDir(for dbPath: String) -> URL {
        URL(fileURLWithPath: dbPath).deletingLastPathComponent()
            .appendingPathComponent("backups", isDirectory: true)
    }
}
