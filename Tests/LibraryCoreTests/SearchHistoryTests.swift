import Testing
@testable import LibraryCore

/// Historico: mais recente primeiro, sem repetir, com teto; setas ↑/↓.
@Test func searchHistoryRecordsAndSteps() {
    var h: [String] = []
    h = SearchHistory.record("rust", in: h)
    h = SearchHistory.record("  python ", in: h)
    h = SearchHistory.record("Rust", in: h)          // repetida sobe, sem duplicar
    h = SearchHistory.record("x", in: h)             // curta demais
    #expect(h == ["Rust", "python"])
    for i in 0..<40 { h = SearchHistory.record("busca \(i)", in: h) }
    #expect(h.count == SearchHistory.limit && h.first == "busca 39")

    #expect(SearchHistory.step(nil, up: true, count: 3) == 0)   // rascunho → mais recente
    #expect(SearchHistory.step(0, up: true, count: 3) == 1)
    #expect(SearchHistory.step(2, up: true, count: 3) == 2)     // para na mais antiga
    #expect(SearchHistory.step(1, up: false, count: 3) == 0)
    #expect(SearchHistory.step(0, up: false, count: 3) == nil)  // volta ao rascunho
    #expect(SearchHistory.step(nil, up: true, count: 0) == nil)
}
