import Foundation
import GRDB

/// Obra com contagem de cópias (items ligados via edições) — visão de dedup.
public struct WorkRow: Decodable, FetchableRecord, Sendable, Identifiable {
    public static let databaseColumnDecodingStrategy = DatabaseColumnDecodingStrategy.convertFromSnakeCase
    public var id: Int64
    public var title: String
    public var authors: String?
    public var publisher: String?
    public var series: String?
    public var copies: Int
    public var bundles: String?
    /// Formatos de todas as copias (pdf,epub…) — mesmos chips da lista Todos.
    public var formats: String?
    public var cover: String?
    /// Alguma edicao esqueletica — candidata a "Tentar de novo".
    public var pending: Bool
    /// Estrelas (maior entre as copias; setRating mantem todas iguais).
    public var rating: Int?
}

/// Uma cópia (item de compra) de uma obra.
public struct CopyRow: Decodable, FetchableRecord, Sendable, Identifiable {
    public static let databaseColumnDecodingStrategy = DatabaseColumnDecodingStrategy.convertFromSnakeCase
    public var id: Int64
    public var remoteName: String
    public var bundle: String
    public var purchasedAt: String?
    public var editionId: Int64?
    public var publisher: String?
    public var isbn13: String?
    public var pubDate: String?
}

extension LibraryDatabase {
    public func workRows(search: String = "", format: String? = nil,
                         publisher: String? = nil, year: String? = nil,
                         pubYear: String? = nil, author: String? = nil,
                         store: String? = nil, minRating: Int? = nil,
                         sort: ItemSort = .title) throws -> [WorkRow] {
        let publisherIsNull = publisher == Self.noPublisherLabel
        let publisherVals = publisherIsNull ? nil
            : try publisher.map { try publisherVariants($0) }
        return try db.read { d in
            var sql = """
                SELECT w.id, w.title,
                  (SELECT GROUP_CONCAT(a.name, '; ') FROM work_authors wa
                     JOIN authors a ON a.id = wa.author_id
                     WHERE wa.work_id = w.id) AS authors,
                  (SELECT GROUP_CONCAT(s.name, ', ') FROM work_series ws
                     JOIN series s ON s.id = ws.series_id
                     WHERE ws.work_id = w.id) AS series,
                  MIN(COALESCE(e.publisher,
                     json_extract(i.extras,'$.payee'))) AS publisher,
                  -- todas as copias da obra, nao so as que passaram nos filtros
                  -- (com Formato=PDF, a copia so-EPUB sumia e "so duplicadas"
                  -- escondia duplicata real)
                  (SELECT COUNT(DISTINCT i2.id) FROM items i2
                     JOIN editions e2 ON e2.id = i2.edition_id
                     WHERE e2.work_id = w.id) AS copies,
                  COALESCE(MAX(json_extract(e.extras,'$.skeleton')),0) AS pending,
                  GROUP_CONCAT(DISTINCT p.title) AS bundles,
                  (SELECT GROUP_CONCAT(DISTINCT dl.format) FROM items i3
                     JOIN editions e3 ON e3.id = i3.edition_id
                     JOIN downloads dl ON dl.item_id = i3.id
                     WHERE e3.work_id = w.id) AS formats,
                  (SELECT json_extract(e2.extras,'$.cover') FROM editions e2
                     WHERE e2.work_id = w.id
                       AND json_extract(e2.extras,'$.cover') IS NOT NULL
                       AND json_extract(e2.extras,'$.cover') != ''
                     LIMIT 1) AS cover,
                  (SELECT MAX(i4.rating) FROM items i4
                     JOIN editions e4 ON e4.id = i4.edition_id
                     WHERE e4.work_id = w.id) AS rating
                FROM works w
                JOIN editions e ON e.work_id = w.id
                JOIN items i ON i.edition_id = e.id
                JOIN purchases p ON p.id = i.purchase_id
                JOIN stores s ON s.id = p.store_id
                """
            // extras (cupom, jogo, previa, revista) ficam so na secao Extras
            var conds: [String] = ["NOT \(Self.extrasSQL(item: "i"))"]
            var args: [any DatabaseValueConvertible?] = []
            if let q = Self.ftsQuery(search) {
                conds.append("i.id IN (SELECT rowid FROM books_fts WHERE books_fts MATCH ?)")
                args.append(q)
            }
            if let format {
                conds.append("""
                    EXISTS (SELECT 1 FROM downloads d2
                            WHERE d2.item_id = i.id AND d2.format = ?)
                    """)
                args.append(format)
            }
            if publisherIsNull {
                conds.append("""
                    COALESCE(e.publisher,
                             json_extract(i.extras,'$.payee')) IS NULL
                    """)
            } else if let publisherVals, !publisherVals.isEmpty {
                conds.append("""
                    COALESCE(e.publisher,
                        json_extract(i.extras,'$.payee'))
                        IN (\(publisherVals.map { _ in "?" }.joined(separator: ",")))
                    """)
                args.append(contentsOf: publisherVals.map { $0 as (any DatabaseValueConvertible)? })
            }
            if let year {
                conds.append("substr(p.purchased_at,1,4) = ?")
                args.append(year)
            }
            if let pubYear {
                conds.append("substr(e.pub_date,1,4) = ?")
                args.append(pubYear)
            }
            if let author {
                // nome exato via join — o phrase FTS dependia do índice
                // estar reconstruído e casava prefixo, não igualdade
                conds.append("""
                    EXISTS (SELECT 1 FROM work_authors wa2
                            JOIN authors a2 ON a2.id = wa2.author_id
                            WHERE wa2.work_id = w.id AND a2.name = ?)
                    """)
                args.append(author)
            }
            if let store {
                conds.append("s.name = ?")
                args.append(store)
            }
            if !conds.isEmpty { sql += " WHERE " + conds.joined(separator: " AND ") }
            sql += " GROUP BY w.id"
            // na obra inteira (nao so nas copias que passaram nos filtros)
            // expressao explicita: "rating" no HAVING resolve para
            // items.rating de uma copia qualquer, nao para o apelido
            if let c = Self.ratingCondition(minRating, column: """
                (SELECT MAX(i5.rating) FROM items i5
                   JOIN editions e5 ON e5.id = i5.edition_id
                   WHERE e5.work_id = w.id)
                """) { sql += " HAVING \(c)" }
            switch sort {
            case .rating:
                sql += " ORDER BY rating IS NULL, rating DESC, w.title COLLATE NOCASE"
            case .title:
                sql += " ORDER BY w.title COLLATE NOCASE"
            case .author:
                sql += """
                     ORDER BY authors IS NULL, authors COLLATE NOCASE,
                         w.title
                    """
            case .pubYear:
                sql += """
                     ORDER BY MIN(substr(e.pub_date,1,4)) IS NULL,
                         MIN(substr(e.pub_date,1,4)) DESC, w.title
                    """
            case .recent:
                sql += " ORDER BY MAX(p.purchased_at) DESC, w.title"
            case .publisher:
                sql += """
                     ORDER BY publisher IS NULL, publisher COLLATE NOCASE,
                         w.title
                    """
            case .copies:
                sql += " ORDER BY copies DESC, w.title"
            }
            return try WorkRow.fetchAll(d, sql: sql, arguments: StatementArguments(args))
        }
    }

    public func copiesOfWork(_ workId: Int64) throws -> [CopyRow] {
        try db.read { d in
            try CopyRow.fetchAll(d, sql: """
                SELECT i.id, i.remote_name, i.edition_id,
                       p.title AS bundle, p.purchased_at,
                       e.publisher, e.isbn13, e.pub_date
                FROM items i
                JOIN editions e ON e.id = i.edition_id
                JOIN purchases p ON p.id = i.purchase_id
                WHERE e.work_id = ?
                ORDER BY i.remote_name
                """, arguments: [workId])
        }
    }

    /// Campos da obra que so `from` tem passam para `into` (nao sobrescreve).
    static func fillMissingWorkFields(_ d: Database, from: Int64, into: Int64) throws {
        try d.execute(sql: """
            UPDATE works SET
              subtitle = COALESCE(NULLIF(subtitle,''),
                    (SELECT subtitle FROM works WHERE id=?)),
              language = COALESCE(NULLIF(language,''),
                    (SELECT language FROM works WHERE id=?)),
              description = COALESCE(NULLIF(description,''),
                    (SELECT description FROM works WHERE id=?)),
              extras = COALESCE(extras,
                    (SELECT extras FROM works WHERE id=?))
            WHERE id = ?
            """, arguments: [from, from, from, from, into])
    }

    /// A obra `from` vai ser podada (ficou sem edicao): o que so ela tinha
    /// (sinopse, subtitulo, idioma, autores, serie, o que as fontes disseram)
    /// passa para `into` — so onde o destino nao tem.
    static func absorbWork(_ d: Database, from: Int64, into: Int64) throws {
        try fillMissingWorkFields(d, from: from, into: into)
        try moveWorkCandidates(d, from: from, into: into)
        try d.execute(sql: """
            INSERT OR IGNORE INTO work_authors(work_id,author_id,role,position)
            SELECT ?, author_id, role, position FROM work_authors
            WHERE work_id=? AND NOT EXISTS (SELECT 1 FROM work_authors WHERE work_id=?)
            """, arguments: [into, from, into])
        try d.execute(sql: """
            INSERT OR IGNORE INTO work_series(work_id,series_id,volume)
            SELECT ?, series_id, volume FROM work_series
            WHERE work_id=? AND NOT EXISTS (SELECT 1 FROM work_series WHERE work_id=?)
            """, arguments: [into, from, into])
    }

    /// O que as fontes disseram da obra que vai sumir passa pra que fica
    /// (o destino vence em conflito); senao o voto se perdia e a marca de
    /// "corroborado ha menos de 90 dias" impedia buscar de novo.
    static func moveWorkCandidates(_ d: Database, from: Int64, into: Int64) throws {
        try d.execute(sql: """
            INSERT OR IGNORE INTO field_candidates(subject, subject_id, field, source, value, at)
            SELECT subject, ?, field, source, value, at FROM field_candidates
            WHERE subject = 'work' AND subject_id = ?
            """, arguments: [into, from])
        try d.execute(sql: "DELETE FROM field_candidates WHERE subject = 'work' AND subject_id = ?",
                      arguments: [from])
    }

    /// Absorve `from` em `into`: edições, autores e séries migram; work origem some.
    /// Campos que só a origem tinha (descrição, subtítulo, idioma, extras)
    /// migram ANTES do delete — mesclar não pode perder metadados.
    public func mergeWork(from: Int64, into: Int64) throws {
        try db.write { d in
            // copia de campos (sinopse/autores de uma fonte qualquer), nao
            // digitacao: "manual" valia 100 e congelava o valor pra sempre
            try Self.setSource(d, "mescla (cópia)")
            try Self.fillMissingWorkFields(d, from: from, into: into)
            try Self.moveWorkCandidates(d, from: from, into: into)
            try d.execute(sql: "UPDATE editions SET work_id=? WHERE work_id=?",
                          arguments: [into, from])
            try d.execute(sql: """
                INSERT OR IGNORE INTO work_authors(work_id,author_id,role,position)
                SELECT ?, author_id, role, position FROM work_authors WHERE work_id=?
                """, arguments: [into, from])
            try d.execute(sql: "DELETE FROM work_authors WHERE work_id=?", arguments: [from])
            try d.execute(sql: """
                INSERT OR IGNORE INTO work_series(work_id,series_id,volume)
                SELECT ?, series_id, volume FROM work_series WHERE work_id=?
                """, arguments: [into, from])
            try d.execute(sql: "DELETE FROM work_series WHERE work_id=?", arguments: [from])
            try d.execute(sql: "DELETE FROM works WHERE id=?", arguments: [from])
        }
        try rebuildFTS()
    }

    /// Religa a cópia a outra obra — corrige dedup errado sem mandar o
    /// item de volta pra fila de enriquecimento. Quando a edição só tem
    /// esta cópia, ela migra INTEIRA (metadados preservados); compartilhada,
    /// a cópia aponta pra primeira edição do destino. Órfãos são podados.
    public func moveItemToWork(_ itemId: Int64, workId: Int64) throws {
        try db.write { d in
            try Self.setSource(d, "mescla (cópia)")
            let eid = try Int64.fetchOne(d, sql:
                "SELECT edition_id FROM items WHERE id=?", arguments: [itemId])
            // try (nao try?): contagem que falhava virava 0 e a edicao
            // COMPARTILHADA migrava inteira, levando as outras copias junto
            let users = try eid.flatMap {
                try Int.fetchOne(d, sql:
                    "SELECT COUNT(*) FROM items WHERE edition_id=?",
                    arguments: [$0])
            } ?? 0
            if let eid, users <= 1 {
                let source = try Int64.fetchOne(d, sql: "SELECT work_id FROM editions WHERE id=?",
                                                arguments: [eid])
                try d.execute(sql: "UPDATE editions SET work_id=? WHERE id=?",
                              arguments: [workId, eid])
                // a obra de origem ficou sem edicao e a poda vai apaga-la:
                // o que so ela tinha (sinopse, subtitulo, autores, serie)
                // passa antes para o destino — so onde o destino nao tem
                if let source, source != workId, try Int.fetchOne(d, sql:
                    "SELECT count(*) FROM editions WHERE work_id=?", arguments: [source]) == 0 {
                    try Self.absorbWork(d, from: source, into: workId)
                }
            } else {
                guard let target = try Int64.fetchOne(d, sql: """
                        SELECT id FROM editions WHERE work_id=? ORDER BY id LIMIT 1
                        """, arguments: [workId]) else { return }
                try d.execute(sql: "UPDATE items SET edition_id=? WHERE id=?",
                              arguments: [target, itemId])
            }
            try Self.pruneOrphans(d)
        }
        try rebuildFTS()
    }

    /// Tira o item da edição — volta para a fila de enriquecimento.
    /// Edição/obra que ficarem sem nenhum item são podadas.
    public func unlinkItem(_ itemId: Int64) throws {
        try db.write { d in
            try Self.setSource(d, "mescla manual")
            try d.execute(sql: "UPDATE items SET edition_id=NULL WHERE id=?",
                          arguments: [itemId])
            try Self.pruneOrphans(d)
        }
        try rebuildFTS()
    }

    /// Edita título e autores de uma obra — correção manual de dedup.
    /// Autores vazios na lista limpam os vínculos; título vazio é ignorado.
    public func updateWork(_ id: Int64, title: String, authors: [String]) throws {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        // uma transacao so — falha no meio nao deixa a obra sem autores
        try db.write { d in
            try Self.setSource(d, "mescla manual")
            if !t.isEmpty {
                try d.execute(sql: "UPDATE works SET title=? WHERE id=?",
                              arguments: [t, id])
            }
            try d.execute(sql: """
                DELETE FROM work_authors WHERE work_id=? AND role='author'
                """, arguments: [id])
            for (i, name) in authors
                .map({ $0.trimmingCharacters(in: .whitespaces) })
                .filter({ !$0.isEmpty }).enumerated() {
                try d.execute(sql: "INSERT OR IGNORE INTO authors(name) VALUES(?)",
                              arguments: [name])
                let aid = try Int64.fetchOne(d, sql:
                    "SELECT id FROM authors WHERE name=?", arguments: [name])!
                try d.execute(sql: """
                    INSERT INTO work_authors(work_id,author_id,role,position)
                    VALUES(?,?,'author',?)
                    ON CONFLICT(work_id,author_id,role)
                    DO UPDATE SET position=excluded.position
                    """, arguments: [id, aid, i])
            }
        }
        try rebuildFTS()
    }

    /// Define coleção/série de uma obra; nome vazio remove todas.
    public func assignSeries(workId: Int64, name: String, volume: String? = nil) throws {
        try db.write { d in
            try Self.setSource(d, "mescla manual")
            let trimmed = name.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                try d.execute(sql: "DELETE FROM work_series WHERE work_id=?",
                              arguments: [workId])
            } else {
                try d.execute(sql: "INSERT OR IGNORE INTO series(name) VALUES(?)",
                              arguments: [trimmed])
                try d.execute(sql: """
                    INSERT INTO work_series(work_id,series_id,volume)
                    SELECT ?, id, ? FROM series WHERE name=?
                    ON CONFLICT(work_id,series_id) DO UPDATE SET volume=excluded.volume
                    """, arguments: [workId, volume, trimmed])
            }
        }
        try rebuildFTS()
    }

    /// Nome e volume das séries da obra — o GROUP_CONCAT da listagem não
    /// carrega o volume; sem isso salvar a série apagava o volume guardado.
    public func workSeries(_ workId: Int64) throws -> [(name: String, volume: String?)] {
        try db.read { d in
            try Row.fetchAll(d, sql: """
                SELECT s.name, ws.volume FROM work_series ws
                JOIN series s ON s.id = ws.series_id WHERE ws.work_id=?
                """, arguments: [workId])
            .map { ($0["name"] as String, $0["volume"] as String?) }
        }
    }

    public func allSeries() throws -> [String] {
        try db.read { d in
            try String.fetchAll(d, sql: "SELECT name FROM series ORDER BY name")
        }
    }
}
