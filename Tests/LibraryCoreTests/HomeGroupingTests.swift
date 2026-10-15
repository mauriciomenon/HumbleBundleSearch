import Testing
@testable import LibraryCore

private func row(_ id: Int64, store: String? = nil, publisher: String? = nil,
                 year: String? = nil, rating: Int? = nil) -> ItemRow {
    ItemRow(id: id, remoteName: "L\(id)", machineName: "l\(id)", bundle: "B",
            purchasedAt: year.map { "\($0)-01-01" }, formats: nil, extras: nil, cover: nil,
            displayTitle: nil, authors: nil, publisher: publisher, store: store,
            needsEnrich: false, rating: rating)
}

/// Blocos da Home: ordem dos blocos por tipo, ordem das capas mantida
/// dentro do bloco, "sem …" no fim.
@Test func homeSectionsGroupAndOrder() {
    let rows = [row(1, store: "humble", year: "2023", rating: 3),
                row(2, store: "fanatical", year: "2025"),
                row(3, store: "humble", year: "2025", rating: 5),
                row(4, year: nil, rating: 3)]

    #expect(HomeGrouping.sections(rows, by: .none).map { $0.rows.map(\.id) } == [[1, 2, 3, 4]])

    let byStore = HomeGrouping.sections(rows, by: .store, storeName: { $0.uppercased() })
    #expect(byStore.map(\.id) == ["FANATICAL", "HUMBLE", "Sem loja"])
    #expect(byStore[1].rows.map(\.id) == [1, 3])

    let byYear = HomeGrouping.sections(rows, by: .year)
    #expect(byYear.map(\.id) == ["2025", "2023", "Sem data"])
    #expect(byYear[0].rows.map(\.id) == [2, 3])

    let byRating = HomeGrouping.sections(rows, by: .rating)
    #expect(byRating.map(\.id) == ["★★★★★", "★★★", "Sem avaliação"])
    #expect(byRating[1].rows.map(\.id) == [1, 4])
}
