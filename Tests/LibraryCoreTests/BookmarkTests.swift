import Testing
@testable import LibraryCore

/// Marcadores do leitor: por livro e formato, na ordem de criacao; apagar
/// o item leva os marcadores junto.
@Test func readerBookmarksAddListDelete() async throws {
    let lib = try LibraryDatabase()
    let store = try await lib.upsertStore(name: "humble")
    let p = try await lib.upsertPurchase(Purchase(storeId: store, remoteKey: "gk1", title: "Bundle",
                                                  purchasedAt: "2026-08-08", totalCents: 0,
                                                  currency: "USD", remotePayload: "{}"))
    let item = try await lib.upsertItem(Item(purchaseId: p, remoteName: "Livro", machineName: "a"))

    let b1 = try await lib.addBookmark(ReaderBookmark(itemId: item, format: "PDF", locator: "11",
                                                      label: "Página 12"))
    #expect(b1.id != nil && b1.createdAt != nil && b1.format == "pdf")
    try await lib.addBookmark(ReaderBookmark(itemId: item, format: "pdf", kind: .highlight,
                                             locator: "3:10,20,100,12", label: "Página 4",
                                             text: "trecho marcado"))
    try await lib.addBookmark(ReaderBookmark(itemId: item, format: "epub",
                                             locator: "epubcfi(/6/4!/4/2)", label: "Cap. 1"))

    let pdf = try await lib.bookmarks(itemId: item, format: "pdf")
    #expect(pdf.map(\.locator) == ["11", "3:10,20,100,12"])
    #expect(pdf[1].kind == .highlight && pdf[1].text == "trecho marcado")
    #expect(try await lib.bookmarks(itemId: item, format: "EPUB").count == 1)

    try await lib.deleteBookmark(id: b1.id!)
    #expect(try await lib.bookmarks(itemId: item, format: "pdf").map(\.kind) == [.highlight])

    try await lib.deleteItems([item])
    #expect(try await lib.bookmarks(itemId: item, format: "epub").isEmpty)
}
