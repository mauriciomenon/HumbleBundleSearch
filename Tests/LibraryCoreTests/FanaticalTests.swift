import Foundation
import Testing
import GRDB
@testable import LibraryCore

/// Pedido no formato de GET /api/user/orders/<id> (campos verificados em 14/10).
let fanaticalOrderJSON = """
{"_id":"66c337a65dda990a8dd11dfc","date":"2024-08-19T12:00:00.000Z","status":"COMPLETE",
 "payment":{"status":"paid","stotal":20,"vat":2,"total":22.93},
 "items":[
  {"_id":"i1","name":"Hands-On Data Preprocessing in Python","type":"book","cover":"https://cdn.x/c1.jpg",
   "bundles":[],"drm":{"drm_free":true},
   "downloads":[{"_id":"d1","files":[
      {"_id":"f1","format":"pdf","md5":"aaa","size":50832478,"path":"cbd8.Hands-On.pdf"},
      {"_id":"f2","format":"epub","md5":"bbb","size":39672618,"path":"4f56.Hands-On.epub"}]}]},
  {"_id":"i2","name":"Summer Sale - Free Bonus","type":"game","bundles":[],"downloads":[]},
  {"_id":"b1","name":"C++ 4th Edition Bundle","type":"bundle","downloads":[],
   "bundles":[{"games":[
     {"_id":"n1","name":"Modern CMake for C++","type":"book","downloads":[{"files":[
        {"_id":"nf1","format":"pdf","md5":"ccc","size":10},
        {"_id":"nf2","format":"mixed","md5":"ddd","size":20,"path":"x.zip"}]}]},
     {"_id":"n2","name":"Packt Voucher","type":"voucher","downloads":[]}]}]}
 ]}
"""

@Test func fanaticalOrderImports() async throws {
    let order = try Fanatical.decodeOrder(Data(fanaticalOrderJSON.utf8))
    #expect(order.items.count == 3)

    let lib = try LibraryDatabase()
    let r = try await lib.importFanatical([order])
    // livro avulso + bonus + (livro + voucher de dentro do pacote); o pacote nao e item
    #expect(r == LibraryDatabase.FanaticalResult(orders: 1, items: 4, files: 4, games: 2))
    // reimportar nao duplica
    let again = try await lib.importFanatical([order])
    #expect(again.items == 4)

    let (items, urls, formats, purchases) = try await lib.db.read { d in
        (try Int.fetchOne(d, sql: "SELECT COUNT(*) FROM items"),
         try String.fetchAll(d, sql: "SELECT url FROM downloads ORDER BY md5"),
         try String.fetchAll(d, sql: "SELECT format FROM downloads ORDER BY md5"),
         try String.fetchAll(d, sql: "SELECT title FROM purchases ORDER BY title"))
    }
    #expect(items == 4)
    #expect(urls == ["fanatical:66c337a65dda990a8dd11dfc/f1", "fanatical:66c337a65dda990a8dd11dfc/f2",
                     "fanatical:66c337a65dda990a8dd11dfc/nf1", "fanatical:66c337a65dda990a8dd11dfc/nf2"])
    #expect(formats == ["pdf", "epub", "pdf", "zip"]) // "mixed" vira zip
    // pacote e avulso viram compra com o proprio nome (igual ao Humble)
    #expect(purchases == ["C++ 4th Edition Bundle", "Hands-On Data Preprocessing in Python",
                          "Summer Sale - Free Bonus"])
    let icon = try await lib.db.read { d in
        try String.fetchOne(d, sql: "SELECT json_extract(extras,'$.icon') FROM items WHERE remote_name LIKE 'Hands-On%'")
    }
    #expect(icon == "https://cdn.x/c1.jpg") // URL completa fica como veio
    #expect(Fanatical.coverURL("a.jpeg") == "https://fanatical.imgix.net/product/original/a.jpeg")

    // livros na biblioteca; bonus e voucher so em Extras, fora dos pendentes
    #expect(Set(try await lib.itemRows(scope: .library).map(\.remoteName))
            == ["Hands-On Data Preprocessing in Python", "Modern CMake for C++"])
    #expect(Set(try await lib.itemRows(scope: .extras).map(\.remoteName))
            == ["Summer Sale - Free Bonus", "Packt Voucher"])
    #expect(try await lib.pendingItemIds().count == 2)
    // --download --store fanatical: todos os itens da loja
    #expect(try await lib.itemIds(store: "fanatical").count == 4)
    #expect(try await lib.itemIds(store: "humble").isEmpty)
    #expect(try await lib.storeNames() == ["fanatical"])
    // download por loja
    #expect(try await lib.downloadPlan(formats: ["pdf"], store: "fanatical").count == 2)
    #expect(try await lib.downloadPlan(formats: ["pdf"], store: "humble").isEmpty)
    #expect(try await lib.downloadPlan(formats: ["pdf"]).count == 2)
    // bundles por loja: ordem estavel com a loja na frente
    #expect(try await lib.purchaseRows(sort: .store).allSatisfy { $0.store == "fanatical" })
}

@Test func fanaticalLinksResolveAtDownloadTime() async {
    func pf(_ url: String?) -> PlannedFile {
        PlannedFile(downloadId: 1, gamekey: "fanatical:o1", title: "Livro", format: "pdf",
                    url: url, md5: nil, sizeBytes: nil, localPath: nil)
    }
    let q = [pf("fanatical:o1/f1"), pf("https://dl.humble.com/x.pdf")]
    let ok = await LibraryDatabase.resolveStoreLinks(q) { o, f in
        URL(string: "https://fan-dl.test/uploads/cbd8c8a82e8966e25a3d79bc686e685e.Livro.pdf?X-Amz-Signature=s&o=\(o)&f=\(f)")!
    }
    #expect(ok[0].url?.hasPrefix("https://fan-dl.test/") == true)
    #expect(ok[0].url?.contains("o=o1&f=f1") == true)
    #expect(ok[1].url == "https://dl.humble.com/x.pdf") // Humble intocado
    // falha ao pedir o link: fica sem link (relatorio mostra), nao quebra a fila
    let bad = await LibraryDatabase.resolveStoreLinks(q) { _, _ in throw URLError(.timedOut) }
    #expect(bad[0].url == nil && bad[1].url != nil)
    // nome final sem o md5 que a Fanatical poe na frente
    let name = LibraryDatabase.fileName(for: q[0], url: URL(string: ok[0].url!)!)
    #expect(name == "Livro.pdf")
}

@Test func fanaticalHostCheck() {
    #expect(Fanatical.isOwnHost("www.fanatical.com"))
    #expect(Fanatical.isOwnHost("fanatical.com"))
    #expect(!Fanatical.isOwnHost("evilfanatical.com"))
    #expect(!Fanatical.isOwnHost("fanatical.com.evil.net"))
    #expect(!Fanatical.isOwnHost(nil))
}

@Test func fanaticalLinkRoundTrip() {
    let l = Fanatical.link(order: "o1", file: "f9")
    #expect(Fanatical.parseLink(l)! == ("o1", "f9"))
    #expect(Fanatical.parseLink("https://x/y") == nil)
}

/// Seguranca 16/10: nome vindo do link com extensao executavel nao chega a
/// pasta de livros (duplo clique no Finder rodaria o "livro").
@Test func downloadNameRejectsExecutableExtensions() {
    let f = PlannedFile(downloadId: 1, gamekey: "k", title: "Livro", format: "PDF",
                        url: nil, md5: nil, sizeBytes: nil, localPath: nil)
    #expect(LibraryDatabase.fileName(for: f, url: URL(string: "https://cdn.x/a/livro.pdf")!) == "livro.pdf")
    #expect(LibraryDatabase.fileName(for: f, url: URL(string: "https://cdn.x/a/livro.command")!) == "Livro.pdf")
    #expect(LibraryDatabase.fileName(for: f, url: URL(string: "https://cdn.x/a/Setup.APP")!) == "Livro.pdf")
    #expect(LibraryDatabase.fileName(for: f, url: URL(string: "https://cdn.x/a/..%2F..%2Fx.pdf")!) == "-..-x.pdf")
    // fora da lista permitida (lista de bloqueio esquecia .webloc), espaco
    // final que o sanitize apara, e formato do servidor nao permitido
    #expect(LibraryDatabase.fileName(for: f, url: URL(string: "https://cdn.x/a/x.webloc")!) == "Livro.pdf")
    #expect(LibraryDatabase.fileName(for: f, url: URL(string: "https://cdn.x/a/x.command%20")!) == "Livro.pdf")
    var bad = f; bad.format = "command"
    #expect(LibraryDatabase.fileName(for: bad, url: URL(string: "https://cdn.x/a/x.sh")!) == "Livro.bin")
    var two = f; two.format = "PDF 2"
    #expect(LibraryDatabase.fileName(for: two, url: URL(string: "https://cdn.x/a/semext")!) == "Livro.pdf")
}
