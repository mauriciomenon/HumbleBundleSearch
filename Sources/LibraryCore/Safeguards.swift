import Foundation
import CryptoKit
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

    /// Copia so do catalogo (cover_blobs vazia + marca coversOmitted), como
    /// um dump: tabelas, dados e SO DEPOIS indices/triggers/views — nenhum
    /// trigger dispara durante a copia. Uma transacao: visao consistente da
    /// origem (WAL). Falhou = destino apagado e erro (o chamador cai na
    /// copia completa). Nao e bit a bit: so para guarda e diaria leve.
    // ponytail: trigger persistente novo copiado como SQL; se um dia tiver
    // efeito colateral fora da propria linha, rever esta ordem
    nonisolated static func catalogCopy(ofPath srcPath: String, to url: URL) throws {
        let fm = FileManager.default
        func clean() { for side in ["", "-wal", "-shm", "-journal"] { try? fm.removeItem(atPath: url.path + side) } }
        clean()
        // ATTACH criaria um banco vazio no lugar da biblioteca que sumiu
        guard fm.fileExists(atPath: srcPath) else { throw CocoaError(.fileNoSuchFile) }
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        // 0600 desde o inicio: a copia tem o historico de compras inteiro
        guard fm.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        do {
            var cfg = Configuration()
            cfg.foreignKeysEnabled = false
            cfg.busyMode = .timeout(5)
            let dst = try DatabaseQueue(path: url.path, configuration: cfg)
            defer { try? dst.close() }
            try dst.writeWithoutTransaction { d in
                try d.execute(sql: "ATTACH DATABASE ? AS src", arguments: [srcPath])
                defer {
                    do { try d.execute(sql: "DETACH DATABASE src") } catch {
                        Log.write("backup", "DETACH da copia de catalogo falhou: \(error)")
                    }
                }
                try d.inTransaction(.deferred) {
                    func q(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
                    let tables = try Row.fetchAll(d, sql: """
                        SELECT name, sql FROM src.sqlite_master
                        WHERE type='table' AND name NOT LIKE 'sqlite\\_%' ESCAPE '\\' ORDER BY rowid
                        """).map { (name: $0["name"] as String, sql: $0["sql"] as String) }
                    let virtuals = tables.filter { $0.sql.uppercased().hasPrefix("CREATE VIRTUAL TABLE") }.map(\.name)
                    // sombras (books_fts_data…) o CREATE VIRTUAL TABLE recria
                    let copied = tables.filter { t in !virtuals.contains { t.name.hasPrefix($0 + "_") } }
                    guard copied.contains(where: { $0.name == "items" }) else {
                        throw DatabaseError(message: "copia de catalogo: origem sem items")
                    }
                    for t in copied { try d.execute(sql: t.sql) }
                    for t in copied where t.name != "cover_blobs" {
                        let cols = try String.fetchAll(d, sql: "SELECT name FROM pragma_table_info(?, 'main')",
                                                       arguments: [t.name]).map(q)
                        // rowid tambem: books_fts (rowid = item) e tabelas sem PK inteira
                        let rowid = !t.sql.uppercased().contains("WITHOUT ROWID")
                        let list = ((rowid ? ["rowid"] : []) + cols).joined(separator: ", ")
                        try d.execute(sql: "INSERT INTO main.\(q(t.name))(\(list)) SELECT \(list) FROM src.\(q(t.name))")
                    }
                    if try d.tableExists("sqlite_sequence", in: "main"), try d.tableExists("sqlite_sequence", in: "src") {
                        try d.execute(sql: """
                            DELETE FROM main.sqlite_sequence;
                            INSERT INTO main.sqlite_sequence(name, seq) SELECT name, seq FROM src.sqlite_sequence;
                            """)
                    }
                    for r in try Row.fetchAll(d, sql: """
                        SELECT tbl_name, sql FROM src.sqlite_master
                        WHERE type IN ('index','trigger','view') AND sql IS NOT NULL ORDER BY rowid
                        """) {
                        let on: String = r["tbl_name"]
                        guard !virtuals.contains(where: { on.hasPrefix($0 + "_") }) else { continue }
                        try d.execute(sql: r["sql"])
                    }
                    // updated_at fixo: a diaria leve compara hash com a anterior
                    if try d.tableExists("app_prefs", in: "main") {
                        let json = String(decoding: try JSONEncoder().encode(true), as: UTF8.self)
                        try d.execute(sql: """
                            INSERT INTO main.app_prefs(key, value, updated_at) VALUES(?,?,?)
                            ON CONFLICT(key) DO UPDATE SET value=excluded.value, updated_at=excluded.updated_at
                            """, arguments: [BackupPrefs.coversOmittedKey, json, "1970-01-01"])
                    }
                    for t in copied where t.name != "cover_blobs" && t.name != "app_prefs" {
                        let a = try Int.fetchOne(d, sql: "SELECT count(*) FROM main.\(q(t.name))")
                        let b = try Int.fetchOne(d, sql: "SELECT count(*) FROM src.\(q(t.name))")
                        guard a == b else {
                            throw DatabaseError(message: "copia de catalogo: \(t.name) \(a ?? 0) != \(b ?? 0)")
                        }
                    }
                    return .commit
                }
            }
            let check = try dst.read { try String.fetchOne($0, sql: "PRAGMA integrity_check") }
            guard check == "ok" else { throw DatabaseError(message: "copia de catalogo: integrity_check \(check ?? "nil")") }
            try dst.writeWithoutTransaction { try $0.execute(sql: "PRAGMA journal_mode = DELETE") }
            try dst.close()
            for side in ["-wal", "-shm"] { try? fm.removeItem(atPath: url.path + side) }
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } catch {
            clean()
            throw error
        }
    }

    /// Volta o banco ao conteudo de `url` (copia por cima, mesma API).
    /// A copia pode ser de um esquema anterior (pre-migracao-*): migra de
    /// novo, senao triggers de proveniencia e consultas novas quebram.
    public enum RestoreError: LocalizedError {
        case emptyCopy(String)
        public var errorDescription: String? {
            switch self { case .emptyCopy(let n): return "A cópia \(n) está vazia ou não é uma biblioteca — nada restaurado." }
        }
    }

    /// `coversFrom`: fontes de capas quando a copia e diaria leve (sem
    /// cover_blobs) — tipicamente o "antes-de-restaurar" acabado de criar,
    /// depois a completa-* mais recente da pasta.
    /// keepCurrentPolicy=false: a volta automatica de uma restauracao que
    /// falhou — o banco ja tem a politica da copia; a do usuario esta no undo.
    public func restore(from url: URL, coversFrom: [URL] = [], keepCurrentPolicy: Bool = true) throws {
        // so leitura: arquivo que sumiu (a rotacao apagou depois de a tela
        // listar) falha aqui — leitura-escrita CRIAVA um banco vazio e o
        // copiava por cima da biblioteca
        var cfg = Configuration(); cfg.readonly = true
        let src = try DatabaseQueue(path: url.path, configuration: cfg)
        defer { try? src.close() }
        let items = try src.read { d in
            try d.tableExists("items") ? Int.fetchOne(d, sql: "SELECT count(*) FROM items") ?? 0 : 0
        }
        guard items > 0 else { throw RestoreError.emptyCopy(url.lastPathComponent) }
        // copia corrompida que ainda abre seria gravada por cima da
        // biblioteca: confere a integridade ANTES de sobrescrever
        // integrity_check (nao so quick_check): confere tambem os indices;
        // restaurar e raro, os segundos a mais valem
        let check = try src.read { try String.fetchOne($0, sql: "PRAGMA integrity_check") }
        guard check == "ok" else { throw RestoreError.emptyCopy(url.lastPathComponent + " (cópia corrompida)") }
        // copia de esquema antigo pode nao ter app_prefs/cover_blobs
        let coversOmitted = try src.read { d -> Bool in
            let raw = try d.tableExists("app_prefs")
                ? String.fetchOne(d, sql: "SELECT value FROM app_prefs WHERE key=?",
                                  arguments: [BackupPrefs.coversOmittedKey])
                : nil
            if let raw, (try? JSONDecoder().decode(Bool.self, from: Data(raw.utf8))) == true { return true }
            if let raw, raw == "true" || raw == "\"true\"" { return true }
            let n = try d.tableExists("cover_blobs")
                ? Int.fetchOne(d, sql: "SELECT count(*) FROM cover_blobs") ?? 0 : 0
            return n == 0
        }
        // politica de copias decide o que a rotacao apaga: fica a ATUAL, nao
        // a da copia (as outras opcoes voltam com ela)
        let policy = !keepCurrentPolicy ? nil : try db.read { d in
            try Row.fetchAll(d, sql: """
                SELECT key, value, updated_at FROM app_prefs WHERE key LIKE 'backup.%' AND key <> ?
                """, arguments: [BackupPrefs.coversOmittedKey])
        }
        // triggers temp de proveniencia gravam em main.field_sources: numa
        // copia de esquema antigo essa tabela nao existe e a migracao
        // falhava DEPOIS de a biblioteca ja ter sido sobrescrita
        try db.write { d in
            for t in try String.fetchAll(d, sql: """
                SELECT name FROM temp.sqlite_master WHERE type='trigger' AND name LIKE 'prov\\_%' ESCAPE '\\'
                """) { try d.execute(sql: "DROP TRIGGER temp.\"\(t)\"") }
        }
        // migracao que falha numa copia estranha nao pode deixar a conexao
        // sem os triggers: sem eles a edicao manual nao e registrada e o
        // refinamento passa a sobrescreve-la
        defer { try? db.write { try Self.installProvenanceTriggers($0) } }
        try src.backup(to: db)
        // capas e a marca so DEPOIS da migracao: numa copia de esquema antigo
        // (sem cover_blobs/app_prefs) falhavam com a biblioteca ja sobrescrita
        try Schema.migrator.migrate(db)
        if coversOmitted {
            var sources = coversFrom
            let dir = url.deletingLastPathComponent()
            let completas = ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [])
                .filter { $0.hasPrefix("completa-") && $0.hasSuffix(".sqlite") }.sorted()
            if let last = completas.last {
                sources.append(dir.appendingPathComponent(last))
            }
            var gotCovers = false
            for srcURL in sources where FileManager.default.fileExists(atPath: srcURL.path) {
                do {
                    // ATTACH/DETACH FORA de transacao: dentro de db.write o
                    // DETACH falhava ("cov is locked"), o try? escondia, "cov"
                    // ficava anexado e a fonte seguinte (e a proxima
                    // restauracao da sessao) voltava sem capas
                    let ok = try db.writeWithoutTransaction { d -> Bool in
                        try d.execute(sql: "ATTACH DATABASE ? AS cov", arguments: [srcURL.path])
                        defer {
                            do { try d.execute(sql: "DETACH DATABASE cov") } catch {
                                Log.write("backup", "DETACH de capas falhou: \(error)")
                            }
                        }
                        guard try Bool.fetchOne(d, sql: """
                            SELECT EXISTS(SELECT 1 FROM cov.sqlite_master
                                          WHERE type='table' AND name='cover_blobs')
                            """) == true else { return false }
                        let n = try Int.fetchOne(d, sql: "SELECT count(*) FROM cov.cover_blobs") ?? 0
                        guard n > 0 else { return false }
                        try d.execute(sql: """
                            INSERT OR IGNORE INTO main.cover_blobs(key, url, data, stored_at)
                            SELECT key, url, data, stored_at FROM cov.cover_blobs
                            WHERE key NOT IN (SELECT key FROM main.cover_blobs)
                            """)
                        return true
                    }
                    // todas as fontes: depois de restaurar uma completa, o
                    // undo nao tem as capas mais novas que a completa da pasta tem
                    if ok { gotCovers = true }
                } catch {
                    Log.write("backup", "capas de \(srcURL.lastPathComponent) nao reunidas: \(error)")
                }
            }
            if !gotCovers {
                Log.write("backup", "restauracao sem capas (nenhuma fonte tinha); voltam por Completar dados")
            }
        }
        try db.write { d in
            try d.execute(sql: "DELETE FROM app_prefs WHERE key=?",
                          arguments: [BackupPrefs.coversOmittedKey])
            guard let policy else { return }
            try d.execute(sql: "DELETE FROM app_prefs WHERE key LIKE 'backup.%'")
            for r in policy {
                try d.execute(sql: "INSERT INTO app_prefs(key, value, updated_at) VALUES(?,?,?)",
                              arguments: [r["key"] as String?, r["value"] as String?, r["updated_at"] as String?])
            }
        }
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

    /// Dano desde o snapshot. `onlyTouched`: so itens cujas linhas (item,
    /// edicao, obra, autores) ESTA conexao alterou, segundo o undo log —
    /// edicao/merge/exclusao feita pelo app em paralelo nao e dano do
    /// enriquecimento. Uma transacao: o outro processo nao escreve no meio.
    public func damage(since snapshotURL: URL, onlyTouched: Bool = false) throws -> Damage {
        try db.writeWithoutTransaction { d in
            try d.execute(sql: "ATTACH DATABASE ? AS snap", arguments: [snapshotURL.path])
            defer { try? d.execute(sql: "DETACH DATABASE snap") }
            var r = Damage()
            try d.inTransaction(.deferred) {
                r = try Self.damageQueries(d, onlyTouched: onlyTouched)
                return .commit
            }
            return r
        }
    }

    private static func damageQueries(_ d: Database, onlyTouched: Bool, scopeItems: Set<Int64>? = nil) throws -> Damage {
            if onlyTouched {
                try d.execute(sql: """
                    DROP TABLE IF EXISTS temp.touched_items;
                    CREATE TEMP TABLE touched_items AS
                    WITH ed AS (SELECT rid FROM temp.undo_log WHERE tbl='editions'),
                         wk AS (SELECT rid FROM temp.undo_log WHERE tbl='works'
                                UNION SELECT json_extract(old,'$.work_id') FROM temp.undo_log
                                      WHERE tbl='work_authors' AND old IS NOT NULL
                                UNION SELECT wa.work_id FROM main.work_authors wa
                                      WHERE wa.rowid IN (SELECT rid FROM temp.undo_log
                                                         WHERE tbl='work_authors'))
                    SELECT rid AS id FROM temp.undo_log WHERE tbl='items'
                    UNION SELECT i.id FROM snap.items i WHERE i.edition_id IN (SELECT rid FROM ed)
                    UNION SELECT i.id FROM main.items i WHERE i.edition_id IN (SELECT rid FROM ed)
                    UNION SELECT i.id FROM snap.items i JOIN snap.editions e ON e.id=i.edition_id
                          WHERE e.work_id IN (SELECT rid FROM wk)
                    UNION SELECT i.id FROM main.items i JOIN main.editions e ON e.id=i.edition_id
                          WHERE e.work_id IN (SELECT rid FROM wk);
                    """)
                if let scope = scopeItems {
                    // guarda do app (mesma conexao da tela): so os livros
                    // deste enriquecimento e os que dividem edicao/obra com
                    // eles; o que o usuario apagou/editou em OUTRO livro
                    // enquanto isso nao e dano
                    let ids = scope.map(String.init).joined(separator: ",")
                    try d.execute(sql: """
                        DELETE FROM temp.touched_items WHERE id NOT IN (
                          WITH ed AS (SELECT edition_id AS id FROM snap.items WHERE id IN (\(ids))
                                      UNION SELECT edition_id FROM main.items WHERE id IN (\(ids))),
                               wk AS (SELECT work_id AS id FROM snap.editions WHERE id IN (SELECT id FROM ed)
                                      UNION SELECT work_id FROM main.editions WHERE id IN (SELECT id FROM ed))
                          SELECT i.id FROM snap.items i LEFT JOIN snap.editions e ON e.id=i.edition_id
                           WHERE i.id IN (\(ids)) OR i.edition_id IN (SELECT id FROM ed) OR e.work_id IN (SELECT id FROM wk)
                          UNION SELECT i.id FROM main.items i LEFT JOIN main.editions e ON e.id=i.edition_id
                           WHERE i.id IN (\(ids)) OR i.edition_id IN (SELECT id FROM ed) OR e.work_id IN (SELECT id FROM wk))
                        """)
                }
            }
            // escopo na PROPRIA tabela base (alias ia): anexado ao WHERE, o
            // AND ligava so ao ultimo ramo de um OR e o filtro sumia
            let snapItems = onlyTouched
                ? "(SELECT * FROM snap.items WHERE id IN (SELECT id FROM temp.touched_items))"
                : "snap.items"
            func n(_ sql: String) throws -> Int {
                try Int.fetchOne(d, sql: sql.replacingOccurrences(of: "FROM snap.items ia",
                                                                  with: "FROM \(snapItems) ia")) ?? 0
            }
            var r = Damage()
            r.isbnChanged = try n(isbnChangedSQL)
            r.isbnLost = try n(isbnLostSQL)
            r.authorLost = try n(authorLostSQL)
            r.descriptionLost = try n(descriptionLostSQL)
            r.editionLost = try n(editionLostSQL)
            r.itemsGone = try n(itemsGoneSQL)
            if !r.isClean {
                // quem foi danificado (e suas edicoes/obras, antes e depois):
                // a desfeita pode se limitar a eles
                let damagedSQL = [isbnChangedSQL, isbnLostSQL, authorLostSQL, descriptionLostSQL,
                                  editionLostSQL, itemsGoneSQL]
                    .map { $0.replacingOccurrences(of: "SELECT count(*) FROM snap.items ia",
                                                   with: "SELECT ia.id FROM \(snapItems) ia") }
                    .joined(separator: " UNION ")
                try d.execute(sql: """
                    DROP TABLE IF EXISTS temp.damaged_items;
                    DROP TABLE IF EXISTS temp.damaged_editions;
                    DROP TABLE IF EXISTS temp.damaged_works;
                    CREATE TEMP TABLE damaged_items AS \(damagedSQL);
                    CREATE TEMP TABLE damaged_editions AS
                        SELECT edition_id AS id FROM snap.items WHERE id IN (SELECT id FROM temp.damaged_items)
                        UNION SELECT edition_id FROM main.items WHERE id IN (SELECT id FROM temp.damaged_items);
                    CREATE TEMP TABLE damaged_works AS
                        SELECT work_id AS id FROM snap.editions WHERE id IN (SELECT id FROM temp.damaged_editions)
                        UNION SELECT work_id FROM main.editions WHERE id IN (SELECT id FROM temp.damaged_editions);
                    """)
                r.examples = try String.fetchAll(d, sql: """
                    SELECT ia.remote_name FROM \(snapItems) ia
                    JOIN snap.editions ea ON ea.id = ia.edition_id
                    JOIN main.items ib ON ib.id = ia.id
                    LEFT JOIN main.editions eb ON eb.id = ib.edition_id
                    WHERE (\(isbnA) <> '' AND \(isbnB) <> \(isbnA))
                       OR ib.edition_id IS NULL
                    LIMIT 5
                    """)
            }
            return r
    }

    // Cada tipo de dano, por item do snapshot (alias ia). Contadas com
    // count(*) e, quando ha dano, reusadas para saber QUAIS itens.
    static let isbnChangedSQL = """
        SELECT count(*) FROM snap.items ia
        JOIN snap.editions ea ON ea.id = ia.edition_id
        JOIN main.items ib ON ib.id = ia.id
        JOIN main.editions eb ON eb.id = ib.edition_id
        WHERE (COALESCE(ea.isbn13,'') <> '' AND COALESCE(eb.isbn13,'') <> ''
               AND eb.isbn13 <> ea.isbn13)
           OR (COALESCE(ea.isbn10,'') <> '' AND COALESCE(eb.isbn10,'') <> ''
               AND eb.isbn10 <> ea.isbn10)
        """
    static let isbnLostSQL = """
        SELECT count(*) FROM snap.items ia
        JOIN snap.editions ea ON ea.id = ia.edition_id
        JOIN main.items ib ON ib.id = ia.id
        LEFT JOIN main.editions eb ON eb.id = ib.edition_id
        WHERE (COALESCE(ea.isbn13,'') <> '' AND COALESCE(eb.isbn13,'') = '')
           OR (COALESCE(ea.isbn10,'') <> '' AND COALESCE(eb.isbn10,'') = '')
        """
    // por item: a obra pode ter sido trocada por outra (merge)
    static let authorLostSQL = """
        SELECT count(*) FROM snap.items ia
        JOIN snap.editions ea ON ea.id = ia.edition_id
        JOIN main.items ib ON ib.id = ia.id
        LEFT JOIN main.editions eb ON eb.id = ib.edition_id
        WHERE EXISTS (SELECT 1 FROM snap.work_authors x WHERE x.work_id = ea.work_id)
          AND NOT EXISTS (SELECT 1 FROM main.work_authors y WHERE y.work_id = eb.work_id)
        """
    static let descriptionLostSQL = """
        SELECT count(*) FROM snap.items ia
        JOIN snap.editions ea ON ea.id = ia.edition_id
        JOIN snap.works wa ON wa.id = ea.work_id
        JOIN main.items ib ON ib.id = ia.id
        LEFT JOIN main.editions eb ON eb.id = ib.edition_id
        LEFT JOIN main.works wb ON wb.id = eb.work_id
        WHERE COALESCE(wa.description,'') <> ''
          AND COALESCE(wb.description,'') = ''
        """
    static let editionLostSQL = """
        SELECT count(*) FROM snap.items ia JOIN main.items ib ON ib.id = ia.id
        WHERE ia.edition_id IS NOT NULL AND ib.edition_id IS NULL
        """
    static let itemsGoneSQL = """
        SELECT count(*) FROM snap.items ia
        WHERE NOT EXISTS (SELECT 1 FROM main.items ib WHERE ib.id = ia.id)
        """

    // ISBN da edicao: '' em isbn13 nao pode esconder o isbn10
    private static let isbnA = "COALESCE(NULLIF(ea.isbn13,''), NULLIF(ea.isbn10,''), '')"
    private static let isbnB = "COALESCE(NULLIF(eb.isbn13,''), NULLIF(eb.isbn10,''), '')"

    /// Executa `work` (um enriquecimento) com rede de seguranca. O app e o
    /// enriquecimento escrevem no MESMO arquivo ao mesmo tempo, entao o
    /// guarda nunca copia um snapshot por cima do banco (isso apagava o
    /// que o app gravou no meio: edicoes, merges, opcoes, arquivos
    /// organizados). Em vez disso, triggers TEMP desta conexao registram o
    /// valor anterior de cada linha que ESTE processo muda (undo log); o
    /// dano e medido so nesses livros e, se houver, so essas mudancas sao
    /// desfeitas. Erro no meio tambem passa pela conferencia.
    public nonisolated static func runSnapshotPrefix(pid: Int32) -> String { "pre-enrich-run-\(pid)-" }

    /// Processo vai sair a forca (SIGTERM + 2 min) no meio do guarda: o
    /// undo log (temp) morre junto, entao nada foi conferido — o snapshot
    /// DESTE processo vira NAO-CONFERIDO (a unica volta possivel).
    public nonisolated static func keepUncheckedSnapshots(in dir: URL) {
        let fm = FileManager.default
        let prefix = runSnapshotPrefix(pid: getpid())
        for n in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? [] where n.hasPrefix(prefix) && n.hasSuffix(".sqlite") {
            let kept = dir.appendingPathComponent(
                "pre-enrich-NAO-CONFERIDO-\(Int(Date().timeIntervalSince1970))-\(getpid()).sqlite")
            do {
                try fm.moveItem(at: dir.appendingPathComponent(n), to: kept)
                Log.write("guard", "saida forcada: enriquecimento NAO conferido; copia de antes em \(kept.path)")
            } catch {
                Log.write("guard", "saida forcada: snapshot \(n) nao guardado: \(error)")
            }
        }
    }

    public func guarded<T: Sendable>(
        snapshotDir: URL,
        scopeItems: Set<Int64>? = nil,
        _ work: @Sendable () async throws -> T
    ) async throws -> (result: T?, damage: Damage) {
        // um arquivo por rodada: o enriquecer de 1 livro no app e o --daily
        // ao mesmo tempo sobrescreviam/apagavam o snapshot um do outro
        let snap = snapshotDir.appendingPathComponent(
            "\(Self.runSnapshotPrefix(pid: getpid()))\(UUID().uuidString).sqlite")
        // a conferencia so le catalogo (items/editions/works/work_authors) e
        // a volta usa o undo log: capas (~600 MB) ficam fora da copia
        if let path {
            do { try Self.catalogCopy(ofPath: path, to: snap) } catch {
                Log.write("guard", "copia sem capas falhou (\(error)); copia completa")
                try snapshot(to: snap)
            }
        } else {
            try snapshot(to: snap)
        }
        try startUndoLog()
        var keepSnapshot = false
        defer {
            do { try stopUndoLog() } catch {
                Log.write("guard", "remover undo log falhou: \(error)")
            }
            if !keepSnapshot {
                for side in ["", "-wal", "-shm"] {
                    try? FileManager.default.removeItem(atPath: snap.path + side)
                }
            }
        }
        let outcome: Result<T, Error>
        do { outcome = .success(try await work()) } catch { outcome = .failure(error) }
        let dmg: Damage
        do {
            let (d, reverted) = try checkAndRevert(snapshot: snap, scopeItems: scopeItems)
            dmg = d
            if !d.isClean {
                try rebuildFTS()
                Log.write("guard", "enriquecimento DESFEITO (\(reverted.undone) mudanças dele"
                          + (reverted.kept.isEmpty ? "" : "; mantidas por conflito: \(reverted.kept.count)")
                          + ") — \(d.summary); ex.: " + d.examples.joined(separator: " | "))
            }
        } catch {
            // a conferencia falhou (ex.: banco ocupado): nada foi conferido,
            // entao a copia de antes fica — e a unica volta possivel
            keepSnapshot = true
            var kept = snap.deletingLastPathComponent().appendingPathComponent(
                "pre-enrich-NAO-CONFERIDO-\(Int(Date().timeIntervalSince1970))-\(getpid())-\(UUID().uuidString.prefix(8)).sqlite")
            do { try FileManager.default.moveItem(at: snap, to: kept) } catch {
                // o log diz onde a copia REALMENTE esta (a rotacao apaga as
                // pre-enrich-run-* depois de 2 dias)
                Log.write("guard", "copia de antes nao renomeada (\(error))")
                kept = snap
            }
            var workErr = ""
            if case .failure(let e) = outcome { workErr = "; o enriquecimento tinha falhado: \(e)" }
            Log.write("guard", "CONFERENCIA FALHOU (\(error)); copia de antes guardada em \(kept.path)"
                      + workErr)
            throw error
        }
        switch outcome {
        case .success(let out): return (dmg.isClean ? out : nil, dmg)
        case .failure(let e): throw e
        }
    }

    /// Dano e desfeita na MESMA transacao (IMMEDIATE): o app nao grava
    /// entre medir e desfazer.
    func checkAndRevert(snapshot: URL, scopeItems: Set<Int64>? = nil) throws -> (Damage, (undone: Int, kept: [String])) {
        try db.writeWithoutTransaction { d in
            try d.execute(sql: "ATTACH DATABASE ? AS snap", arguments: [snapshot.path])
            defer { try? d.execute(sql: "DETACH DATABASE snap") }
            var dmg = Damage()
            var rev: (undone: Int, kept: [String]) = (0, [])
            try d.inTransaction(.immediate) {
                dmg = try Self.damageQueries(d, onlyTouched: true, scopeItems: scopeItems)
                // desfaz SO o que liga aos livros danificados: um livro ruim
                // nao joga fora a noite inteira de enriquecimento (e nao repete
                // o mesmo desfazer toda noite)
                if !dmg.isClean { rev = try Self.revertRows(d, scopedToDamage: true) }
                return .commit
            }
            return (dmg, rev)
        }
    }

    /// Tabelas de dado do livro que o enriquecimento muda. Fora: logs de
    /// tentativa (lookups, source_records, host_blocks, job_runs) — servem
    /// mesmo quando o resultado e desfeito — e cover_blobs (cache binario).
    static let undoTables = ["works", "editions", "work_authors", "authors", "items",
                             "edition_covers", "edition_isbns", "series", "work_series", "field_sources"]

    // sincronos: dentro de funcao async o db.write resolveria para a
    // versao async (e defer nao pode await)
    func startUndoLog() throws { try db.write { try Self.installUndoLog($0) } }
    func stopUndoLog() throws { try db.write { try Self.removeUndoLog($0) } }

    static func installUndoLog(_ d: Database) throws {
        try d.execute(sql: """
            CREATE TEMP TABLE IF NOT EXISTS undo_log(
                seq INTEGER PRIMARY KEY, tbl TEXT NOT NULL, op TEXT NOT NULL,
                rid INTEGER NOT NULL, old TEXT, new TEXT);
            DELETE FROM temp.undo_log;
            """)
        for t in undoTables {
            let cols = try String.fetchAll(d, sql: "SELECT name FROM pragma_table_info(?)", arguments: [t])
            func row(_ r: String) -> String {
                "json_object(" + cols.map { "'\($0)', \(r).\"\($0)\"" }.joined(separator: ", ") + ")"
            }
            let old = row("OLD")
            // NEW tambem: a volta so desfaz a coluna que ainda tem o valor que
            // o enriquecimento gravou (o app pode ter mudado outra, ou a mesma)
            try d.execute(sql: """
                CREATE TEMP TRIGGER undo_\(t)_i AFTER INSERT ON main.\(t) BEGIN
                    INSERT INTO temp.undo_log(tbl, op, rid) VALUES('\(t)', 'I', NEW.rowid); END;
                CREATE TEMP TRIGGER undo_\(t)_u AFTER UPDATE ON main.\(t) BEGIN
                    INSERT INTO temp.undo_log(tbl, op, rid, old, new)
                    VALUES('\(t)', 'U', OLD.rowid, \(old), \(row("NEW"))); END;
                CREATE TEMP TRIGGER undo_\(t)_d AFTER DELETE ON main.\(t) BEGIN
                    INSERT INTO temp.undo_log(tbl, op, rid, old) VALUES('\(t)', 'D', OLD.rowid, \(old)); END;
                """)
        }
    }

    static func removeUndoLog(_ d: Database) throws {
        for t in undoTables {
            try d.execute(sql: """
                DROP TRIGGER IF EXISTS temp.undo_\(t)_i; DROP TRIGGER IF EXISTS temp.undo_\(t)_u;
                DROP TRIGGER IF EXISTS temp.undo_\(t)_d;
                """)
        }
        try d.execute(sql: "DROP TABLE IF EXISTS temp.undo_log")
    }

    /// Desfaz so o que esta conexao gravou (testes chamam direto).
    func revertUndoLog() throws -> Int {
        try db.write { try Self.revertRows($0).undone }
    }

    /// Desfaz, do ultimo para o primeiro, o que esta conexao gravou desde
    /// installUndoLog, sem tocar no que o app gravou no meio:
    ///  - U: cada coluna volta so se ainda tem o valor que o enriquecimento
    ///    gravou (coluna mudada pelo app depois fica como o app deixou);
    ///  - I: a linha criada sai, a menos que algo de fora do log a use agora
    ///    (o app ligou um item/capa a ela) — apagar levaria isso junto;
    ///  - D: a linha volta, se o lugar (rowid/UNIQUE) estiver livre.
    /// O que nao pode voltar vai em `kept` (e no log), em vez de abortar.
    /// Triggers de proveniencia saem durante a volta — o proprio log
    /// devolve as linhas antigas de field_sources.
    static func revertRows(_ d: Database, scopedToDamage: Bool = false) throws -> (undone: Int, kept: [String]) {
        try d.execute(sql: "PRAGMA defer_foreign_keys = ON")
        // escopo: so linhas ligadas aos livros danificados (tabelas temp
        // preenchidas por damageQueries); autores/series sao compartilhados
        // e uma linha nova deles nao estraga nada — ficam
        var scope: (items: Set<Int64>, editions: Set<Int64>, works: Set<Int64>)?
        if scopedToDamage {
            func ids(_ t: String) throws -> Set<Int64> {
                Set(try Int64.fetchAll(d, sql: "SELECT id FROM temp.\(t) WHERE id IS NOT NULL"))
            }
            scope = (try ids("damaged_items"), try ids("damaged_editions"), try ids("damaged_works"))
        }
        func inScope(_ t: String, rid: Int64, row: [String: Any]?) -> Bool {
            guard let s = scope else { return true }
            func n(_ k: String) -> Int64? { (row?[k] as? NSNumber)?.int64Value }
            switch t {
            case "items": return s.items.contains(rid)
            case "editions": return s.editions.contains(rid)
            case "works": return s.works.contains(rid)
            case "work_authors", "work_series": return n("work_id").map(s.works.contains) ?? false
            // edition_isbns estava no undo log mas caia no default: o
            // desfazer por escopo deixava os ISBNs extras da edicao
            case "edition_covers", "edition_isbns": return n("edition_id").map(s.editions.contains) ?? false
            case "field_sources":
                guard let id = n("subject_id") else { return false }
                return (row?["subject"] as? String) == "work" ? s.works.contains(id) : s.editions.contains(id)
            default: return false
            }
        }
        let triggers = try String.fetchAll(d, sql: """
            SELECT name FROM temp.sqlite_master
            WHERE type='trigger' AND (name LIKE 'undo\\_%' ESCAPE '\\' OR name LIKE 'prov\\_%' ESCAPE '\\')
            """)
        for t in triggers { try d.execute(sql: "DROP TRIGGER temp.\"\(t)\"") }
        // quem aponta pra cada tabela (filha, coluna, coluna-pai)
        var refs: [String: [(child: String, col: String, parentCol: String)]] = [:]
        for child in try String.fetchAll(d, sql: """
            SELECT name FROM main.sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%'
            """) {
            for fk in try Row.fetchAll(d, sql: "SELECT \"table\", \"from\", \"to\" FROM pragma_foreign_key_list(?)",
                                       arguments: [child]) {
                let parent: String = fk["table"]
                refs[parent, default: []].append((child, fk["from"], (fk["to"] as String?) ?? "rowid"))
            }
        }
        var cols: [String: [String]] = [:]
        var undone = 0
        var kept: [String] = []
        let rows = try Row.fetchAll(d, sql: "SELECT tbl, op, rid, old, new FROM temp.undo_log ORDER BY seq DESC")
        for r in rows {
            let t: String = r["tbl"], rid: Int64 = r["rid"]
            guard undoTables.contains(t) else { continue }
            if cols[t] == nil {
                cols[t] = try String.fetchAll(d, sql: "SELECT name FROM pragma_table_info(?)", arguments: [t])
            }
            let c = cols[t]!
            if scope != nil {
                // linha como era (U/D) ou como esta (I) — para achar a que
                // livro ela pertence
                var json = r["old"] as String?
                if json == nil {
                    json = try String.fetchOne(d, sql: "SELECT json_object("
                        + c.map { "'\($0)', \"\($0)\"" }.joined(separator: ", ")
                        + ") FROM main.\(t) WHERE rowid = ?", arguments: [rid])
                }
                let row = json.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
                guard inScope(t, rid: rid, row: row) else { continue }
            }
            let old = { (col: String) in "json_extract(:old, '$.\"\(col)\"')" }
            let new = { (col: String) in "json_extract(:new, '$.\"\(col)\"')" }
            switch r["op"] as String {
            case "I":
                // filhas do proprio enriquecimento ja sairam (ordem reversa);
                // referencia que sobrou e de fora
                var inUse = false
                for ref in refs[t] ?? [] {
                    let key = ref.parentCol == "rowid" ? "rowid" : "\"\(ref.parentCol)\""
                    if try Bool.fetchOne(d, sql: """
                        SELECT EXISTS(SELECT 1 FROM main.\(ref.child)
                                      WHERE "\(ref.col)" = (SELECT \(key) FROM main.\(t) WHERE rowid = ?))
                        """, arguments: [rid]) == true { inUse = true; break }
                }
                if inUse { kept.append("\(t) \(rid) (em uso)"); continue }
                try d.execute(sql: "DELETE FROM main.\(t) WHERE rowid = ?", arguments: [rid])
            case "U":
                try d.execute(sql: "UPDATE main.\(t) SET "
                    + c.map { "\"\($0)\" = CASE WHEN \"\($0)\" IS \(new($0)) THEN \(old($0)) ELSE \"\($0)\" END" }
                        .joined(separator: ", ")
                    + " WHERE rowid = :rid",
                    arguments: ["old": r["old"] as String?, "new": r["new"] as String?, "rid": rid])
            default: // D
                try d.execute(sql: "INSERT OR IGNORE INTO main.\(t)(rowid, "
                    + c.map { "\"\($0)\"" }.joined(separator: ", ") + ") VALUES(:rid, "
                    + c.map(old).joined(separator: ", ") + ")",
                    arguments: ["old": r["old"] as String?, "rid": rid])
                if d.changesCount == 0 { kept.append("\(t) \(rid) (lugar ocupado)"); continue }
            }
            undone += 1
        }
        if !kept.isEmpty { Log.write("guard", "nao desfeitos: " + kept.prefix(20).joined(separator: ", ")) }
        try d.execute(sql: "DELETE FROM temp.undo_log")
        try installProvenanceTriggers(d)
        try installUndoLog(d)
        return (undone, kept)
    }

    /// Copia do dia em `dir`: completa (com capas) a cada fullEveryDays, senao
    /// diaria leve (sem cover_blobs) so se o catalogo mudou. Politica via
    /// BackupPrefs. Re-chamar no mesmo dia nao faz nada.
    /// nonisolated + conexao so-leitura propria: a copia (segundos) nao
    /// segura o ator nem a fila `db` — as leituras do load() seguem.
    @discardableResult
    public nonisolated func dailyBackup(dir: URL, now: Date = Date()) throws -> URL? {
        // em WAL a leitura numa conexao propria nao espera nem trava a do app;
        // se nao abrir, segue na principal (banco em memoria: sempre)
        let own: DatabaseQueue? = path.flatMap { p in
            var c = Configuration()
            c.readonly = true
            c.busyMode = .timeout(5)
            return try? DatabaseQueue(path: p, configuration: c)
        }
        defer { try? own?.close() }
        let src = own ?? db
        let fm = FileManager.default
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let day = now.formatted(.iso8601.year().month().day())
        let fullURL = dir.appendingPathComponent("completa-\(day).sqlite")
        let lightURL = dir.appendingPathComponent("library-\(day).sqlite")
        guard !fm.fileExists(atPath: fullURL.path), !fm.fileExists(atPath: lightURL.path) else {
            return nil
        }
        // dia ja conferido sem mudanca: nao refaz o snapshot inteiro (600 MB)
        // a cada abertura do app / lote do agente
        let checked = dir.appendingPathComponent(".conferida")
        let tmp = dir.appendingPathComponent(".tmp-\(UUID().uuidString).sqlite")
        if Self.needsFullBackup(in: dir, day: day) {
            // biblioteca sem capas (restauracao que falhou no meio, etc.):
            // essa completa nao pode empurrar para fora as completas boas
            // conta no ARQUIVO gravado, nao antes: uma restauracao (deste
            // processo ou do agente) entre a contagem e a copia gerava uma
            // "completa" sem capas que ainda apagava as completas boas
            try Self.standaloneCopy(of: src, to: tmp)
            let covers = Backups.hasCovers(tmp) ? 1 : 0
            do { try fm.moveItem(at: tmp, to: fullURL) } catch {
                try? fm.removeItem(at: tmp)
                if fm.fileExists(atPath: fullURL.path) { return nil }
                throw error
            }
            if covers == 0 {
                Log.write("backup", "completa sem capas: \(fullURL.lastPathComponent); completas antigas mantidas")
            }
            noteLimitRemoved(Self.rotateBackups(in: dir, protect: fullURL.lastPathComponent,
                                                keepAllFull: covers == 0))
            Log.write("backup", "copia completa: \(fullURL.lastPathComponent)")
            return fullURL
        }
        // diaria leve: copia so do catalogo (sem ler as capas); so grava se
        // o hash mudou. Sem arquivo ou se falhar: snapshot, tira capas, VACUUM
        if (try? String(contentsOf: checked, encoding: .utf8)) == day { return nil }
        var light = false
        if let path {
            do { try Self.catalogCopy(ofPath: path, to: tmp); light = true } catch {
                Log.write("backup", "copia sem capas falhou (\(error)); copia inteira sem capas")
            }
        }
        if !light {
            try Self.standaloneCopy(of: src, to: tmp)
            do {
                let q = try DatabaseQueue(path: tmp.path)
                try q.write { d in
                    if try d.tableExists("cover_blobs") {
                        try d.execute(sql: "DELETE FROM cover_blobs")
                    }
                    // updated_at fixo: senao o hash muda todo dia e a diaria
                    // "sem mudanca" nunca bate com a anterior
                    let json = String(decoding: try JSONEncoder().encode(true), as: UTF8.self)
                    try d.execute(sql: """
                        INSERT INTO app_prefs(key, value, updated_at) VALUES(?,?,?)
                        ON CONFLICT(key) DO UPDATE SET value=excluded.value, updated_at=excluded.updated_at
                        """, arguments: [BackupPrefs.coversOmittedKey, json, "1970-01-01"])
                }
                try q.writeWithoutTransaction { try $0.execute(sql: "VACUUM") }
                try q.close()
            } catch {
                try? fm.removeItem(at: tmp)
                throw error
            }
        }
        let newHash = try Self.sha256(of: tmp)
        if let prev = Self.latestLightDaily(in: dir),
           let prevHash = try? Self.sha256(of: prev), prevHash == newHash {
            try? fm.removeItem(at: tmp)
            try? day.write(to: checked, atomically: true, encoding: .utf8)
            Log.write("backup", "sem mudanças desde \(prev.lastPathComponent)")
            return nil
        }
        do { try fm.moveItem(at: tmp, to: lightURL) } catch {
            try? fm.removeItem(at: tmp)
            if fm.fileExists(atPath: lightURL.path) { return nil }
            throw error
        }
        noteLimitRemoved(Self.rotateBackups(in: dir, protect: lightURL.lastPathComponent))
        Log.write("backup", "copia diaria (sem capas): \(lightURL.lastPathComponent)")
        return lightURL
    }

    /// O limite apagou copias: guarda o resumo no banco (o agente nao tem
    /// tela e sai sem esperar o PrefStore) para o app avisar na abertura.
    /// Mesmo formato de setPref, direto na fila (dailyBackup e nonisolated).
    private nonisolated func noteLimitRemoved(_ r: Backups.LimitResult) {
        guard !r.removed.isEmpty else { return }
        let freed = ByteCountFormatter.string(fromByteCount: r.totalBefore - r.totalAfter, countStyle: .file)
        guard let json = try? JSONEncoder().encode("\(r.removed.count) cópia(s) antiga(s), \(freed)") else { return }
        try? db.write { d in
            try d.execute(sql: """
                INSERT INTO app_prefs(key, value, updated_at) VALUES(?,?,datetime('now'))
                ON CONFLICT(key) DO UPDATE SET value=excluded.value, updated_at=excluded.updated_at
                """, arguments: [BackupPrefs.lastLimitRemovedKey, String(decoding: json, as: UTF8.self)])
        }
    }

    /// Sem completa, ou a mais recente (pelo nome) tem >= fullEveryDays dias.
    static func needsFullBackup(in dir: URL, day: String) -> Bool {
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [])
            .filter { $0.hasPrefix("completa-") && $0.hasSuffix(".sqlite") }.sorted()
        guard let latest = names.last else { return true }
        let latestDay = String(latest.dropFirst("completa-".count).prefix(10))
        let fmt = DateFormatter()
        fmt.calendar = Calendar(identifier: .gregorian)
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.timeZone = TimeZone(secondsFromGMT: 0)
        fmt.dateFormat = "yyyy-MM-dd"
        guard let a = fmt.date(from: latestDay), let b = fmt.date(from: day) else { return true }
        let days = Calendar(identifier: .gregorian).dateComponents([.day], from: a, to: b).day ?? 0
        // completa "no futuro" (relogio adiantado, arquivo copiado): sem o
        // days < 0 nenhuma completa nova saia ate aquela data
        return days < 0 || days >= BackupPrefs.fullEveryDays
    }

    static func latestLightDaily(in dir: URL) -> URL? {
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [])
            .filter { $0.hasPrefix("library-") && $0.hasSuffix(".sqlite") }.sorted()
        return names.last.map { dir.appendingPathComponent($0) }
    }

    static func sha256(of url: URL) throws -> Data {
        let fh = try FileHandle(forReadingFrom: url)
        defer { try? fh.close() }
        var hasher = SHA256()
        while autoreleasepool(invoking: {
            let chunk = fh.readData(ofLength: 1024 * 1024)
            guard !chunk.isEmpty else { return false }
            hasher.update(data: chunk)
            return true
        }) {}
        return Data(hasher.finalize())
    }

    /// Diarias: keepDaily + 1ª de cada um dos ultimos 6 meses; completas:
    /// keepFull (nunca a unica); seguranca: keepSafety de cada tipo.
    /// `protect`: nome acabado de criar — nao apagar nesta rodada.
    /// `keepAllFull`: a completa nova saiu sem capas — nao apaga completa.
    @discardableResult
    static func rotateBackups(in dir: URL, protect: String? = nil, keepAllFull: Bool = false) -> Backups.LimitResult {
        let fm = FileManager.default
        // .tmp de copia interrompida (kill -9 no meio): ate 600 MB escondidos
        // que nada limpava; so os com mais de 1 h (outro processo pode estar
        // gravando o seu agora)
        for n in ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? []) where n.hasPrefix(".tmp-") {
            let u = dir.appendingPathComponent(n)
            if let m = (try? fm.attributesOfItem(atPath: u.path))?[.modificationDate] as? Date,
               m < Date().addingTimeInterval(-3600) {
                try? fm.removeItem(at: u)
            }
        }
        let keepDaily = BackupPrefs.keepDaily
        let keepFull = BackupPrefs.keepFull
        // snapshot de rodada que morreu sem o defer (kill -9): antes de
        // sumir (2 dias) vira NAO-CONFERIDO — e a unica volta de uma rodada
        // que nunca foi conferida (entra nas keepSafety mais recentes)
        for n in ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? []) where n.hasPrefix("pre-enrich-run-") {
            let src = dir.appendingPathComponent(n)
            guard let m = (try? fm.attributesOfItem(atPath: src.path))?[.modificationDate] as? Date,
                  m < Date().addingTimeInterval(-2 * 86_400) else { continue }
            let kept = dir.appendingPathComponent(
                "pre-enrich-NAO-CONFERIDO-\(Int(m.timeIntervalSince1970))-orfa-\(n.suffix(14))")
            do { try fm.moveItem(at: src, to: kept) } catch {
                Log.write("backup", "snapshot orfao \(n) nao guardado: \(error)")
            }
        }
        let names = ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? [])
        let daily = names.filter { $0.hasPrefix("library-") && $0.hasSuffix(".sqlite") }.sorted()
        var keep = Set(daily.suffix(keepDaily))
        // "library-AAAA-MM-DD": primeira de cada mes, 6 meses
        let byMonth = Dictionary(grouping: daily) { String($0.dropFirst("library-".count).prefix(7)) }
        for month in byMonth.keys.sorted().suffix(6) {
            if let first = byMonth[month]?.min() { keep.insert(first) }
        }
        if let protect, protect.hasPrefix("library-") { keep.insert(protect) }
        var drop = daily.filter { !keep.contains($0) }

        let full = names.filter { $0.hasPrefix("completa-") && $0.hasSuffix(".sqlite") }.sorted()
        var keepF = Set(full.suffix(keepFull))
        if full.count == 1, let only = full.first { keepF.insert(only) }
        if keepAllFull { keepF.formUnion(full) }
        if let protect, protect.hasPrefix("completa-") { keepF.insert(protect) }
        drop += full.filter { !keepF.contains($0) }

        for old in drop {
            do { try fm.removeItem(at: dir.appendingPathComponent(old)) } catch {
                Log.write("backup", "copia antiga nao removida \(old): \(error)")
            }
        }
        Backups.pruneUnrotated(in: dir)
        // completa sem capas: o limite tambem nao pode apagar as completas boas
        return Backups.enforceLimit(in: dir, maxBytes: BackupPrefs.maxBytes,
                                    minFull: keepAllFull ? Int.max : BackupPrefs.minFull)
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
