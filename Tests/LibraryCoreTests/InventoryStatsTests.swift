import Testing
@testable import LibraryCore

/// Inventario visual 16/10: pedido sem preco nao vira barra de $0; extras
/// ficam fora de loja/formato/Pesquisa; "pdf 2" soma no PDF.
@Test func statsIgnoreUnknownPriceAndExtras() async throws {
    let lib = try LibraryDatabase()
    let humble = try await lib.upsertStore(name: "humble")
    let fan = try await lib.upsertStore(name: "fanatical")
    let paid = try await lib.upsertPurchase(Purchase(
        storeId: humble, remoteKey: "h", title: "H", purchasedAt: "2024-03-01",
        totalCents: 1500, currency: "USD"))
    // Fanatical sem preco: total_cents e currency NULL
    let free = try await lib.upsertPurchase(Purchase(
        storeId: fan, remoteKey: "f", title: "F", purchasedAt: "2024-05-01"))

    let book = try await lib.upsertItem(Item(purchaseId: paid, remoteName: "Real Book",
                                             machineName: "realbook"))
    _ = try await lib.upsertDownload(Download(itemId: book, format: "pdf"))
    _ = try await lib.upsertDownload(Download(itemId: book, format: "pdf 2"))
    _ = try await lib.upsertDownload(Download(itemId: book, format: "epub"))
    let game = try await lib.upsertItem(Item(purchaseId: free, remoteName: "SomeGame-1.0",
                                             machineName: "somegame"))
    _ = try await lib.upsertDownload(Download(itemId: game, format: "installer"))

    let s = try await lib.stats()
    #expect(s.spendPerYear == [StatPoint(label: "2024 USD", value: 15.0)])
    #expect(s.itemsPerStore == [StatPoint(label: "humble", value: 1)])
    // livros por formato: "pdf" + "pdf 2" do mesmo livro contam 1
    #expect(s.filesPerFormat == [StatPoint(label: "epub", value: 1),
                                 StatPoint(label: "pdf", value: 1)])

    #expect(try await lib.searchBooks().count == 2)
    #expect(try await lib.searchBooks(includeExtras: false).map(\.id) == [book])
}
