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
    public var totalWorks = 0
    public var totalDownloads = 0
    public var totalBytes: Int64 = 0
    /// Obras ainda sem sinopse — cobertura de metadados, não só a fila
    /// de pendência (que conta só sem-edição/esqueléticas).
    public var worksWithoutDescription = 0
    /// Saude da biblioteca — as mesmas lacunas da auditoria manual,
    /// sempre visiveis (Estatisticas) em vez de descobertas por acaso.
    public var worksWithoutAuthor = 0
    /// Livros so com o titulo do Humble (nenhuma fonte identificou ainda).
    public var skeletons = 0
    public var editionsWithoutCover = 0
    /// Itens do Humble que nao sao livro (jogo, oferta) — fora da fila.
    public var nonBooks = 0
}

extension LibraryDatabase {
    public func stats() throws -> LibraryStats {
        try db.read { d in
            var s = LibraryStats()
            s.purchasesPerYear = try StatPoint.fetchAll(d, sql: """
                SELECT substr(purchased_at,1,4) AS label, COUNT(*) AS value
                FROM purchases WHERE purchased_at IS NOT NULL
                GROUP BY label ORDER BY label
                """)
            // gasto por ano POR moeda — somar BRL+USD como se fosse USD
            // inflava o gráfico. Sufixo vai SEMPRE que a moeda é conhecida:
            // um ano só-BRL exibia "2020" e tooltip/anotação assumiam USD.
            s.spendPerYear = try StatPoint.fetchAll(d, sql: """
                SELECT substr(purchased_at,1,4) ||
                    CASE WHEN currency IS NOT NULL
                         THEN ' ' || currency ELSE '' END AS label,
                    COALESCE(SUM(total_cents),0)/100.0 AS value
                FROM purchases WHERE purchased_at IS NOT NULL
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
                .prefix(15).map { $0 }
            // conta LIVROS (items), não obras — o clique filtra a lista de
            // itens e a contagem precisa bater com o que aparece lá
            s.itemsPerAuthor = try StatPoint.fetchAll(d, sql: """
                SELECT a.name AS label, COUNT(i.id) AS value
                FROM authors a
                JOIN work_authors wa ON wa.author_id = a.id
                JOIN editions e ON e.work_id = wa.work_id
                JOIN items i ON i.edition_id = e.id
                GROUP BY a.id ORDER BY value DESC, label LIMIT 12
                """)
            s.editionsPerPubYear = try StatPoint.fetchAll(d, sql: """
                SELECT substr(pub_date,1,4) AS label, COUNT(DISTINCT id) AS value
                FROM editions
                WHERE pub_date IS NOT NULL
                  AND substr(pub_date,1,4) GLOB '[0-9][0-9][0-9][0-9]'
                GROUP BY label ORDER BY label
                """)
            s.filesPerFormat = try StatPoint.fetchAll(d, sql: """
                SELECT format AS label, COUNT(*) AS value FROM downloads
                GROUP BY format ORDER BY value DESC
                """)
            s.itemsPerStore = try StatPoint.fetchAll(d, sql: """
                SELECT s.name AS label, COUNT(i.id) AS value
                FROM items i
                JOIN purchases p ON p.id = i.purchase_id
                JOIN stores s ON s.id = p.store_id
                GROUP BY s.name ORDER BY value DESC, label
                """)
            s.totalPurchases = try Int.fetchOne(d, sql: "SELECT COUNT(*) FROM purchases") ?? 0
            s.totalItems = try Int.fetchOne(d, sql: "SELECT COUNT(*) FROM items") ?? 0
            s.totalWorks = try Int.fetchOne(d, sql: "SELECT COUNT(*) FROM works") ?? 0
            s.totalDownloads = try Int.fetchOne(d, sql: "SELECT COUNT(*) FROM downloads") ?? 0
            s.totalBytes = try Int64.fetchOne(d,
                sql: "SELECT COALESCE(SUM(size_bytes),0) FROM downloads") ?? 0
            s.worksWithoutDescription = try Int.fetchOne(d, sql: """
                SELECT COUNT(*) FROM works WHERE COALESCE(description,'') = ''
                """) ?? 0
            s.worksWithoutAuthor = try Int.fetchOne(d, sql: """
                SELECT COUNT(*) FROM works w WHERE NOT EXISTS
                    (SELECT 1 FROM work_authors wa WHERE wa.work_id = w.id)
                """) ?? 0
            s.skeletons = try Int.fetchOne(d, sql: """
                SELECT COUNT(*) FROM editions
                WHERE json_extract(extras,'$.skeleton') = 1
                """) ?? 0
            s.editionsWithoutCover = try Int.fetchOne(d, sql: """
                SELECT COUNT(*) FROM editions e WHERE NOT EXISTS
                    (SELECT 1 FROM edition_covers c WHERE c.edition_id = e.id)
                """) ?? 0
            s.nonBooks = try Int.fetchOne(d, sql: """
                SELECT COUNT(*) FROM items i WHERE NOT \(Self.isBookSQL(item: "i"))
                """) ?? 0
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
