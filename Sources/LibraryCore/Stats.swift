import Foundation
import GRDB

public struct StatPoint: Decodable, FetchableRecord, Sendable, Equatable {
    public var label: String
    public var value: Double
    public init(label: String, value: Double) { self.label = label; self.value = value }
}

public struct LibraryStats: Sendable {
    public var purchasesPerYear: [StatPoint] = []
    public var spendPerYear: [StatPoint] = []
    public var itemsPerPublisher: [StatPoint] = []
    public var itemsPerAuthor: [StatPoint] = []
    public var editionsPerPubYear: [StatPoint] = []
    public var filesPerFormat: [StatPoint] = []
    public var itemsPerStore: [StatPoint] = []
    public var totalPurchases = 0
    public var totalItems = 0
    /// Itens da secao Extras (fora de toda contagem de livros).
    public var totalExtras = 0
    public var totalWorks = 0
    /// Selo da barra lateral "Livros (Obras)": mesma contagem da lista.
    public var worksListed = 0
    public var totalDownloads = 0
    public var totalBytes: Int64 = 0
    /// Saude da biblioteca: livros por lacuna (ver `HealthGap`).
    public var health: [HealthGap: Int] = [:]
}

/// Lacuna de metadado contada POR LIVRO (item) — a mesma unidade do card
/// "Livros", e cada livro da lista abre direto. Jogo/oferta so entra em
/// `.nonBook`: "jogo sem autor" era ruido nas outras contagens.
public enum HealthGap: String, CaseIterable, Sendable {
    case noTitle, noAuthor, noYear, noPublisher, noDescription
    case skeleton, noCover, nonBook

    /// Condicao sobre `i` (items), `e` (editions) e `w` (works), ambos
    /// LEFT JOIN — livro sem edicao conta como sem todos os metadados.
    var condition: String {
        // extras (cupom, jogo, previa, revista) nao sao lacuna da biblioteca:
        // contam so em `.nonBook`, que aponta para a secao Extras
        let book = "NOT \(LibraryDatabase.extrasSQL(item: "i"))"
        let gap: String
        switch self {
        case .noTitle: gap = "COALESCE(TRIM(w.title),'') = ''"
        case .noAuthor: gap = """
            NOT EXISTS (SELECT 1 FROM work_authors wa WHERE wa.work_id = w.id)
            """
        case .noYear: gap = "COALESCE(TRIM(e.pub_date),'') = ''"
        case .noPublisher: gap = "COALESCE(TRIM(e.publisher),'') = ''"
        case .noDescription: gap = "COALESCE(w.description,'') = ''"
        case .skeleton: gap = "COALESCE(json_extract(e.extras,'$.skeleton'),0) = 1"
        case .noCover: gap = """
            NOT EXISTS (SELECT 1 FROM edition_covers c WHERE c.edition_id = e.id)
            """
        case .nonBook: return "NOT \(book)"
        }
        return "(\(book) AND \(gap))"
    }

    static let from = """
        FROM items i LEFT JOIN editions e ON e.id = i.edition_id
        LEFT JOIN works w ON w.id = e.work_id
        """
    /// Mesmo livro em dois bundles = uma linha (a obra); sem obra, o item.
    static let key = "COALESCE(e.work_id, -i.id)"
}

public struct HealthBook: Sendable, Identifiable, Equatable {
    public var id: Int64
    public var title: String
}

extension LibraryDatabase {
    /// Livros com a lacuna, por titulo. `limit` cresce de 12 em 12 na UI.
    public func healthBooks(_ gap: HealthGap, limit: Int) throws -> [HealthBook] {
        try db.read { d in
            try Row.fetchAll(d, sql: """
                SELECT MIN(i.id) AS id,
                       COALESCE(NULLIF(TRIM(w.title),''), i.remote_name) AS t
                \(HealthGap.from) WHERE \(gap.condition)
                GROUP BY \(HealthGap.key)
                ORDER BY t COLLATE NOCASE, id LIMIT ?
                """, arguments: [limit])
            .map { HealthBook(id: $0["id"], title: $0["t"]) }
        }
    }
}

extension LibraryDatabase {
    public func stats() throws -> LibraryStats {
        try db.read { d in
            var s = LibraryStats()
            // livros (itens) por ano de compra: o clique abre a lista de
            // livros daquele ano — contar compras (12) abria 300 linhas
            s.purchasesPerYear = try StatPoint.fetchAll(d, sql: """
                SELECT substr(p.purchased_at,1,4) AS label, COUNT(i.id) AS value
                FROM purchases p JOIN items i ON i.purchase_id = p.id
                WHERE p.purchased_at IS NOT NULL
                GROUP BY label ORDER BY label
                """)
            // gasto por ano POR moeda — somar BRL+USD como se fosse USD
            // inflava o gráfico. Sufixo vai SEMPRE que a moeda é conhecida:
            // um ano só-BRL exibia "2020" e tooltip/anotação assumiam USD.
            // Preco desconhecido (total_cents NULL) nao e zero: nao entra.
            s.spendPerYear = try StatPoint.fetchAll(d, sql: """
                SELECT substr(purchased_at,1,4) ||
                    CASE WHEN currency IS NOT NULL
                         THEN ' ' || currency ELSE '' END AS label,
                    COALESCE(SUM(total_cents),0)/100.0 AS value
                FROM purchases WHERE purchased_at IS NOT NULL
                  AND total_cents IS NOT NULL
                GROUP BY substr(purchased_at,1,4), currency
                ORDER BY label
                """)
            // sentinel compartilhado com o picker de editoras — um lugar só
            let rawPublishers = try StatPoint.fetchAll(d, sql: """
                SELECT COALESCE(e.publisher, json_extract(i.extras,'$.payee'),
                       '\(LibraryDatabase.noPublisherLabel)') AS label,
                       COUNT(*) AS value
                FROM items i LEFT JOIN editions e ON e.id = i.edition_id
                GROUP BY label
                """)
            // variantes da mesma editora ("O'Reilly" vs "O'Reilly Media") somam junto
            var merged: [String: Double] = [:]
            for p in rawPublishers {
                guard publisherLabelIsValid(p.label) else { continue }
                merged[canonicalPublisher(
                    p.label.trimmingCharacters(in: .whitespaces)),
                    default: 0] += p.value
            }
            s.itemsPerPublisher = merged
                .map { StatPoint(label: $0.key, value: $0.value) }
                .sorted { $0.value == $1.value ? $0.label < $1.label
                                               : $0.value > $1.value }
            // conta LIVROS (items), não obras — o clique filtra a lista de
            // itens e a contagem precisa bater com o que aparece lá
            s.itemsPerAuthor = try StatPoint.fetchAll(d, sql: """
                SELECT a.name AS label, COUNT(i.id) AS value
                FROM authors a
                JOIN work_authors wa ON wa.author_id = a.id
                JOIN editions e ON e.work_id = wa.work_id
                JOIN items i ON i.edition_id = e.id
                GROUP BY a.id ORDER BY value DESC, label
                """)
            s.editionsPerPubYear = try StatPoint.fetchAll(d, sql: """
                -- livros (itens), a mesma unidade da lista que o clique abre;
                -- edicao sem copia nao conta
                SELECT substr(e.pub_date,1,4) AS label, COUNT(i.id) AS value
                FROM items i JOIN editions e ON e.id = i.edition_id
                WHERE e.pub_date IS NOT NULL
                  AND substr(e.pub_date,1,4) GLOB '[0-9][0-9][0-9][0-9]'
                GROUP BY label ORDER BY label
                """)
            // extras (cupom, jogo, previa, revista) nao contam como livro
            let lib = "NOT \(LibraryDatabase.extrasSQL(item: "i"))"
            // "pdf 2" junta com "pdf" via baseFormat; extras ficam de fora
            // conta LIVROS por formato (o clique lista livros): um livro com
            // "pdf" e "pdf 2" conta 1 no PDF, nao 2
            let pairs = try Row.fetchAll(d, sql: """
                SELECT DISTINCT d.item_id AS item, d.format AS format
                FROM downloads d JOIN items i ON i.id = d.item_id
                WHERE \(lib)
                """)
            var fmtItems: [String: Set<Int64>] = [:]
            for r in pairs {
                let f: String = r["format"]
                fmtItems[LibraryDatabase.baseFormat(f).lowercased(), default: []].insert(r["item"])
            }
            s.filesPerFormat = fmtItems
                .map { StatPoint(label: $0.key, value: Double($0.value.count)) }
                .sorted { $0.value == $1.value ? $0.label < $1.label : $0.value > $1.value }
            s.itemsPerStore = try StatPoint.fetchAll(d, sql: """
                SELECT s.name AS label, COUNT(i.id) AS value
                FROM items i
                JOIN purchases p ON p.id = i.purchase_id
                JOIN stores s ON s.id = p.store_id
                WHERE \(lib)
                GROUP BY s.name ORDER BY value DESC, label
                """)
            s.totalPurchases = try Int.fetchOne(d, sql: "SELECT COUNT(*) FROM purchases") ?? 0
            s.totalItems = try Int.fetchOne(d, sql: "SELECT COUNT(*) FROM items i WHERE \(lib)") ?? 0
            s.totalExtras = try Int.fetchOne(d, sql: """
                SELECT COUNT(*) FROM items i WHERE \(LibraryDatabase.extrasSQL(item: "i"))
                """) ?? 0
            // mesma unidade da Pesquisa e da saude: obra com copia, e livro
            // ainda sem edicao conta como obra propria (obra sem copia nao)
            s.totalWorks = try Int.fetchOne(d, sql: """
                SELECT COUNT(DISTINCT COALESCE(e.work_id, -i.id))
                FROM items i LEFT JOIN editions e ON e.id = i.edition_id WHERE \(lib)
                """) ?? 0
            // o que a lista "Livros (Obras)" mostra: so obras com edicao e copia
            s.worksListed = try Int.fetchOne(d, sql: """
                SELECT COUNT(DISTINCT e.work_id) FROM items i JOIN editions e ON e.id = i.edition_id
                WHERE \(lib)
                """) ?? 0
            s.totalDownloads = try Int.fetchOne(d, sql: "SELECT COUNT(*) FROM downloads") ?? 0
            s.totalBytes = try Int64.fetchOne(d,
                sql: "SELECT COALESCE(SUM(size_bytes),0) FROM downloads") ?? 0
            // uma passada so; conta livros distintos (como a lista)
            let gaps = HealthGap.allCases
            let cols = gaps.map {
                "COUNT(DISTINCT CASE WHEN \($0.condition) THEN \(HealthGap.key) END)"
            }
                .joined(separator: ", ")
            if let row = try Row.fetchOne(d, sql: "SELECT \(cols) \(HealthGap.from)") {
                for (k, g) in gaps.enumerated() { s.health[g] = row[k] }
            }
            return s
        }
    }
}

/// Editora só numérica/pontuada ("2023", "2019-03", "(2019)", "c2019")
/// nunca é editora de verdade — lixo de fonte externa não vira barra
/// nem opção de filtro.
public func publisherLabelIsValid(_ name: String) -> Bool {
    let t = name.trimmingCharacters(in: .whitespaces)
    guard !t.isEmpty, t != LibraryDatabase.noPublisherLabel else { return true }
    // "2023", "c2020, 2019", "3rd" — label só-numérico/código nunca é editora
    if t.range(of: #"^[cC]?[\d\s\-.(),&]+$"#,
               options: .regularExpression) != nil { return false }
    // "2024 Edition", "O'Reilly 2020" — ano NO FIM do nome é metadado
    // mal extraído. Ano no início pode ser nome real ("1984 Publishing"),
    // então só rejeita o sufixo.
    return t.range(of: #"\b(19|20)\d{2}[)\].,]*$"#,
                   options: .regularExpression) == nil
}

/// Agrupa variantes da mesma editora. Fontes diferentes trazem o nome legal
/// completo ("O'Reilly Media, Incorporated", "Wiley & Sons, Incorporated,
/// John", "de Gruyter GmbH, Walter") — alias por substring normalizada cobre
/// os grandes grupos; fallback tira sufixo corporativo.
public func canonicalPublisher(_ name: String) -> String {
    let n = name.folding(options: [.diacriticInsensitive, .caseInsensitive],
                         locale: nil)
        .lowercased()
        .replacingOccurrences(of: "'", with: "")
        .replacingOccurrences(of: "\u{2019}", with: "")
    // ordem importa: padrões de selo/grupo antes do genérico
    let aliases: [(String, String)] = [
        ("oreilly", "O'Reilly"),
        // selos O'Reilly (a Humble vende como O'Reilly)
        ("maker media", "O'Reilly"), ("make books", "O'Reilly"),
        ("make community", "O'Reilly"),
        ("packt", "Packt"), ("no starch", "No Starch Press"),
        ("manning", "Manning"), ("pragmatic", "Pragmatic Bookshelf"),
        ("sitepoint", "SitePoint"), ("leanpub", "Leanpub"),
        ("mit press", "MIT Press"), ("de gruyter", "de Gruyter"),
        ("casa do codigo", "Casa do Código"),
        // editoras brasileiras (Starlin Alta = razao social da Alta Books)
        ("novatec", "Novatec"), ("alta books", "Alta Books"),
        ("starlin alta", "Alta Books"), ("bookman", "Bookman"),
        // "erica" solto casaria "America": so com "editora"
        ("editora erica", "Érica"),
        ("wrox", "Wiley"), ("sybex", "Wiley"), ("for dummies", "Wiley"),
        ("wiley", "Wiley"),
        ("informit", "Pearson"), ("cisco press", "Pearson"),
        // com e sem hífen: "Addison Wesley Professional" ficava fora
        ("addison-wesley", "Pearson"), ("addison wesley", "Pearson"),
        ("que publishing", "Pearson"), ("pearson", "Pearson"),
        // selos Pearson (Microsoft Press é publicada/distribuída por ela)
        ("microsoft press", "Pearson"), ("sams", "Pearson"),
        ("prentice", "Pearson"), ("adobe press", "Pearson"),
        ("apress", "Apress"), ("springer", "Springer"),
        ("beammg", "BeamNG"), ("fanatical", "Fanatical"),
    ]
    for (pat, canon) in aliases where n.contains(pat) { return canon }
    if n.trimmingCharacters(in: .whitespaces) == "erica" { return "Érica" }
    var s = name.trimmingCharacters(in: .whitespaces)
    let suffixes = [" Media", " Publishing", " Publications", " Books",
                    " Press, Incorporated", ", Incorporated", ", Limited",
                    " GmbH", " L. P.", " Co.", " Inc.", " Inc", " LLC",
                    " Ltd.", " Ltd", ", LLC", ", Inc."]
    for suf in suffixes where s.hasSuffix(suf) {
        s = String(s.dropLast(suf.count))
        break
    }
    // se o strip devolve rótulo inválido ("1984 Publishing" → "1984"),
    // o nome original era mais certo
    return s.isEmpty || !publisherLabelIsValid(s) ? name : s
}
