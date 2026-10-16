import Foundation
import GRDB

public struct Store: Codable, FetchableRecord, MutablePersistableRecord, Sendable {
    public static let databaseTableName = "stores"
    public var id: Int64?
    public var name: String
    public var url: String?
    public var country: String?
    public init(id: Int64? = nil, name: String, url: String? = nil, country: String? = nil) {
        self.id = id; self.name = name; self.url = url; self.country = country
    }
    public static let databaseColumnDecodingStrategy = DatabaseColumnDecodingStrategy.convertFromSnakeCase
    public static let databaseColumnEncodingStrategy = DatabaseColumnEncodingStrategy.convertToSnakeCase
    public mutating func didInsert(_ inserted: InsertionSuccess) { id = inserted.rowID }
}

public struct Purchase: Codable, FetchableRecord, MutablePersistableRecord, Sendable {
    public static let databaseTableName = "purchases"
    public var id: Int64?
    public var storeId: Int64
    public var remoteKey: String
    public var title: String
    public var purchasedAt: String?
    public var totalCents: Int?
    public var currency: String?
    public var remotePayload: String?
    public var syncedAt: String?
    public var extras: String?
    public init(id: Int64? = nil, storeId: Int64, remoteKey: String, title: String,
                purchasedAt: String? = nil, totalCents: Int? = nil, currency: String? = nil,
                remotePayload: String? = nil, syncedAt: String? = nil, extras: String? = nil) {
        self.id = id; self.storeId = storeId; self.remoteKey = remoteKey; self.title = title
        self.purchasedAt = purchasedAt; self.totalCents = totalCents; self.currency = currency
        self.remotePayload = remotePayload; self.syncedAt = syncedAt; self.extras = extras
    }
    public static let databaseColumnDecodingStrategy = DatabaseColumnDecodingStrategy.convertFromSnakeCase
    public static let databaseColumnEncodingStrategy = DatabaseColumnEncodingStrategy.convertToSnakeCase
    public mutating func didInsert(_ inserted: InsertionSuccess) { id = inserted.rowID }
}

public struct Item: Codable, FetchableRecord, MutablePersistableRecord, Sendable {
    public static let databaseTableName = "items"
    public var id: Int64?
    public var purchaseId: Int64
    public var editionId: Int64?
    public var remoteName: String
    public var machineName: String
    public var extras: String?
    public init(id: Int64? = nil, purchaseId: Int64, editionId: Int64? = nil,
                remoteName: String, machineName: String = "", extras: String? = nil) {
        self.id = id; self.purchaseId = purchaseId; self.editionId = editionId
        self.remoteName = remoteName; self.machineName = machineName; self.extras = extras
    }
    public static let databaseColumnDecodingStrategy = DatabaseColumnDecodingStrategy.convertFromSnakeCase
    public static let databaseColumnEncodingStrategy = DatabaseColumnEncodingStrategy.convertToSnakeCase
    public mutating func didInsert(_ inserted: InsertionSuccess) { id = inserted.rowID }
}

public struct Download: Codable, FetchableRecord, MutablePersistableRecord, Sendable {
    public static let databaseTableName = "downloads"
    public var id: Int64?
    public var itemId: Int64
    public var format: String
    public var sizeBytes: Int64?
    public var url: String?
    public var localPath: String?
    public var md5: String?
    public var extras: String?
    public init(id: Int64? = nil, itemId: Int64, format: String, sizeBytes: Int64? = nil,
                url: String? = nil, localPath: String? = nil, md5: String? = nil, extras: String? = nil) {
        self.id = id; self.itemId = itemId; self.format = format; self.sizeBytes = sizeBytes
        self.url = url; self.localPath = localPath; self.md5 = md5; self.extras = extras
    }
    public static let databaseColumnDecodingStrategy = DatabaseColumnDecodingStrategy.convertFromSnakeCase
    public static let databaseColumnEncodingStrategy = DatabaseColumnEncodingStrategy.convertToSnakeCase
    public mutating func didInsert(_ inserted: InsertionSuccess) { id = inserted.rowID }
}

extension Purchase: Identifiable {}
extension Download: Identifiable {}

public struct ItemRow: Decodable, FetchableRecord, Sendable, Identifiable {
    public static let databaseColumnDecodingStrategy = DatabaseColumnDecodingStrategy.convertFromSnakeCase
    public var id: Int64
    public var remoteName: String
    public var machineName: String
    public var bundle: String
    public var purchasedAt: String?
    public var formats: String?
    public var extras: String?
    public var cover: String?
    public var displayTitle: String?
    public var authors: String?
    /// Editora da edição (ou payee do bundle quando esquelética).
    public var publisher: String?
    public var store: String?
    /// Sem edição ou edição esquelética — candidato a "Tentar de novo".
    public var needsEnrich: Bool
    /// Estrelas do usuario (1-5); nil = sem avaliacao.
    public var rating: Int?
}

public struct Work: Codable, FetchableRecord, MutablePersistableRecord, Sendable {
    public static let databaseTableName = "works"
    public var id: Int64?
    public var title: String
    public var subtitle: String?
    public var language: String?
    public var description: String?
    public var extras: String?
    public init(id: Int64? = nil, title: String, subtitle: String? = nil,
                language: String? = nil, description: String? = nil, extras: String? = nil) {
        self.id = id; self.title = title; self.subtitle = subtitle
        self.language = language; self.description = description; self.extras = extras
    }
    public static let databaseColumnDecodingStrategy = DatabaseColumnDecodingStrategy.convertFromSnakeCase
    public static let databaseColumnEncodingStrategy = DatabaseColumnEncodingStrategy.convertToSnakeCase
    public mutating func didInsert(_ inserted: InsertionSuccess) { id = inserted.rowID }
}

public struct Author: Codable, FetchableRecord, MutablePersistableRecord, Sendable {
    public static let databaseTableName = "authors"
    public var id: Int64?
    public var name: String
    public init(id: Int64? = nil, name: String) { self.id = id; self.name = name }
    public static let databaseColumnDecodingStrategy = DatabaseColumnDecodingStrategy.convertFromSnakeCase
    public static let databaseColumnEncodingStrategy = DatabaseColumnEncodingStrategy.convertToSnakeCase
    public mutating func didInsert(_ inserted: InsertionSuccess) { id = inserted.rowID }
}

public struct Edition: Codable, FetchableRecord, MutablePersistableRecord, Sendable {
    public static let databaseTableName = "editions"
    public var id: Int64?
    public var workId: Int64
    public var publisher: String?
    public var pubDate: String?
    public var editionLabel: String?
    public var isbn10: String?
    public var isbn13: String?
    public var pages: Int?
    public var place: String?
    public var kind: String?
    public var language: String?
    public var extras: String?
    public init(id: Int64? = nil, workId: Int64, publisher: String? = nil, pubDate: String? = nil,
                editionLabel: String? = nil, isbn10: String? = nil, isbn13: String? = nil,
                pages: Int? = nil, place: String? = nil, kind: String? = nil,
                language: String? = nil, extras: String? = nil) {
        self.id = id; self.workId = workId; self.publisher = publisher; self.pubDate = pubDate
        self.editionLabel = editionLabel; self.isbn10 = isbn10; self.isbn13 = isbn13
        self.pages = pages; self.place = place; self.kind = kind; self.language = language; self.extras = extras
    }
    public static let databaseColumnDecodingStrategy = DatabaseColumnDecodingStrategy.convertFromSnakeCase
    public static let databaseColumnEncodingStrategy = DatabaseColumnEncodingStrategy.convertToSnakeCase
    public mutating func didInsert(_ inserted: InsertionSuccess) { id = inserted.rowID }
}

/// Purchase + contagem de itens para a sidebar.
public struct PurchaseRow: Decodable, FetchableRecord, Sendable, Identifiable {
    public static let databaseColumnDecodingStrategy = DatabaseColumnDecodingStrategy.convertFromSnakeCase
    public var id: Int64
    public var title: String
    public var purchasedAt: String?
    public var totalCents: Int?
    public var currency: String?
    public var store: String?
    public var itemCount: Int
    public var remoteKey: String = ""

    /// Pedido (compra) a que este bundle pertence. Fanatical: um pedido
    /// traz varios bundles — chave "fanatical:<pedido>:<item>" → pedido.
    /// Nas outras lojas a compra e o proprio registro (pelo id: remote_key
    /// so e unica por loja — "1" de duas lojas de CSV virava um pedido so).
    public var orderKey: String {
        let parts = remoteKey.split(separator: ":", omittingEmptySubsequences: false)
        if store == "fanatical", parts.count >= 3 { return parts[0 ... 1].joined(separator: ":") }
        return "id:\(id)"
    }
}

/// Compra (pedido na loja) com os bundles que vieram nela — aba COMPRAS.
public struct OrderRow: Sendable, Identifiable, Hashable {
    public var id: String
    public var store: String?
    public var purchasedAt: String?
    public var purchaseIds: [Int64]
    public var bundleTitles: [String]
    public var itemCount: Int

    /// Um bundle so: o nome dele; varios: "Pedido de AAAA-MM-DD".
    public var title: String {
        bundleTitles.count == 1 ? bundleTitles[0] : "Pedido de \(purchasedAt.map { String($0.prefix(10)) } ?? "?")"
    }

    /// Agrupa os bundles (na ordem recebida) por pedido; a ordem do 1o
    /// bundle de cada pedido define a ordem dos pedidos.
    public static func group(_ rows: [PurchaseRow]) -> [OrderRow] {
        var out: [OrderRow] = []
        var at: [String: Int] = [:]
        for r in rows {
            if let i = at[r.orderKey] {
                out[i].purchaseIds.append(r.id)
                out[i].bundleTitles.append(r.title)
                out[i].itemCount += r.itemCount
            } else {
                at[r.orderKey] = out.count
                out.append(OrderRow(id: r.orderKey, store: r.store, purchasedAt: r.purchasedAt,
                                    purchaseIds: [r.id], bundleTitles: [r.title], itemCount: r.itemCount))
            }
        }
        return out
    }
}

/// Linha de histórico de sync (auditoria).
public struct SyncRunRow: Decodable, FetchableRecord, Sendable, Identifiable {
    public static let databaseColumnDecodingStrategy = DatabaseColumnDecodingStrategy.convertFromSnakeCase
    public var id: Int64
    public var source: String
    public var startedAt: String?
    public var finishedAt: String?
    public var purchasesSeen: Int
    public var notes: String?
}

public actor LibraryDatabase {
    // nonisolated: DatabaseQueue e Sendable e serializa sozinho — a UI
    // le capas por esta mesma conexao (SharedDatabase)
    nonisolated let db: DatabaseQueue
    /// Arquivo do banco (nil = memoria) — copias e snapshots ficam ao lado.
    public nonisolated let path: String?

    public init(path: String? = nil) throws {
        self.path = path
        // app e agente launchd abrem o mesmo arquivo — WAL + busy
        // timeout senao um escreve enquanto o outro le e vira BUSY
        var cfg = Configuration()
        cfg.busyMode = .timeout(5)
        // WAL ligado aqui, NAO via cfg.journalMode = .wal: o setup de WAL
        // do GRDB forca synchronous=NORMAL depois deste hook, e NORMAL
        // pode perder os ultimos commits numa queda de energia. FULL faz
        // fsync a cada commit — custo irrelevante em escritas pequenas.
        // Banco em memoria (testes) nao tem WAL: o pragma devolve "memory".
        cfg.prepareDatabase { d in
            try d.execute(sql: "PRAGMA journal_mode = WAL")
            try d.execute(sql: "PRAGMA synchronous = FULL")
        }
        db = try path.map { try DatabaseQueue(path: $0, configuration: cfg) }
            ?? DatabaseQueue(configuration: cfg)
        // backup antes de migrar: o db e o trabalho do usuario — uma
        // migracao ruim nao pode destruir o que ja foi enriquecido
        // app e agente abrindo juntos logo apos uma atualizacao: os dois viam
        // a migracao pendente e o segundo falhava ("table already exists").
        // flock bloqueante: o segundo espera e ja encontra o banco migrado.
        var migrateLock: Int32 = -1
        if let p = path {
            migrateLock = open(p + ".migrate.lock", O_CREAT | O_RDWR, 0o600)
            if migrateLock >= 0 { flock(migrateLock, LOCK_EX) }
        }
        defer { if migrateLock >= 0 { close(migrateLock) } }
        if let p = path {
            let dir = Self.backupDir(for: p)
            Self.adoptLegacyBackups(dbPath: p, into: dir)
            if try db.read({ try !Schema.migrator.hasCompletedMigrations($0) }) {
                let f = DateFormatter()
                f.dateFormat = "yyyyMMdd-HHmmss"
                f.locale = Locale(identifier: "en_US_POSIX")
                // sufixo aleatorio: dois processos (app + agente, ou testes
                // em paralelo) no mesmo segundo gravavam o MESMO arquivo e
                // o backup falhava com SQLITE_IOERR — e a migracao abortava
                let bak = dir.appendingPathComponent(
                    "pre-migracao-\(f.string(from: Date()))-\(UUID().uuidString.prefix(8)).sqlite")
                // API de backup (inclui o que esta no -wal) → arquivo unico.
                // Sem copia, NAO migra: migracao ruim sem volta e o pior caso
                do {
                    try Self.standaloneCopy(of: db, to: bak)
                } catch {
                    Log.write("db", "copia pre-migracao FALHOU — migracao adiada: \(error)")
                    throw error
                }
                // rotacao: 5 copias pre-migracao bastam
                let olds = ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [])
                    .filter { $0.hasPrefix("pre-migracao-") }.sorted()
                for old in olds.dropLast(5) {
                    try? FileManager.default.removeItem(at: dir.appendingPathComponent(old))
                }
                Log.write("db", "copia pre-migracao: \(bak.lastPathComponent)")
            }
        }
        try Schema.migrator.migrate(db)
        // registro de fonte por campo — triggers temporarios desta conexao
        try db.write { try Self.installProvenanceTriggers($0) }
        // capas soltas em covers/ (formato antigo) entram no banco
        if let path { Self.importLegacyCoverFiles(db, dbPath: path) }
    }

    /// Valor de um PRAGMA na conexao real — testes de durabilidade.
    func pragma(_ name: String) throws -> Int? {
        try db.read { d in try Int.fetchOne(d, sql: "PRAGMA \(name)") }
    }

    public static func defaultURL() throws -> URL {
        let dir = try FileManager.default
            .url(for: .applicationSupportDirectory, in: .userDomainMask,
                 appropriateFor: nil, create: true)
            .appendingPathComponent("HumbleBundleSearch", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("library.sqlite")
    }

    @discardableResult
    public func upsertStore(name: String, url: String? = nil, country: String? = nil) throws -> Int64 {
        try db.write { d in
            try d.execute(sql: """
                INSERT INTO stores(name,url,country) VALUES(?,?,?)
                ON CONFLICT(name) DO UPDATE SET
                  url=COALESCE(excluded.url, stores.url),
                  country=COALESCE(excluded.country, stores.country)
                """, arguments: [name, url, country])
            return try Int64.fetchOne(d, sql: "SELECT id FROM stores WHERE name=?", arguments: [name])!
        }
    }

    @discardableResult
    public func upsertPurchase(_ p: Purchase) throws -> Int64 {
        try db.write { d in
            try d.execute(sql: """
                INSERT INTO purchases(store_id,remote_key,title,purchased_at,total_cents,
                                      currency,remote_payload,synced_at,extras)
                VALUES(?,?,?,?,?,?,?,datetime('now'),?)
                ON CONFLICT(store_id,remote_key) DO UPDATE SET
                    title=excluded.title,
                    -- importacao sem esses campos (CSV) nao apaga o que o
                    -- sync guardou: data, valor e o JSON original do pedido
                    purchased_at=COALESCE(excluded.purchased_at, purchases.purchased_at),
                    total_cents=COALESCE(excluded.total_cents, purchases.total_cents),
                    currency=COALESCE(excluded.currency, purchases.currency),
                    remote_payload=COALESCE(excluded.remote_payload, purchases.remote_payload),
                    synced_at=excluded.synced_at,
                    extras=COALESCE(excluded.extras, purchases.extras)
                """, arguments: [p.storeId, p.remoteKey, p.title, p.purchasedAt,
                               p.totalCents, p.currency, p.remotePayload, p.extras])
            return try Int64.fetchOne(d, sql: """
                SELECT id FROM purchases WHERE store_id=? AND remote_key=?
                """, arguments: [p.storeId, p.remoteKey])!
        }
    }

    @discardableResult
    public func upsertItem(_ i: Item) throws -> Int64 {
        try db.write { d in
            try d.execute(sql: """
                INSERT INTO items(purchase_id,edition_id,remote_name,machine_name,extras)
                VALUES(?,?,?,?,?)
                ON CONFLICT(purchase_id,machine_name) DO UPDATE SET
                    edition_id=COALESCE(excluded.edition_id, items.edition_id),
                    remote_name=excluded.remote_name,
                    extras=COALESCE(excluded.extras, items.extras)
                """, arguments: [i.purchaseId, i.editionId, i.remoteName, i.machineName, i.extras])
            return try Int64.fetchOne(d, sql: """
                SELECT id FROM items WHERE purchase_id=? AND machine_name=?
                """, arguments: [i.purchaseId, i.machineName])!
        }
    }

    @discardableResult
    public func upsertDownload(_ dl: Download) throws -> Int64 {
        try db.write { d in
            try d.execute(sql: """
                INSERT INTO downloads(item_id,format,size_bytes,url,local_path,md5,extras)
                VALUES(?,?,?,?,?,?,?)
                ON CONFLICT(item_id,format) DO UPDATE SET
                    size_bytes=COALESCE(excluded.size_bytes, downloads.size_bytes),
                    url=COALESCE(excluded.url, downloads.url),
                    local_path=COALESCE(excluded.local_path, downloads.local_path),
                    md5=COALESCE(excluded.md5, downloads.md5),
                    extras=COALESCE(excluded.extras, downloads.extras)
                """, arguments: [dl.itemId, dl.format, dl.sizeBytes, dl.url, dl.localPath, dl.md5, dl.extras])
            return try Int64.fetchOne(d, sql: """
                SELECT id FROM downloads WHERE item_id=? AND format=?
                """, arguments: [dl.itemId, dl.format])!
        }
    }

    @discardableResult
    public func recordSync(source: String, purchasesSeen: Int, notes: String? = nil) throws -> Int64 {
        try db.write { d in
            try d.execute(sql: """
                INSERT INTO sync_runs(source,started_at,finished_at,purchases_seen,notes)
                VALUES(?,datetime('now'),datetime('now'),?,?)
                """, arguments: [source, purchasesSeen, notes])
            return d.lastInsertedRowID
        }
    }

    public func purchases() throws -> [Purchase] {
        try db.read { d in try Purchase.order(Column("purchased_at").desc).fetchAll(d) }
    }

    public enum PurchaseSort: String, Sendable {
        /// tudo cronologico · alfabetico · por loja (e cronologico dentro dela)
        case recent, title, store
    }

    /// `reversed`: mais antigo primeiro (data, por loja) ou Z→A (nome). A
    /// ordem das lojas entre si nao inverte.
    /// `storesReversed`: lojas de Z a A (agrupado por loja).
    public func purchaseRows(sort: PurchaseSort = .recent, reversed: Bool = false,
                             storesReversed: Bool = false) throws -> [PurchaseRow] {
        let date = reversed ? "p.purchased_at ASC" : "p.purchased_at DESC"
        let order = switch sort {
        case .title: reversed ? "p.title COLLATE NOCASE DESC" : "p.title COLLATE NOCASE"
        case .recent: date
        case .store: "COALESCE(s.name,'') COLLATE NOCASE \(storesReversed ? "DESC" : "ASC"), \(date)"
        }
        return try db.read { d in
            try PurchaseRow.fetchAll(d, sql: """
                SELECT p.id, p.title, p.purchased_at, p.total_cents, p.currency,
                       s.name AS store, p.remote_key,
                       (SELECT COUNT(*) FROM items i WHERE i.purchase_id = p.id) AS item_count
                FROM purchases p
                LEFT JOIN stores s ON s.id = p.store_id
                ORDER BY \(order)
                """)
        }
    }

    /// Poda edições sem nenhum item e obras sem edição. Uma edição
    /// dividida por itens de outras compras é preservada.
    /// Chamar SEMPRE dentro de db.write — a poda é parte da transacao da operacao.
    static func pruneOrphans(_ d: Database) throws {
        assert(d.isInsideTransaction)
        try d.execute(sql: """
            DELETE FROM editions WHERE id NOT IN
                (SELECT DISTINCT edition_id FROM items WHERE edition_id IS NOT NULL)
            """)
        try d.execute(sql: """
            DELETE FROM works WHERE id NOT IN (SELECT DISTINCT work_id FROM editions)
            """)
    }

    /// Apaga uma compra: itens e downloads caem em cascata; depois poda órfãos.
    public func deletePurchase(_ id: Int64) throws {
        try db.write { d in
            try d.execute(sql: "DELETE FROM purchases WHERE id=?", arguments: [id])
            try Self.pruneOrphans(d)
        }
        try rebuildFTS()
    }

    /// Adiciona um livro manualmente (loja "manual"): cada livro vira uma
    /// compra própria — aparece na sidebar, exporta em CSV e pode ser
    /// apagado como qualquer compra. kind: "digital" | "print".
    /// format opcional cria um download sem arquivo vinculado.
    @discardableResult
    public func addManualBook(title: String, authors: [String],
                              publisher: String? = nil, isbn13: String? = nil,
                              pubDate: String? = nil, kind: String = "digital",
                              format: String? = nil) throws -> Int64 {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let storeId = try upsertStore(name: "manual")
        let today = String(ISO8601DateFormatter().string(from: Date()).prefix(10))
        let key = "m-\(Int(Date().timeIntervalSince1970))-\(UUID().uuidString.prefix(8))"
        let pid = try upsertPurchase(Purchase(storeId: storeId, remoteKey: key,
                                            title: t, purchasedAt: today))
        var item = Item(purchaseId: pid, remoteName: t, machineName: key)
        let iid = try upsertItem(item)
        item.id = iid
        var d = EditionDraft()
        d.source = "manual"
        d.title = t
        d.authors = authors
        d.publisher = publisher
        d.isbn13 = isbn13.flatMap(Self.normalizeISBN)
        d.pubDate = pubDate
        try apply(d, to: item, kind: kind == "print" ? "print" : "digital")
        if let format, !format.isEmpty {
            _ = try upsertDownload(Download(itemId: iid, format: format))
        }
        try rebuildFTS()
        return iid
    }

    /// Apaga vários itens numa transação só — FTS refeito UMA vez no fim
    /// (apagar 50 itens um a um reconstruía o índice 50 vezes).
    public func deleteItems(_ ids: [Int64]) throws {
        guard !ids.isEmpty else { return }
        try db.write { d in
            for id in ids {
                try d.execute(sql: "DELETE FROM items WHERE id=?", arguments: [id])
            }
            try Self.pruneOrphans(d)
        }
        try rebuildFTS()
    }

    public func items(purchaseId: Int64) throws -> [Item] {
        try db.read { d in
            try Item.filter(Column("purchase_id") == purchaseId).order(Column("remote_name")).fetchAll(d)
        }
    }

    public enum ItemSort: String, Sendable {
        case title, author, publisher, pubYear, recent, copies, rating
    }

    /// Filtro de avaliacao: 0 = so os sem avaliacao; n = n estrelas ou mais.
    static func ratingCondition(_ minRating: Int?, column: String) -> String? {
        guard let minRating else { return nil }
        return minRating == 0 ? "\(column) IS NULL" : "\(column) >= \(min(5, max(1, minRating)))"
    }

    /// Grava as estrelas (nil/0 limpa) no item e nas outras copias da mesma
    /// obra — o mesmo livro comprado em dois bundles tem uma avaliacao so.
    public func setRating(itemId: Int64, _ rating: Int?) throws {
        let r = rating.flatMap { (1...5).contains($0) ? $0 : nil }
        try db.write { d in
            try d.execute(sql: """
                UPDATE items SET rating = ?
                WHERE id = ? OR edition_id IN (
                    SELECT e2.id FROM editions e2
                    WHERE e2.work_id = (SELECT e.work_id FROM items i
                                        JOIN editions e ON e.id = i.edition_id
                                        WHERE i.id = ?))
                """, arguments: [r, itemId, itemId])
        }
    }

    /// Estrelas para todas as copias de uma obra (lista Obras).
    public func setRating(workId: Int64, _ rating: Int?) throws {
        let r = rating.flatMap { (1...5).contains($0) ? $0 : nil }
        try db.write { d in
            try d.execute(sql: """
                UPDATE items SET rating = ?
                WHERE edition_id IN (SELECT id FROM editions WHERE work_id = ?)
                """, arguments: [r, workId])
        }
    }

    /// Filtro de editora é pelo nome CANÔNICO — o picker e as barras de
    /// stats mostram "O'Reilly" mas os dados têm "O'Reilly Media, Inc.".
    /// Variantes cruas são resolvidas antes do read (não dá pra aninhar).
    public func itemRows(purchaseId: Int64? = nil, search: String = "",
                         format: String? = nil, publisher: String? = nil,
                         year: String? = nil, pubYear: String? = nil,
                         author: String? = nil, store: String? = nil,
                         pendingOnly: Bool = false,
                         minRating: Int? = nil,
                         scope: ItemScope = .all,
                         sort: ItemSort = .title) throws -> [ItemRow] {
        let publisherIsNull = publisher == Self.noPublisherLabel
        let publisherVals = publisherIsNull ? nil
            : try publisher.map { try publisherVariants($0) }
        return try db.read { d in
            var sql = """
                SELECT i.id, i.remote_name, i.machine_name, i.extras,
                       p.title AS bundle, p.purchased_at, s.name AS store,
                       GROUP_CONCAT(dl.format) AS formats,
                       json_extract(ed.extras,'$.cover') AS cover,
                       COALESCE(wk.title, i.remote_name) AS display_title,
                       (SELECT GROUP_CONCAT(a.name, '; ') FROM work_authors wa
                          JOIN authors a ON a.id = wa.author_id
                          WHERE wa.work_id = ed.work_id) AS authors,
                       COALESCE(ed.publisher,
                                json_extract(i.extras,'$.payee')) AS publisher,
                       CASE WHEN \(Self.pendingSQL(item: "i", edition: "ed", work: "wk"))
                            THEN 1 ELSE 0 END AS needs_enrich,
                       i.rating
                FROM items i
                JOIN purchases p ON p.id = i.purchase_id
                LEFT JOIN stores s ON s.id = p.store_id
                LEFT JOIN downloads dl ON dl.item_id = i.id
                LEFT JOIN editions ed ON ed.id = i.edition_id
                LEFT JOIN works wk ON wk.id = ed.work_id
                """
            var conds: [String] = []
            var args: [any DatabaseValueConvertible?] = []
            if let purchaseId { conds.append("i.purchase_id = ?"); args.append(purchaseId) }
            switch scope {
            case .library: conds.append("NOT \(Self.extrasSQL(item: "i"))")
            case .extras: conds.append(Self.extrasSQL(item: "i"))
            case .all: break
            }
            if let q = Self.ftsQuery(search) {
                conds.append("i.id IN (SELECT rowid FROM books_fts WHERE books_fts MATCH ?)")
                args.append(q)
            }
            if let format {
                conds.append("EXISTS (SELECT 1 FROM downloads d2 WHERE d2.item_id = i.id AND d2.format = ?)")
                args.append(format)
            }
            if publisherIsNull {
                conds.append("""
                    COALESCE(ed.publisher,
                             json_extract(i.extras,'$.payee')) IS NULL
                    """)
            } else if let publisherVals, !publisherVals.isEmpty {
                // nome canônico cobre todas as variantes cruas da editora
                conds.append("""
                    COALESCE(ed.publisher,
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
                conds.append("substr(ed.pub_date,1,4) = ?")
                args.append(pubYear)
            }
            if let author {
                // nome exato via join — o phrase FTS dependia do índice
                // estar reconstruído e casava prefixo, não igualdade
                conds.append("""
                    EXISTS (SELECT 1 FROM work_authors wa2
                            JOIN authors a2 ON a2.id = wa2.author_id
                            WHERE wa2.work_id = ed.work_id AND a2.name = ?)
                    """)
                args.append(author)
            }
            if let store {
                conds.append("s.name = ?")
                args.append(store)
            }
            if pendingOnly {
                conds.append(Self.pendingSQL(item: "i", edition: "ed", work: "wk"))
            }
            if let c = Self.ratingCondition(minRating, column: "i.rating") { conds.append(c) }
            if !conds.isEmpty { sql += " WHERE " + conds.joined(separator: " AND ") }
            sql += " GROUP BY i.id"
            switch sort {
            case .rating:
                sql += " ORDER BY i.rating IS NULL, i.rating DESC, display_title COLLATE NOCASE"
            case .title:
                sql += " ORDER BY display_title COLLATE NOCASE"
            case .author:
                sql += """
                     ORDER BY authors IS NULL, authors COLLATE NOCASE,
                         display_title
                    """
            case .pubYear:
                sql += """
                     ORDER BY substr(ed.pub_date,1,4) IS NULL,
                         substr(ed.pub_date,1,4) DESC, display_title
                    """
            case .recent:
                sql += " ORDER BY p.purchased_at DESC, display_title"
            case .publisher:
                sql += """
                     ORDER BY COALESCE(ed.publisher,
                         json_extract(i.extras,'$.payee')) IS NULL,
                         COALESCE(ed.publisher,
                             json_extract(i.extras,'$.payee'))
                             COLLATE NOCASE,
                         display_title
                    """
            case .copies:
                // itens cujo work tem mais cópias primeiro — o rótulo
                // "Cópias" ordenava por nº de formatos (nada a ver)
                sql += """
                     ORDER BY (SELECT COUNT(*) FROM items i2
                               JOIN editions e2 ON e2.id = i2.edition_id
                               WHERE e2.work_id = ed.work_id) DESC, display_title
                    """
            }
            return try ItemRow.fetchAll(d, sql: sql, arguments: StatementArguments(args))
        }
    }

    /// Ids dos itens pendentes de metadados: sem edição, esquelética, ou
    /// edição com ISBN cuja obra ainda não tem sinopse nem flag `desc`
    /// (fila que a passada de metadados processaria).
    public func pendingItemIds() throws -> [Int64] {
        try db.read { d in
            try Int64.fetchAll(d, sql: """
                SELECT i.id FROM items i
                LEFT JOIN editions e ON e.id = i.edition_id
                LEFT JOIN works w ON w.id = e.work_id
                WHERE \(Self.pendingSQL(item: "i", edition: "e", work: "w"))
                ORDER BY i.id
                """)
        }
    }

    /// Formatos que fazem de um item um LIVRO (ebook ou audiobook).
    static let bookFormats = "'pdf','epub','epub3','mobi','azw','azw3','kf8',"
        + "'prc','cbz','cbr','mp3','m4b','flac','audiobook','mobi_zip'"

    /// Item e livro: tem arquivo em formato de livro, ou nao veio do Humble
    /// (livro manual/fisico nao tem arquivo). Item do Humble so com
    /// instalador/zip (jogo) ou sem arquivo nenhum (oferta, assinatura)
    /// NAO e livro — nao entra na fila nem e "enriquecido" com livro alheio.
    static func isBookSQL(item i: String) -> String {
        """
        (COALESCE(json_extract(\(i).extras, '$.type'), '') <> 'game' AND (
         (EXISTS (SELECT 1 FROM downloads bk WHERE bk.item_id = \(i).id
                  AND lower(bk.format) IN (\(bookFormats)))
          AND NOT (\(likeAny("\(i).remote_name", notBookNames))))
         OR NOT EXISTS (SELECT 1 FROM purchases bp
                        JOIN stores bs ON bs.id = bp.store_id
                        WHERE bp.id = \(i).purchase_id AND bs.name = 'humble')))
        """
    }

    /// Brinde do Humble que vem como PDF mas nao e livro ("Discount Coupon
    /// for 50% Off Premium Editions", 107 KB).
    static let notBookNames = ["%coupon%", "%voucher%", "%gift card%",
                               "%subscription offer%", "%suscription offer%"]

    /// Livro legivel que nenhuma fonte cataloga: previa de lancamento e
    /// revista. Fica na biblioteca, mas nao conta como pendente — a fila
    /// nunca zeraria por eles.
    static let uncatalogedNames = ["early access%", "%magazine%"]

    /// Extras: nao-livro (jogo, cupom, assinatura) e livro sem catalogo
    /// (previa, revista). Ficam na secao "Extras", com download, e fora de
    /// toda contagem da biblioteca.
    static func extrasSQL(item i: String) -> String {
        // tem arquivo e nenhum e de livro (jogo/instalador), ou o nome diz
        // brinde/sem catalogo. Item sem arquivo nenhum (CSV, manual) nao e extra.
        """
        ((EXISTS (SELECT 1 FROM downloads xd WHERE xd.item_id = \(i).id)
          AND NOT EXISTS (SELECT 1 FROM downloads xb WHERE xb.item_id = \(i).id
                          AND lower(xb.format) IN (\(bookFormats))))
         OR COALESCE(json_extract(\(i).extras, '$.type'), '') = 'game'
         OR \(likeAny("\(i).remote_name", notBookNames + uncatalogedNames)))
        """
    }

    /// Quais itens uma lista mostra.
    public enum ItemScope: Sendable { case library, extras, all }

    /// `lower(col) LIKE p1 OR lower(col) LIKE p2 …` (padroes fixos do codigo).
    static func likeAny(_ column: String, _ patterns: [String]) -> String {
        patterns.map { "lower(\(column)) LIKE '\($0)'" }.joined(separator: " OR ")
    }

    /// UMA definicao de "pendente de metadados" — antes copiada em tres
    /// lugares (contador, selo da lista, filtro) e facil de divergir.
    /// Sem edicao, esqueletica, ou com ISBN mas sem sinopse nem tentativa.
    static func pendingSQL(item i: String, edition e: String, work w: String) -> String {
        """
        (\(isBookSQL(item: i)) AND NOT (\(likeAny("\(i).remote_name", uncatalogedNames))) AND (
            \(i).edition_id IS NULL
            OR json_extract(\(e).extras,'$.skeleton') = 1
            OR (COALESCE(\(w).description,'') = ''
                AND COALESCE(json_extract(\(e).extras,'$.desc'),0) = 0
                AND COALESCE(NULLIF(\(e).isbn13,''),
                    NULLIF(\(e).isbn10,'')) IS NOT NULL)))
        """
    }

    /// Itens cuja edição enriquecida não passaria no `titleMatches` de hoje
    /// (ex.: slug genérico casou com livro errado) — volta pra fila de
    /// pendências; a poda recolhe edição/obra órfãs. Retorna os nomes para
    /// relatório. Curadoria manual (`updateWork`) que renomeou a obra também
    /// falha no match — o chamador deve revisar a lista antes de agir.
    @discardableResult
    /// `apply: false` (padrao) so LISTA: antes desligava direto e a lista
    /// vinha depois. Obra com titulo/edicao editados a mao (proveniencia
    /// manual) nunca entra — renomear a obra nao e erro de casamento.
    public func quarantineMismatchedEditions(apply: Bool = false) throws
        -> [(id: Int64, item: String, work: String)] {
        struct Row: Decodable, FetchableRecord {
            static let databaseColumnDecodingStrategy =
                DatabaseColumnDecodingStrategy.convertFromSnakeCase
            var id: Int64; var remoteName: String; var workTitle: String
        }
        let rows = try db.read { d in
            try Row.fetchAll(d, sql: """
                SELECT i.id, i.remote_name, w.title AS work_title
                FROM items i
                JOIN editions e ON e.id = i.edition_id
                JOIN works w ON w.id = e.work_id
                WHERE json_extract(COALESCE(e.extras,'{}'),'$.skeleton') IS NULL
                  AND NOT EXISTS (SELECT 1 FROM field_sources fs
                                  WHERE fs.source LIKE '%manual%'
                                    AND ((fs.subject = 'work' AND fs.subject_id = w.id)
                                      OR (fs.subject = 'edition' AND fs.subject_id = e.id)))
                """)
        }
        let bad = rows.filter { !Self.titleMatches($0.remoteName, $0.workTitle) }
        guard !bad.isEmpty, apply else { return bad.map { ($0.id, $0.remoteName, $0.workTitle) } }
        try db.write { d in
            for r in bad {
                try d.execute(sql: "UPDATE items SET edition_id = NULL WHERE id = ?",
                              arguments: [r.id])
            }
            try Self.pruneOrphans(d)
        }
        try rebuildFTS()
        return bad.map { ($0.id, $0.remoteName, $0.workTitle) }
    }

    /// Quantos itens ainda faltam metadados — mesmo critério do
    /// `pendingItemIds` (sem edição, esquelética ou sem sinopse buscável).
    /// COUNT no banco: antes carregava todos os ids so para contar — e o app
    /// chama isto a cada recarga da lista e a cada 2 s durante o enrich.
    public func pendingCount() throws -> Int {
        try db.read { d in
            try Int.fetchOne(d, sql: """
                SELECT COUNT(*) FROM items i
                LEFT JOIN editions e ON e.id = i.edition_id
                LEFT JOIN works w ON w.id = e.work_id
                WHERE \(Self.pendingSQL(item: "i", edition: "e", work: "w"))
                """) ?? 0
        }
    }

    /// Termos do usuário → query FTS5: cada termo vira "token"* com AND implícito.
    static func ftsQuery(_ text: String) -> String? {
        let terms = text.split(whereSeparator: \.isWhitespace)
            .map { $0.replacingOccurrences(of: "\"", with: "") }
            .map { t in
                // ISBN com hifen ("978-1-59327-584-6"): o indice guarda so
                // os digitos num token; o tokenizador partia em 978, 1, …
                let bare = t.replacingOccurrences(of: "-", with: "")
                return t.contains("-") && [10, 13].contains(bare.count)
                    && bare.dropLast().allSatisfy(\.isNumber)
                    && (bare.last!.isNumber || bare.last == "X" || bare.last == "x") ? bare : t
            }
            .filter { !$0.isEmpty }
        guard !terms.isEmpty else { return nil }
        return terms.map { "\"\($0)\"*" }.joined(separator: " ")
    }

    /// Reconstrói o índice FTS a partir de items (+ edições quando existirem).
    /// Barato nesse volume; roda a cada import.
    public func rebuildFTS() throws {
        try db.write { try Self.rebuildFTS($0) }
    }

    static func rebuildFTS(_ d: Database) throws {
        try d.execute(sql: "DELETE FROM books_fts")
        try d.execute(sql: """
                INSERT INTO books_fts(rowid, title, author, publisher, isbn, series)
                SELECT i.id,
                       COALESCE(w.title, i.remote_name),
                       (SELECT GROUP_CONCAT(a.name, '; ') FROM work_authors wa
                          JOIN authors a ON a.id = wa.author_id
                          WHERE wa.work_id = e.work_id),
                       COALESCE(e.publisher, json_extract(i.extras,'$.payee')),
                       -- os dois: buscar pelo ISBN-10 acha livro que tambem tem o 13;
                       -- e os outros da edicao (ebook/impresso)
                       NULLIF(TRIM(COALESCE(e.isbn13,'') || ' ' || COALESCE(e.isbn10,'') || ' ' ||
                         COALESCE((SELECT GROUP_CONCAT(x.isbn13 || ' ' || COALESCE(x.isbn10,''), ' ')
                                   FROM edition_isbns x WHERE x.edition_id = e.id), '')), ''),
                       (SELECT GROUP_CONCAT(s.name, '; ') FROM work_series ws
                          JOIN series s ON s.id = ws.series_id
                          WHERE ws.work_id = e.work_id)
                FROM items i
                LEFT JOIN editions e ON e.id = i.edition_id
                LEFT JOIN works w ON w.id = e.work_id
                """)
    }

    public func distinctFormats() throws -> [String] {
        try db.read { d in
            try String.fetchAll(d, sql: "SELECT DISTINCT format FROM downloads ORDER BY format")
        }.map(Self.baseFormat).reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }

    /// Formato de exibicao: "pdf 2" (2o arquivo do mesmo formato no livro —
    /// a chave do download precisa ser unica) e PDF. O numero e interno.
    public static func baseFormat(_ f: String) -> String {
        f.replacingOccurrences(of: #"\s+\d+$"#, with: "", options: .regularExpression)
    }

    /// Rótulo da barra/filtro pra itens sem editora nenhuma.
    public static let noPublisherLabel = "(sem editora)"

    /// Picker de editoras nos nomes CANÔNICOS — o filtro aceita canônico e
    /// casa todas as variantes cruas (payee do payload ou publisher da
    /// edição enriquecida/manual). Quem não tem editora entra como
    /// "(sem editora)".
    public func distinctPublishers() throws -> [String] {
        try db.read { d in
            let vals = try String?.fetchAll(d, sql: """
                SELECT DISTINCT COALESCE(e.publisher,
                    json_extract(i.extras,'$.payee'))
                FROM items i LEFT JOIN editions e ON e.id = i.edition_id
                """)
            var set = Set<String>()
            for v in vals {
                // mesma regra do gráfico: rótulo só-numérico não é editora
                if let v, !publisherLabelIsValid(v) { continue }
                set.insert(v.map(canonicalPublisher) ?? Self.noPublisherLabel)
            }
            return set.sorted()
        }
    }

    /// Variantes cruas (payee/publisher) cobertas por um nome canônico —
    /// o filtro compara com o conjunto inteiro, não uma forma só.
    func publisherVariants(_ canonical: String) throws -> [String] {
        try db.read { d in
            let vals = try String?.fetchAll(d, sql: """
                SELECT DISTINCT COALESCE(e.publisher,
                    json_extract(i.extras,'$.payee'))
                FROM items i LEFT JOIN editions e ON e.id = i.edition_id
                """)
            return vals.compactMap { $0 }
                .filter { canonicalPublisher($0) == canonical }
        }
    }

    /// Anos de publicação distintos das edições — picker do filtro
    /// "Ano de publicação" (diferente do ano de compra).
    public func distinctPubYears() throws -> [String] {
        try db.read { d in
            try String.fetchAll(d, sql: """
                SELECT DISTINCT substr(pub_date,1,4) FROM editions
                WHERE pub_date IS NOT NULL
                  AND substr(pub_date,1,4) GLOB '[0-9][0-9][0-9][0-9]'
                ORDER BY 1 DESC
                """)
        }
    }

    public func distinctStores() throws -> [String] {
        try db.read { d in
            try String.fetchAll(d, sql: """
                SELECT DISTINCT s.name FROM stores s
                JOIN purchases p ON p.store_id = s.id ORDER BY 1
                """)
        }
    }

    public func distinctYears() throws -> [String] {
        try db.read { d in
            try String.fetchAll(d, sql: """
                SELECT DISTINCT substr(purchased_at,1,4) FROM purchases
                WHERE purchased_at IS NOT NULL ORDER BY 1 DESC
                """)
        }
    }

    public func downloads(itemId: Int64) throws -> [Download] {
        try db.read { d in
            try Download.filter(Column("item_id") == itemId).order(Column("format")).fetchAll(d)
        }
    }

    public func syncRuns(limit: Int = 20) throws -> [SyncRunRow] {
        try db.read { d in
            try SyncRunRow.fetchAll(d, sql: """
                SELECT id, source, started_at, finished_at, purchases_seen, notes
                FROM sync_runs ORDER BY id DESC LIMIT ?
                """, arguments: [limit])
        }
    }

    /// O banner "sync parado" usa isso — um import CSV ou conferência
    /// de pedido não provam que o agente diário está vivo, então não
    /// contam como "última sync" pra efeito de staleness.
    public func lastSync() throws -> (source: String, finishedAt: String, purchasesSeen: Int)? {
        try db.read { d in
            try Row.fetchOne(d, sql: """
                SELECT source, finished_at, purchases_seen FROM sync_runs
                WHERE source NOT IN ('csv', 'humble-order-check')
                ORDER BY id DESC LIMIT 1
                """).map { ($0["source"], $0["finished_at"], $0["purchases_seen"]) }
        }
    }
}
