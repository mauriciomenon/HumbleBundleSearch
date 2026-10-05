import Foundation
import GRDB

/// Dados bibliográficos vindos de uma fonte externa (Google Books, OpenLibrary…).
public struct EditionDraft: Sendable {
    public var title: String?
    public var subtitle: String?
    public var authors: [String] = []
    public var publisher: String?
    public var pubDate: String?
    public var isbn10: String?
    public var isbn13: String?
    public var pages: Int?
    public var place: String?
    public var language: String?
    public var description: String?
    public var categories: [String] = []
    public var sourceId: String?
    public init() {}
}

public struct EnrichResult: Sendable {
    public var checked = 0
    public var matched = 0
    public var failed = 0
}

/// Linha para exibição no detalhe: edition + work + autores concatenados.
public struct EditionInfo: Decodable, FetchableRecord, Sendable {
    public static let databaseColumnDecodingStrategy = DatabaseColumnDecodingStrategy.convertFromSnakeCase
    public var workTitle: String?
    public var subtitle: String?
    public var authors: String?
    public var publisher: String?
    public var pubDate: String?
    public var isbn10: String?
    public var isbn13: String?
    public var pages: Int?
    public var place: String?
}

public enum GoogleBooks {
    private struct Response: Decodable {
        var items: [Entry]?
        struct Entry: Decodable {
            var id: String?
            var volumeInfo: Volume?
            struct Volume: Decodable {
                var title: String?
                var subtitle: String?
                var authors: [String]?
                var publisher: String?
                var publishedDate: String?
                var pageCount: Int?
                var language: String?
                var description: String?
                var categories: [String]?
                var industryIdentifiers: [Iden]?
                struct Iden: Decodable { var type: String?; var identifier: String? }
            }
        }
    }

    /// Primeiro volume cujo título casa com o do item (prefixo normalizado).
    /// ponytail: heurística de match ingênua — upgrade = score/Levenshtein se der falso positivo.
    public static func fetch(title: String) async throws -> EditionDraft? {
        var c = URLComponents(string: "https://www.googleapis.com/books/v1/volumes")!
        c.queryItems = [
            URLQueryItem(name: "q", value: "intitle:\(title)"),
            URLQueryItem(name: "maxResults", value: "5"),
        ]
        let (data, _) = try await URLSession.shared.data(from: c.url!)
        let resp = try JSONDecoder().decode(Response.self, from: data)
        let wanted = LibraryDatabase.normalizeTitle(title)
        for entry in resp.items ?? [] {
            guard let v = entry.volumeInfo else { continue }
            let cand = LibraryDatabase.normalizeTitle(v.title ?? "")
            guard cand.count >= 8,
                  cand == wanted || cand.hasPrefix(wanted) || wanted.hasPrefix(cand)
            else { continue }
            var d = EditionDraft()
            d.title = v.title
            d.subtitle = v.subtitle
            d.authors = v.authors ?? []
            d.publisher = v.publisher
            d.pubDate = v.publishedDate
            d.pages = v.pageCount
            d.language = v.language
            d.description = v.description
            d.categories = v.categories ?? []
            d.sourceId = entry.id
            for idf in v.industryIdentifiers ?? [] {
                switch idf.type {
                case "ISBN_13": d.isbn13 = idf.identifier
                case "ISBN_10": d.isbn10 = idf.identifier
                default: break
                }
            }
            return d
        }
        return nil
    }
}

extension LibraryDatabase {
    public static func normalizeTitle(_ s: String) -> String {
        s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
            .filter { $0.isLetter || $0.isNumber }
    }

    public func itemsMissingEdition(limit: Int = 100) throws -> [Item] {
        try db.read { d in
            try Item.filter(Column("edition_id") == nil)
                .order(Column("id")).limit(limit).fetchAll(d)
        }
    }

    /// Enriquece itens sem edição. `fetch` injetável para testes/reprocessamento.
    /// Re-rodável: só pega items ainda sem edition_id.
    public func enrichMissing(
        limit: Int = 100,
        fetch: @Sendable (String) async throws -> EditionDraft? = GoogleBooks.fetch
    ) async throws -> EnrichResult {
        var r = EnrichResult()
        for item in try itemsMissingEdition(limit: limit) {
            r.checked += 1
            do {
                if let draft = try await fetch(item.remoteName) {
                    try apply(draft, to: item)
                    r.matched += 1
                }
            } catch {
                r.failed += 1
            }
            try? await Task.sleep(for: .milliseconds(250)) // educado com a API
        }
        try rebuildFTS()
        return r
    }

    private func apply(_ d: EditionDraft, to item: Item) throws {
        let workId = try upsertWork(title: d.title ?? item.remoteName,
                                    subtitle: d.subtitle,
                                    language: d.language,
                                    description: d.description)
        for (i, name) in d.authors.enumerated() {
            try linkWorkAuthor(workId: workId, authorId: upsertAuthor(name: name), position: i)
        }
        let extras = (try? JSONSerialization.data(withJSONObject: [
            "source": "google_books", "source_id": d.sourceId ?? "", "categories": d.categories,
        ])).flatMap { String(data: $0, encoding: .utf8) }
        let eid = try editionId(workId: workId, isbn13: d.isbn13, isbn10: d.isbn10,
                              publisher: d.publisher, pubDate: d.pubDate)
            ?? insertEdition(Edition(workId: workId, publisher: d.publisher, pubDate: d.pubDate,
                                     isbn10: d.isbn10, isbn13: d.isbn13, pages: d.pages,
                                     place: d.place, kind: "digital",
                                     language: d.language, extras: extras))
        guard let itemId = item.id else { return }
        try linkItem(itemId, toEdition: eid)
    }

    /// Mesmo work = título normalizado igual (dedup entre bundles/lojas).
    func upsertWork(title: String, subtitle: String?, language: String?, description: String?) throws -> Int64 {
        let norm = Self.normalizeTitle(title)
        if let hit = try db.read({ d in try Row.fetchAll(d, sql: "SELECT id,title FROM works") })
            .first(where: { row in
                let t: String? = row["title"]
                return Self.normalizeTitle(t ?? "") == norm
            }) {
            let id: Int64 = hit["id"]
            return id
        }
        return try db.write { d in
            var w = Work(title: title, subtitle: subtitle, language: language, description: description)
            try w.insert(d)
            return w.id!
        }
    }

    func upsertAuthor(name: String) throws -> Int64 {
        try db.write { d in
            try d.execute(sql: "INSERT OR IGNORE INTO authors(name) VALUES(?)", arguments: [name])
            return try Int64.fetchOne(d, sql: "SELECT id FROM authors WHERE name=?", arguments: [name])!
        }
    }

    func linkWorkAuthor(workId: Int64, authorId: Int64, position: Int) throws {
        try db.write { d in
            try d.execute(sql: """
                INSERT INTO work_authors(work_id,author_id,role,position) VALUES(?,?,'author',?)
                ON CONFLICT(work_id,author_id,role) DO UPDATE SET position=excluded.position
                """, arguments: [workId, authorId, position])
        }
    }

    /// Dedup de edição: ISBN vence; sem ISBN, casa (work, editora, data).
    func editionId(workId: Int64, isbn13: String?, isbn10: String?,
                   publisher: String?, pubDate: String?) throws -> Int64? {
        try db.read { d in
            if isbn13 != nil || isbn10 != nil {
                return try Int64.fetchOne(d, sql: """
                    SELECT id FROM editions WHERE isbn13=? OR isbn10=? LIMIT 1
                    """, arguments: [isbn13, isbn10])
            }
            return try Int64.fetchOne(d, sql: """
                SELECT id FROM editions WHERE work_id=?
                  AND COALESCE(publisher,'')=COALESCE(?,'')
                  AND COALESCE(pub_date,'')=COALESCE(?,'')
                LIMIT 1
                """, arguments: [workId, publisher, pubDate])
        }
    }

    func insertEdition(_ e: Edition) throws -> Int64 {
        var e = e
        try db.write { d in try e.insert(d) }
        return e.id!
    }

    func linkItem(_ itemId: Int64, toEdition editionId: Int64) throws {
        try db.write { d in
            try d.execute(sql: "UPDATE items SET edition_id=? WHERE id=?",
                          arguments: [editionId, itemId])
        }
    }

    public func editionInfo(itemId: Int64) throws -> EditionInfo? {
        try db.read { d in
            try EditionInfo.fetchOne(d, sql: """
                SELECT w.title AS work_title, w.subtitle,
                       (SELECT GROUP_CONCAT(a.name, ', ') FROM work_authors wa
                          JOIN authors a ON a.id = wa.author_id
                          WHERE wa.work_id = w.id) AS authors,
                       e.publisher, e.pub_date, e.isbn10, e.isbn13, e.pages, e.place
                FROM items i
                JOIN editions e ON e.id = i.edition_id
                JOIN works w ON w.id = e.work_id
                WHERE i.id = ?
                """, arguments: [itemId])
        }
    }
}
