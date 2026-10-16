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
    /// A copia pode ser de um esquema anterior (pre-migracao-*): migra de
    /// novo, senao triggers de proveniencia e consultas novas quebram.
    public enum RestoreError: LocalizedError {
        case emptyCopy(String)
        public var errorDescription: String? {
            switch self { case .emptyCopy(let n): return "A cópia \(n) está vazia ou não é uma biblioteca — nada restaurado." }
        }
    }

    public func restore(from url: URL) throws {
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
        try Schema.migrator.migrate(db)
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
        try snapshot(to: snap)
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

    /// Copia diaria em `dir` (library-AAAA-MM-DD.sqlite), uma por dia,
    /// guardando as `keep` mais recentes. Re-chamar no mesmo dia nao faz
    /// nada. Retorna a copia criada (nil se a do dia ja existia).
    @discardableResult
    public func dailyBackup(dir: URL, keep: Int = 7, now: Date = Date()) throws -> URL? {
        let fm = FileManager.default
        let day = now.formatted(.iso8601.year().month().day())
        let url = dir.appendingPathComponent("library-\(day).sqlite")
        guard !fm.fileExists(atPath: url.path) else { return nil }
        // grava num nome so seu e move pronto: app e agente fazendo a copia do
        // dia juntos apagavam o arquivo pela metade um do outro
        let tmp = dir.appendingPathComponent(".tmp-\(UUID().uuidString).sqlite")
        try snapshot(to: tmp)
        do { try fm.moveItem(at: tmp, to: url) } catch {
            try? fm.removeItem(at: tmp)
            // o outro processo terminou primeiro: a copia do dia existe
            if fm.fileExists(atPath: url.path) { return nil }
            throw error
        }
        Self.rotateBackups(in: dir, keepDaily: keep)
        Log.write("backup", "copia diaria: \(url.lastPathComponent)")
        return url
    }

    /// As `keepDaily` mais recentes + a mais antiga de cada um dos ultimos 6
    /// meses: so por quantidade, dano que o guarda nao ve (ou que levou uma
    /// semana para ser notado) entrava nas 7 e a ultima copia boa sumia.
    /// Copias "pre-enrich-NAO-CONFERIDO" ficam as 3 mais recentes.
    static func rotateBackups(in dir: URL, keepDaily: Int) {
        let fm = FileManager.default
        // snapshot de rodada que morreu sem o defer (kill -9): antes de
        // sumir (2 dias) vira NAO-CONFERIDO — e a unica volta de uma rodada
        // que nunca foi conferida (entra nas 3 mais recentes)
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
        var drop = daily.filter { !keep.contains($0) }
        drop += names.filter { $0.hasPrefix("pre-enrich-NAO-CONFERIDO-") }.sorted().dropLast(3)
        drop += names.filter { $0.hasPrefix("pre-apply-") }.sorted().dropLast(3)
        for old in drop {
            do { try fm.removeItem(at: dir.appendingPathComponent(old)) } catch {
                Log.write("backup", "copia antiga nao removida \(old): \(error)")
            }
        }
        Backups.pruneUnrotated(in: dir)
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
