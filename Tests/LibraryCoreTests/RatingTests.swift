import Testing
@testable import LibraryCore

/// Estrelas: valem para todas as copias da obra, sobrevivem ao sync
/// (upsert do item), filtram e ordenam as duas listas.
@Test func ratingSharedByCopiesFiltersAndSorts() async throws {
    let lib = try LibraryDatabase()
    let s = try await lib.upsertStore(name: "humble")
    let p1 = try await lib.upsertPurchase(Purchase(storeId: s, remoteKey: "a", title: "Bundle A"))
    let p2 = try await lib.upsertPurchase(Purchase(storeId: s, remoteKey: "b", title: "Bundle B"))
    let a1 = try await lib.upsertItem(Item(purchaseId: p1, remoteName: "Alpha", machineName: "a1"))
    let a2 = try await lib.upsertItem(Item(purchaseId: p2, remoteName: "Alpha", machineName: "a2"))
    let b = try await lib.upsertItem(Item(purchaseId: p1, remoteName: "Beta", machineName: "b"))
    _ = try await lib.enrichMissing { title, _ in
        var d = EditionDraft(); d.title = title
        d.isbn13 = title == "Alpha" ? "9780000000019" : "9780000000002"
        return d
    }

    try await lib.setRating(itemId: a1, 4)
    // a outra copia da mesma obra recebe a mesma nota; Beta continua sem
    let rows = try await lib.itemRows()
    #expect(rows.first { $0.id == a2 }?.rating == 4)
    #expect(rows.first { $0.id == b }?.rating == nil)

    // sync de novo (upsert do mesmo item) nao apaga a avaliacao
    _ = try await lib.upsertItem(Item(purchaseId: p1, remoteName: "Alpha", machineName: "a1"))
    #expect(try await lib.itemRows().first { $0.id == a1 }?.rating == 4)

    // filtro: >= 4, e "sem avaliacao" (0)
    #expect(Set(try await lib.itemRows(minRating: 4).map(\.id)) == [a1, a2])
    #expect(try await lib.itemRows(minRating: 5).isEmpty)
    #expect(try await lib.itemRows(minRating: 0).map(\.id) == [b])
    #expect(try await lib.workRows(minRating: 4).map(\.title) == ["Alpha"])
    #expect(try await lib.workRows(minRating: 0).map(\.title) == ["Beta"])

    // ordem: avaliados primeiro (maior nota antes), sem nota no fim
    try await lib.setRating(itemId: b, 5)
    #expect(try await lib.itemRows(sort: .rating).map(\.id).first == b)
    #expect(try await lib.workRows(sort: .rating).map(\.title) == ["Beta", "Alpha"])

    // obra inteira pela lista Obras; 0/nil limpa; fora de 1-5 limpa
    let alpha = try await lib.workRows().first { $0.title == "Alpha" }!
    try await lib.setRating(workId: alpha.id, 2)
    #expect(try await lib.itemRows().filter { $0.rating == 2 }.count == 2)
    try await lib.setRating(itemId: a2, nil)
    #expect(try await lib.itemRows(minRating: 0).count == 2)
    try await lib.setRating(itemId: b, 9)
    #expect(try await lib.itemRows().first { $0.id == b }?.rating == nil)
}

/// Copia nova da obra (sync depois da nota) chega sem estrelas: no HAVING o
/// nome "rating" resolvia para items.rating dessa copia, nao para a nota da
/// obra — obra de 5 estrelas aparecia em "sem avaliacao".
@Test func workRatingFilterUsesWholeWork() async throws {
    let lib = try LibraryDatabase()
    let s = try await lib.upsertStore(name: "humble")
    let p1 = try await lib.upsertPurchase(Purchase(storeId: s, remoteKey: "a", title: "Bundle A"))
    let a1 = try await lib.upsertItem(Item(purchaseId: p1, remoteName: "Alpha", machineName: "a1"))
    _ = try await lib.enrichMissing { t, _ in var d = EditionDraft(); d.title = t; d.isbn13 = "9780000000019"; return d }
    try await lib.setRating(itemId: a1, 5)
    let p2 = try await lib.upsertPurchase(Purchase(storeId: s, remoteKey: "b", title: "Bundle B"))
    let a2 = try await lib.upsertItem(Item(purchaseId: p2, remoteName: "Alpha", machineName: "a2"))
    _ = try await lib.enrichMissing { t, _ in var d = EditionDraft(); d.title = t; d.isbn13 = "9780000000019"; return d }
    #expect(try await lib.itemRows().first { $0.id == a2 }?.rating == nil)
    #expect(try await lib.workRows(minRating: 0).isEmpty)
    #expect(try await lib.workRows(minRating: 5).map(\.title) == ["Alpha"])
}
