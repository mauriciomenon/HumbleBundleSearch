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

    // MARK: - origem dos dados para a tela

    /// Nome legivel de uma fonte gravada ("google_books" → "Google Books").
    static func sourceName(_ s: String) -> String {
        switch s.lowercased() {
        case "google_books": return "Google Books"
        case "openlibrary": return "OpenLibrary"
        case "amazon": return "Amazon"
        case "apple_books": return "Apple Books"
        case "humble", "humble_payload": return "Loja (Humble)"
        case "brasilapi:cbl": return "CBL (ISBN Brasil)"
        case "csv": return "CSV importado"
        case "arquivo", "book": return "Arquivo do livro"
        case "página da editora", "pagina da editora": return "Página da editora"
        default:
            if s.lowercased().hasPrefix("brasilapi") { return "BrasilAPI" }
            if s.lowercased().hasPrefix("repair") { return "Reparo" }
            return s
        }
    }

    /// "anterior (openlibrary)" → "openlibrary"; outra fonte → nil.
    static func legacyInner(_ source: String) -> String? {
        let l = source.lowercased()
        guard l.hasPrefix("anterior ("), l.hasSuffix(")") else { return nil }
        return String(source.dropFirst("anterior (".count).dropLast())
    }

    /// "2026-10-11 04:43:30" → "11/10/2026".
    static func brDate(_ at: String) -> String {
        let p = at.prefix(10).split(separator: "-")
        return p.count == 3 ? "\(p[2])/\(p[1])/\(p[0])" : String(at.prefix(10))
    }

    /// Data mostrada na origem. Valor "anterior": a data gravada e a da
    /// migracao que criou o registro por campo — o valor ja existia ANTES
    /// dela (limite verdadeiro, nao invencao). Se a mesma fonte devolveu o
    /// mesmo valor depois (field_candidates), essa data e a confirmacao.
    static func atLabel(source: String, at: String, field: Refinement.Field?, current: String?,
                        candidate: (value: String, at: String)?) -> String {
        guard legacyInner(source) != nil else { return brDate(at) }
        if let cand = candidate, let current,
           field.map({ Refinement.same($0, current, cand.value) }) ?? (cand.value == current) {
            return "confirmado em \(brDate(cand.at))"
        }
        return "antes de \(brDate(at))"
    }

    /// Texto da origem que o usuario entende, sem os rotulos internos:
    /// "anterior (openlibrary)" = valor gravado antes de existir o registro
    /// por fonte; "refinado: a+b" = escolhido por concordancia entre fontes.
    public static func sourceLabel(_ raw: String) -> String {
        let s = raw.trimmingCharacters(in: .whitespaces)
        let l = s.lowercased()
        if l.hasPrefix("mescla") { return "Copiado de outra obra (mescla)" }
        if l.contains("manual") { return "Editado por você" }
        if l == "desconhecida" || l.isEmpty { return "origem não registrada" }
        if l.hasPrefix("anterior (") {
            // a data vem a parte (atLabel): "antes de …" / "confirmado em …"
            return sourceName(String(s.dropFirst("anterior (".count).dropLast()))
        }
        if l.hasPrefix("refinado: ") {
            let parts = s.dropFirst("refinado: ".count).split(separator: "+").map { part -> String in
                let p = part.trimmingCharacters(in: .whitespaces)
                if p.lowercased().hasPrefix("anterior (") {
                    return sourceName(String(p.dropFirst("anterior (".count).dropLast())) + " (antigo)"
                }
                return sourceName(p)
            }
            return parts.count > 1 ? parts.joined(separator: " + ") + " — concordam"
                                    : "\(parts.first ?? s) — conferido"
        }
        return sourceName(s)
    }

    /// Campos do livro, na ordem da tela: valor ATUAL (nil = sem dados), de
    /// onde veio e o que as outras fontes disseram de diferente. Todos os
    /// campos aparecem, mesmo vazios.
    public func provenance(itemId: Int64) throws -> [FieldProvenance] {
        try db.read { d in
            let row = try Row.fetchOne(d, sql: """
                SELECT e.id AS eid, w.id AS wid, w.title, w.subtitle, w.description,
                       e.publisher, e.pub_date, e.pages, e.isbn13, e.isbn10, e.language, e.place,
                       json_extract(e.extras,'$.cover') AS cover,
                       (SELECT group_concat(name, '; ') FROM (
                            SELECT a.name FROM work_authors wa JOIN authors a ON a.id = wa.author_id
                            WHERE wa.work_id = w.id AND wa.role = 'author' ORDER BY wa.position)) AS authors
                FROM items i LEFT JOIN editions e ON e.id = i.edition_id
                LEFT JOIN works w ON w.id = e.work_id WHERE i.id = ?
                """, arguments: [itemId])
            let eid: Int64? = row.flatMap { $0["eid"] }, wid: Int64? = row.flatMap { $0["wid"] }
            func s(_ k: String) -> String? {
                let v = (row.flatMap { $0[k] as String? })?.trimmingCharacters(in: .whitespacesAndNewlines)
                return v?.isEmpty == false ? v : nil
            }
            let current: [(label: String, key: String, value: String?)] = [
                ("Título", "título", s("title")), ("Subtítulo", "subtítulo", s("subtitle")),
                ("Autores", "autor", s("authors")), ("Editora", "editora", s("publisher").map(canonicalPublisher)),
                ("Publicação", "ano", s("pub_date")),
                ("Páginas", "páginas", (row.flatMap { $0["pages"] as Int? }).map(String.init)),
                ("ISBN-13", "isbn13", s("isbn13")), ("ISBN-10", "isbn10", s("isbn10")),
                ("Idioma", "idioma", s("language")), ("Local", "local", s("place")),
                ("Sinopse", "sinopse", s("description").map { $0.count > 110 ? String($0.prefix(110)) + "…" : $0 }),
                // capa tirada do arquivo (book://) / escolhida do disco
                // (custom://) nao tem site: diz de onde veio
                ("Capa", "capa", s("cover").flatMap { c -> String? in
                    let u = URL(string: c)
                    switch u?.scheme {
                    case "book": return "imagem do próprio arquivo"
                    case "custom": return "imagem escolhida por você"
                    default: return u?.host
                    }
                } ?? s("cover")),
            ]
            var src: [String: (String, String)] = [:]   // campo → (fonte, data)
            var cands: [String: [(String, String)]] = [:]
            var candAt: [String: [String: (value: String, at: String)]] = [:] // campo → fonte → (valor, data)
            for (subject, id) in [("edition", eid), ("work", wid)] {
                guard let id else { continue }
                for r in try Row.fetchAll(d, sql: "SELECT field, source, at FROM field_sources WHERE subject = ? AND subject_id = ?",
                                          arguments: [subject, id]) {
                    src[r["field"]] = (r["source"], r["at"])
                }
                for r in try Row.fetchAll(d, sql: "SELECT field, source, value, at FROM field_candidates WHERE subject = ? AND subject_id = ?",
                                          arguments: [subject, id]) {
                    cands[r["field"] as String, default: []].append((r["source"], r["value"]))
                    candAt[r["field"] as String, default: [:]][(r["source"] as String).lowercased()] = (r["value"], r["at"])
                }
            }
            return current.map { c in
                let f = Refinement.Field(rawValue: c.key)
                var others: [FieldProvenance.Other] = []
                if let f, f != .description, let cur = c.value {
                    // valor completo p/ comparar (nao o truncado da tela)
                    let curRaw = f == .authors ? String(decoding: (try? JSONEncoder().encode(
                        (c.value ?? "").components(separatedBy: "; "))) ?? Data(), as: UTF8.self) : cur
                    let fresh = Set((cands[c.key] ?? []).map { $0.0.lowercased() }.filter { !$0.hasPrefix("anterior (") })
                    for (source, value) in cands[c.key] ?? [] where !Refinement.same(f, curRaw, value) {
                        let l = source.lowercased()
                        if l.hasPrefix("anterior ("), fresh.contains(String(l.dropFirst(10).dropLast())) { continue }
                        let shown = f == .authors ? Refinement.authorList(value).joined(separator: "; ") : value
                        others.append(.init(source: Self.sourceName(source.hasPrefix("anterior (")
                            ? String(source.dropFirst(10).dropLast()) + " (antigo)" : source), value: shown))
                    }
                }
                let origin = src[c.key]
                var when: String?
                if let (source, at) = origin, c.value != nil {
                    when = Self.atLabel(source: source, at: at, field: f, current: c.value,
                                        candidate: candAt[c.key]?[Self.legacyInner(source)?.lowercased() ?? ""])
                }
                return FieldProvenance(field: c.label, value: c.value, source: c.value == nil ? nil : origin?.0,
                                       at: c.value == nil ? nil : origin?.1, atLabel: when, others: others)
            }
        }
    }
}

/// Uma linha da "Origem dos dados": campo, valor atual, de onde veio.
public struct FieldProvenance: Sendable, Identifiable, Equatable {
    public struct Other: Sendable, Equatable { public var source: String; public var value: String }
    public var id: String { field }
    public var field: String
    public var value: String?
    public var source: String?
    public var at: String?
    /// Data legivel e verdadeira: "12/10/2026"; valor antigo (gravado antes
    /// do registro por campo) = "antes de 11/10/2026", ou "confirmado em …"
    /// quando a mesma fonte repetiu o mesmo valor depois.
    public var atLabel: String?
    public var others: [Other]

    public init(field: String, value: String?, source: String?, at: String?,
                atLabel: String? = nil, others: [Other]) {
        self.field = field; self.value = value; self.source = source
        self.at = at; self.atLabel = atLabel; self.others = others
    }
}
