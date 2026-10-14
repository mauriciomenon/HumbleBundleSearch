import Testing
@testable import LibraryCore

/// Uma leitura por item por processo: o Keychain pedia acesso a cada
/// redesenho dos Ajustes e a cada chamada ao Google (14/10).
@Test func keychainReadsEachItemOnce() {
    final class Count: @unchecked Sendable { var n = 0 }
    let reads = Count()
    let saved = Keychain.reader
    defer { Keychain.reader = saved; Keychain.resetCache() }
    Keychain.resetCache()
    Keychain.reader = { _ in reads.n += 1; return "segredo" }
    #expect(Keychain.get(account: "teste.cache") == "segredo")
    #expect(Keychain.get(account: "teste.cache") == "segredo")
    #expect(reads.n == 1)
    // ausencia tambem fica guardada: negar o acesso nao repete o pedido
    Keychain.reader = { _ in reads.n += 1; return nil }
    #expect(Keychain.get(account: "teste.ausente") == nil)
    #expect(Keychain.get(account: "teste.ausente") == nil)
    #expect(reads.n == 2)
}
