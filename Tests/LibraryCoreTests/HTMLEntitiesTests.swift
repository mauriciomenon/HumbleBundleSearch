import Testing
@testable import LibraryCore

@Test func htmlEntitiesDecoded() {
    #expect(HTMLEntities.decode("to commit&#xa0;to taking") == "to commit to taking")
    #expect(HTMLEntities.decode("R&amp;D &quot;x&quot; &#8212; ok") == "R&D \"x\" — ok")
    // texto com & solto ou entidade desconhecida fica como esta
    #expect(HTMLEntities.decode("Q&A & more &foo; end") == "Q&A & more &foo; end")
    #expect(HTMLEntities.decode("sem entidade") == "sem entidade")
}
