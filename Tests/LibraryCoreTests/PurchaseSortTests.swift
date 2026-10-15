import Testing
@testable import LibraryCore

/// Bundles: por data, por nome e por loja, nas duas direcoes; a ordem das
/// lojas entre si nao inverte.
@Test func purchaseSortDirections() async throws {
    let lib = try LibraryDatabase()
    let h = try await lib.upsertStore(name: "humble")
    let f = try await lib.upsertStore(name: "fanatical")
    for (s, key, title, date) in [(h, "a", "Alfa", "2023-01-01"), (h, "b", "Beta", "2025-01-01"),
                                  (f, "c", "Gama", "2024-01-01")] {
        _ = try await lib.upsertPurchase(Purchase(storeId: s, remoteKey: key, title: title, purchasedAt: date))
    }
    func titles(_ s: LibraryDatabase.PurchaseSort, _ r: Bool) async throws -> [String] {
        try await lib.purchaseRows(sort: s, reversed: r).map(\.title)
    }
    #expect(try await titles(.recent, false) == ["Beta", "Gama", "Alfa"])
    #expect(try await titles(.recent, true) == ["Alfa", "Gama", "Beta"])
    #expect(try await titles(.title, false) == ["Alfa", "Beta", "Gama"])
    #expect(try await titles(.title, true) == ["Gama", "Beta", "Alfa"])
    #expect(try await titles(.store, false) == ["Gama", "Beta", "Alfa"])
    #expect(try await titles(.store, true) == ["Gama", "Alfa", "Beta"])
}
