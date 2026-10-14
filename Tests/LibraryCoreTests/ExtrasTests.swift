import Foundation
import Testing
@testable import LibraryCore

/// Cupom, jogo, previa e revista: so na secao Extras, fora das contagens
/// e dos pendentes; o livro normal segue na biblioteca.
@Test func extrasStayOutOfLibraryAndCounts() async throws {
    let lib = try LibraryDatabase()
    let s = try await lib.upsertStore(name: "humble")
    let p = try await lib.upsertPurchase(Purchase(storeId: s, remoteKey: "k", title: "B"))
    func add(_ name: String, _ format: String) async throws {
        let id = try await lib.upsertItem(Item(purchaseId: p, remoteName: name,
                                               machineName: name.lowercased()))
        _ = try await lib.upsertDownload(Download(itemId: id, format: format))
    }
    try await add("Real Book", "pdf")
    try await add("Discount Coupon for 50% Off Premium Editions", "pdf")
    try await add("EARLY ACCESS PREVIEW: Heavy Wizardry 101", "pdf")
    try await add("Make: magazine premium Smart Home project collection", "pdf")
    try await add("SomeGame-1.0", "installer")

    let library = try await lib.itemRows(scope: .library).map(\.remoteName)
    let extras = Set(try await lib.itemRows(scope: .extras).map(\.remoteName))
    #expect(library == ["Real Book"])
    #expect(extras == ["Discount Coupon for 50% Off Premium Editions",
                       "EARLY ACCESS PREVIEW: Heavy Wizardry 101",
                       "Make: magazine premium Smart Home project collection",
                       "SomeGame-1.0"])
    // bundle mostra tudo o que veio nele
    #expect(try await lib.itemRows(purchaseId: p).count == 5)

    // pendente: so o livro de verdade (os outros nunca terao catalogo)
    let pending = try await lib.pendingItemIds()
    #expect(pending.count == 1)

    let st = try await lib.stats()
    #expect(st.totalItems == 1)
    #expect(st.totalExtras == 4)
}
