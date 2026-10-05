import Foundation
import Testing
@testable import LibraryCore

@Test func migrationsAndUpsertsAreIdempotent() async throws {
    let lib = try LibraryDatabase()

    let storeA = try await lib.upsertStore(name: "humble")
    #expect(storeA == (try await lib.upsertStore(name: "humble")))

    let purchase = Purchase(storeId: storeA, remoteKey: "gk1",
                            title: "Humble Tech Book Bundle: X",
                            purchasedAt: "2026-08-08", totalCents: 2000,
                            currency: "USD", remotePayload: "{}")
    let pid1 = try await lib.upsertPurchase(purchase)

    var renamed = purchase
    renamed.title = "Humble Tech Book Bundle: X (renamed)"
    #expect(pid1 == (try await lib.upsertPurchase(renamed)))

    let purchases = try await lib.purchases()
    #expect(purchases.count == 1)
    #expect(purchases[0].title == "Humble Tech Book Bundle: X (renamed)")
    #expect(purchases[0].syncedAt != nil)

    let item = Item(purchaseId: pid1, remoteName: "Some Book", machineName: "some_book")
    let itemId = try await lib.upsertItem(item)
    #expect(itemId == (try await lib.upsertItem(item)))
    #expect(try await lib.items(purchaseId: pid1).count == 1)

    let dl = Download(itemId: itemId, format: "pdf", sizeBytes: 1024, url: "https://x")
    #expect(try await lib.upsertDownload(dl) == (try await lib.upsertDownload(dl)))
    #expect(try await lib.downloads(itemId: itemId).count == 1)

    _ = try await lib.recordSync(source: "test", purchasesSeen: 1)
    let last = try await lib.lastSync()
    #expect(last?.source == "test")
    #expect(last?.purchasesSeen == 1)
}
