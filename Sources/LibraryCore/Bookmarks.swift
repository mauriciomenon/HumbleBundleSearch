import Foundation
import GRDB

/// Marcador ou trecho marcado em amarelo no leitor interno. `locator` diz
/// onde: no PDF o indice da pagina (marcador) ou "pagina:x,y,w,h;…" (as
/// linhas do trecho); no EPUB/MOBI o CFI do foliate-js. `label` e o que a
/// lista mostra; `text` so no trecho marcado.
public struct ReaderBookmark: Codable, FetchableRecord, MutablePersistableRecord, Sendable, Identifiable, Equatable {
    public static let databaseTableName = "reader_bookmarks"
    public enum Kind: String, Codable, Sendable { case bookmark, highlight }
    public var id: Int64?
    public var itemId: Int64
    public var format: String
    public var kind: Kind
    public var locator: String
    public var label: String
    public var text: String?
    public var createdAt: String?
    public init(id: Int64? = nil, itemId: Int64, format: String, kind: Kind = .bookmark,
                locator: String, label: String, text: String? = nil, createdAt: String? = nil) {
        self.id = id; self.itemId = itemId; self.format = format; self.kind = kind
        self.locator = locator; self.label = label; self.text = text; self.createdAt = createdAt
    }
    public static let databaseColumnDecodingStrategy = DatabaseColumnDecodingStrategy.convertFromSnakeCase
    public static let databaseColumnEncodingStrategy = DatabaseColumnEncodingStrategy.convertToSnakeCase
    public mutating func didInsert(_ inserted: InsertionSuccess) { id = inserted.rowID }
}

extension LibraryDatabase {
    @discardableResult
    public func addBookmark(_ b: ReaderBookmark) throws -> ReaderBookmark {
        var b = b
        b.format = b.format.lowercased()
        b.createdAt = b.createdAt ?? Self.sqliteDate(Date())
        try db.write { try b.insert($0) }
        return b
    }

    /// Do livro naquele formato (o CFI de um EPUB nao vale no PDF), na
    /// ordem em que foram criados.
    public func bookmarks(itemId: Int64, format: String) throws -> [ReaderBookmark] {
        try db.read { d in
            try ReaderBookmark.filter(Column("item_id") == itemId && Column("format") == format.lowercased())
                .order(Column("id")).fetchAll(d)
        }
    }

    public func deleteBookmark(id: Int64) throws {
        _ = try db.write { try ReaderBookmark.deleteOne($0, key: id) }
    }
}
