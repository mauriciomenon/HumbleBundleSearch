import Foundation
import Testing
import GRDB
@testable import LibraryCore

/// O upsert de downloads (o mesmo SQL do erro de 14/10) com um md5 que o
/// arquivo ja teve nao pode abortar: o gatilho do historico de md5 nao gera
/// conflito. Todo md5 visto fica no historico.
@Test func downloadUpsertWithKnownMD5DoesNotAbort() async throws {
    let lib = try LibraryDatabase()
    let s = try await lib.upsertStore(name: "fanatical")
    let p = try await lib.upsertPurchase(Purchase(storeId: s, remoteKey: "k", title: "B"))
    let item = try await lib.upsertItem(Item(purchaseId: p, remoteName: "Livro", machineName: "m"))
    let a = String(repeating: "a", count: 32), b = String(repeating: "b", count: 32)
    try await lib.db.write { d in
        for md5 in [a, a, b, a] {
            try d.execute(sql: """
                INSERT INTO downloads(item_id,format,size_bytes,url,local_path,md5,extras)
                VALUES(?,?,?,?,?,?,?)
                ON CONFLICT(item_id,format) DO UPDATE SET
                size_bytes=COALESCE(excluded.size_bytes, downloads.size_bytes),
                url=COALESCE(excluded.url, downloads.url),
                local_path=COALESCE(excluded.local_path, downloads.local_path),
                md5=COALESCE(excluded.md5, downloads.md5),
                extras=COALESCE(excluded.extras, downloads.extras)
                """, arguments: [item, "pdf", 10, "fanatical:o/f", nil, md5, nil])
        }
    }
    let history = try await lib.db.read { d in
        try String.fetchAll(d, sql: "SELECT md5 FROM download_md5s ORDER BY md5")
    }
    #expect(history == [a, b])
}

/// Dois arquivos do mesmo formato no mesmo produto nao se sobrescrevem.
@Test func fanaticalSameFormatTwiceKeepsBoth() async throws {
    let json = """
    {"_id":"o1","date":"2024-01-01","items":[{"_id":"i1","name":"Livro","type":"book",
     "downloads":[{"files":[{"_id":"f1","format":"pdf","md5":"\(String(repeating: "a", count: 32))","size":1},
                            {"_id":"f2","format":"pdf","md5":"\(String(repeating: "b", count: 32))","size":2}]}]}]}
    """
    let lib = try LibraryDatabase()
    try await lib.importFanatical([try Fanatical.decodeOrder(Data(json.utf8))])
    let formats = try await lib.db.read { d in
        try String.fetchAll(d, sql: "SELECT format FROM downloads ORDER BY format")
    }
    #expect(formats == ["pdf", "pdf 2"])
    // marcar "pdf" no download inclui o "pdf 2"
    #expect(try await lib.downloadPlan(formats: ["pdf"]).map(\.format) == ["pdf", "pdf 2"])
}
