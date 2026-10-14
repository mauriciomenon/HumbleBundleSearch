import Foundation
import Testing
@testable import LibraryCore

/// Fonte desligada em Ajustes: o portao recusa sem rede e a cadeia pula a
/// fonte sem tratar como falha (senao todo livro ficaria "tenta de novo").
@Test func disabledSourceIsSkippedNotFailed() async throws {
    let g = MetadataSourceGroup.brasilapi
    #expect(MetadataSourceGroup.group(forHost: "brasilapi.com.br") == g)
    #expect(MetadataSourceGroup.group(forHost: "www.oreilly.com") == nil)
    let before = g.isEnabled
    defer { g.setEnabled(before) }

    g.setEnabled(false)
    #expect(!g.isEnabled)
    await #expect(throws: SourceDisabled.self) {
        _ = try await RateGate().data(from: URL(string: "https://brasilapi.com.br/api/isbn/v1/9788575228050")!)
    }
    // cadeia: desligada + outra que responde "nada" = nao achou (nil), nao Unreachable
    let chain: [(name: String, fetch: MetadataSources.Source)] = [
        ("off", { _ in throw SourceDisabled(group: g) }),
        ("ok", { _ in nil }),
    ]
    let r = try await MetadataSources.first(chain, "x") { _ in true }
    #expect(r == nil)

    g.setEnabled(true)
    #expect(g.isEnabled)
}
