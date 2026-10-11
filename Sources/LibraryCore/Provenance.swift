import Foundation
import GRDB

/// Proveniencia por campo: de qual fonte veio cada autor, ano, editora,
/// ISBN, sinopse, capa… Registrada pelo PROPRIO banco (triggers), pra
/// nenhum caminho de gravacao esquecer: quem grava so declara a fonte com
/// `tagged(_:_:)`; sem declarar, fica "desconhecida" — visivel, nao omitido.
///
/// Os triggers sao TEMP (por conexao): so trigger temporario enxerga a
/// tabela temporaria com a "fonte atual" desta conexao. Criados depois das
/// migracoes, a cada abertura do banco.
public struct FieldSource: Sendable, Equatable {
    public var field: String
    public var source: String
    public var at: String
}

extension LibraryDatabase {
    /// Campos rastreados: (tabela, assunto, coluna/expressao, nome do campo).
    static let trackedFields: [(table: String, subject: String, expr: String, name: String)] = [
        ("editions", "edition", "publisher", "editora"),
        ("editions", "edition", "pub_date", "ano"),
        ("editions", "edition", "isbn13", "isbn13"),
        ("editions", "edition", "isbn10", "isbn10"),
        ("editions", "edition", "pages", "páginas"),
        ("editions", "edition", "place", "local"),
        ("editions", "edition", "language", "idioma"),
        ("editions", "edition", "json_extract(extras,'$.cover')", "capa"),
        ("works", "work", "title", "título"),
        ("works", "work", "subtitle", "subtítulo"),
        ("works", "work", "description", "sinopse"),
    ]

    /// Cria a tabela temporaria da fonte e os triggers nesta conexao.
    static func installProvenanceTriggers(_ d: Database) throws {
        try d.execute(sql: """
            CREATE TEMP TABLE IF NOT EXISTS write_source(id INTEGER PRIMARY KEY CHECK(id=1), source TEXT)
            """)
        // fonte de ANTES da transacao (a do primeiro setSource dela)
        try d.execute(sql: """
            CREATE TEMP TABLE IF NOT EXISTS write_source_prev(id INTEGER PRIMARY KEY CHECK(id=1), source TEXT)
            """)
        let src = "COALESCE((SELECT source FROM temp.write_source WHERE id=1),'desconhecida')"
        for (i, f) in trackedFields.enumerated() {
            let oldExpr = qualified(f.expr, "OLD")
            let newExpr = qualified(f.expr, "NEW")
            // so registra valor que passou a existir ou mudou (nao apagado)
            try d.execute(sql: """
                CREATE TEMP TRIGGER IF NOT EXISTS prov_upd_\(i) AFTER UPDATE ON main.\(f.table)
                WHEN COALESCE(\(newExpr),'') <> '' AND COALESCE(\(oldExpr),'') IS NOT COALESCE(\(newExpr),'')
                BEGIN
                    INSERT INTO main.field_sources(subject, subject_id, field, source, at)
                    VALUES('\(f.subject)', NEW.id, '\(f.name)', \(src), datetime('now'))
                    ON CONFLICT(subject, subject_id, field) DO UPDATE SET source = excluded.source, at = excluded.at;
                END
                """)
            try d.execute(sql: """
                CREATE TEMP TRIGGER IF NOT EXISTS prov_ins_\(i) AFTER INSERT ON main.\(f.table)
                WHEN COALESCE(\(newExpr),'') <> ''
                BEGIN
                    INSERT INTO main.field_sources(subject, subject_id, field, source, at)
                    VALUES('\(f.subject)', NEW.id, '\(f.name)', \(src), datetime('now'))
                    ON CONFLICT(subject, subject_id, field) DO UPDATE SET source = excluded.source, at = excluded.at;
                END
                """)
        }
        // autor entra por work_authors
        try d.execute(sql: """
            CREATE TEMP TRIGGER IF NOT EXISTS prov_author AFTER INSERT ON main.work_authors
            BEGIN
                INSERT INTO main.field_sources(subject, subject_id, field, source, at)
                VALUES('work', NEW.work_id, 'autor', \(src), datetime('now'))
                    ON CONFLICT(subject, subject_id, field) DO UPDATE SET source = excluded.source, at = excluded.at;
            END
            """)
    }

    /// Coluna (ou json_extract(extras,…)) qualificada com OLD/NEW.
    static func qualified(_ expr: String, _ row: String) -> String {
        expr.hasPrefix("json_extract(extras")
            ? expr.replacingOccurrences(of: "json_extract(extras", with: "json_extract(\(row).extras")
            : "\(row).\(expr)"
    }

    static func currentSource(_ d: Database) throws -> String? {
        try String.fetchOne(d, sql: "SELECT source FROM temp.write_source WHERE id=1")
    }

    static func putSource(_ d: Database, _ s: String?) throws {
        if let s {
            try d.execute(sql: "INSERT OR REPLACE INTO temp.write_source(id, source) VALUES(1, ?)",
                          arguments: [s])
        } else {
            try d.execute(sql: "DELETE FROM temp.write_source")
        }
    }

    /// Fonte das gravacoes DESTA transacao. Ao confirmar, volta a fonte
    /// que valia antes (aninhamento: mergeEditionData dentro de apply). Em
    /// rollback a propria transacao desfaz — tabela temp e transacional.
    /// Varios setSource na mesma transacao (refine muda titulo E editora):
    /// so o primeiro guarda o `prev`. Antes cada um registrava o seu e o
    /// GRDB roda os callbacks em ordem — o ultimo deixava a conexao presa
    /// numa fonte desta transacao (ex.: "manual") pras gravacoes seguintes.
    static func setSource(_ d: Database, _ source: String?) throws {
        let first = try Int.fetchOne(d, sql: "SELECT count(*) FROM temp.write_source_prev") == 0
        if first {
            try d.execute(sql: "INSERT INTO temp.write_source_prev(id, source) VALUES(1, ?)",
                          arguments: [currentSource(d)])
        }
        try putSource(d, (source ?? "").isEmpty ? "desconhecida" : source)
        guard first else { return }
        d.afterNextTransaction(onCommit: { d in
            do {
                guard let row = try Row.fetchOne(d, sql: "SELECT source FROM temp.write_source_prev WHERE id=1")
                else { return }
                try d.execute(sql: "DELETE FROM temp.write_source_prev")
                try putSource(d, row["source"] as String?)
            } catch {
                Log.write("db", "restaurar fonte atual falhou: \(error)")
                // nunca ficar presa numa fonte desta transacao (ex.: "manual"):
                // sem fonte vale "desconhecida" (peso baixo) e o proximo
                // setSource volta a registrar o seu restore
                try? d.execute(sql: "DELETE FROM temp.write_source_prev")
                try? d.execute(sql: "DELETE FROM temp.write_source")
            }
        })
    }

    /// Fonte de varias transacoes seguidas (funcao sincrona, sem await no
    /// meio — nenhuma tarefa intercala e herda a fonte errada).
    func withSource<T>(_ source: String?, _ f: () throws -> T) throws -> T {
        let prev = try db.write { d -> String? in
            let p = try Self.currentSource(d)
            try Self.putSource(d, (source ?? "").isEmpty ? "desconhecida" : source)
            return p
        }
        defer {
            do { try db.write { try Self.putSource($0, prev) } } catch {
                Log.write("db", "restaurar fonte atual falhou: \(error)")
            }
        }
        return try f()
    }

    /// De onde veio cada campo do livro (edicao + obra).
    public func fieldSources(itemId: Int64) throws -> [FieldSource] {
        try db.read { d in
            try Row.fetchAll(d, sql: """
                SELECT fs.field, fs.source, fs.at FROM field_sources fs
                JOIN items i ON i.id = ?
                LEFT JOIN editions e ON e.id = i.edition_id
                WHERE (fs.subject='edition' AND fs.subject_id = e.id)
                   OR (fs.subject='work' AND fs.subject_id = e.work_id)
                ORDER BY fs.field
                """, arguments: [itemId])
            .map { FieldSource(field: $0["field"], source: $0["source"], at: $0["at"]) }
        }
    }
}
