import Foundation
import Testing
import GRDB
@testable import LibraryCore

/// So acento/caixa/pontuacao igualam autores; fica a grafia com acento;
/// obra que tinha os dois fica com um; nomes com palavras diferentes
/// ("Ann A. Smith" x "Anna Smith", "JP" x "J P") nunca se fundem.
@Test func foldedAuthorsAreMerged() async throws {
    let lib = try LibraryDatabase()
    try await lib.db.write { d in
        try d.execute(sql: "INSERT INTO works(id, title) VALUES (1,'A'),(2,'B'),(3,'C')")
        try d.execute(sql: """
            INSERT INTO authors(id, name) VALUES
              (10,'Mikko Hypponen'),(11,'Mikko Hyppönen'),(12,'Ann A. Smith'),(13,'Anna Smith'),
              (14,'JP Vossen'),(15,'J P Vossen')
            """)
        try d.execute(sql: """
            INSERT INTO work_authors(work_id, author_id, position) VALUES
              (1,10,0),(1,11,1),(2,10,0),(3,12,0),(2,13,1),(3,14,1),(1,15,2)
            """)
    }
    #expect(try await lib.mergeFoldedAuthors() == 1)
    let names = try await lib.db.read { d in
        try String.fetchAll(d, sql: "SELECT name FROM authors ORDER BY name")
    }
    #expect(names == ["Ann A. Smith", "Anna Smith", "J P Vossen", "JP Vossen", "Mikko Hyppönen"])
    let hyppo = try await lib.db.read { d in
        try Int64.fetchAll(d, sql: """
            SELECT wa.work_id FROM work_authors wa JOIN authors a ON a.id = wa.author_id
            WHERE a.name = 'Mikko Hyppönen' ORDER BY wa.work_id
            """)
    }
    #expect(hyppo == [1, 2]) // obra 1 tinha os dois: fica um so
    #expect(try await lib.mergeFoldedAuthors() == 0) // idempotente
}
