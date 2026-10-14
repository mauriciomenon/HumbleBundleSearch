import Foundation
import Testing
import GRDB
@testable import LibraryCore

/// Autores que so diferem em acento/caixa/espaco viram um so; fica a
/// grafia com acento; obra que tinha os dois fica com um; nada se perde.
@Test func foldedAuthorsAreMerged() async throws {
    let lib = try LibraryDatabase()
    try await lib.db.write { d in
        try d.execute(sql: "INSERT INTO works(id, title) VALUES (1,'A'),(2,'B'),(3,'C')")
        try d.execute(sql: """
            INSERT INTO authors(id, name) VALUES
              (10,'Mikko Hypponen'),(11,'Mikko Hyppönen'),(12,'JP Vossen'),(13,'J P Vossen'),(14,'Outra Pessoa')
            """)
        try d.execute(sql: """
            INSERT INTO work_authors(work_id, author_id, position) VALUES
              (1,10,0),(1,11,1),(2,10,0),(3,12,0),(3,14,1),(2,13,1)
            """)
    }
    #expect(try await lib.mergeFoldedAuthors() == 2)
    let (names, links) = try await lib.db.read { d in
        (try String.fetchAll(d, sql: "SELECT name FROM authors ORDER BY name"),
         try Row.fetchAll(d, sql: """
            SELECT wa.work_id, a.name FROM work_authors wa JOIN authors a ON a.id = wa.author_id
            ORDER BY wa.work_id, a.name
            """).map { "\($0["work_id"] as Int64):\($0["name"] as String)" })
    }
    #expect(names == ["JP Vossen", "Mikko Hyppönen", "Outra Pessoa"])
    #expect(links == ["1:Mikko Hyppönen", "2:JP Vossen", "2:Mikko Hyppönen",
                      "3:JP Vossen", "3:Outra Pessoa"])
    #expect(try await lib.mergeFoldedAuthors() == 0) // idempotente
}
