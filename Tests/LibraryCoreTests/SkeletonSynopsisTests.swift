import Foundation
import Testing
import GRDB
@testable import LibraryCore

/// Esqueleto com ISBN e autor (identificado pela conferencia) busca sinopse
/// por ISBN; esqueleto sem autor continua de fora (ISBN nao confirmado).
@Test func skeletonWithAuthorGetsSynopsis() async throws {
    let lib = try LibraryDatabase()
    try await lib.db.write { d in
        try d.execute(sql: "INSERT INTO works(id, title) VALUES (1,'Com Autor'),(2,'Sem Autor')")
        try d.execute(sql: """
            INSERT INTO editions(id, work_id, isbn13, extras) VALUES
              (1, 1, '9781484297384', '{"skeleton":1}'),
              (2, 2, '9781484292068', '{"skeleton":1}')
            """)
        try d.execute(sql: "INSERT INTO authors(id, name) VALUES (1,'Jonathon Simpson')")
        try d.execute(sql: "INSERT INTO work_authors(work_id, author_id) VALUES (1,1)")
    }
    let asked = LockedSet()
    let n = try await lib.enrichDescriptions(
        isbnFetch: { isbn in
            asked.insert(isbn)
            var d = EditionDraft(); d.description = "Sinopse de \(isbn)"; d.isbn13 = isbn
            return d
        },
        olFetch: { _ in nil })
    #expect(n == 1)
    #expect(asked.values == ["9781484297384"])
    let desc = try await lib.db.read { d in
        try String.fetchOne(d, sql: "SELECT description FROM works WHERE id = 1")
    }
    #expect(desc == "Sinopse de 9781484297384")
}

final class LockedSet: @unchecked Sendable {
    private let lock = NSLock()
    private var set = Set<String>()
    func insert(_ s: String) { lock.withLock { _ = set.insert(s) } }
    var values: Set<String> { lock.withLock { set } }
}
