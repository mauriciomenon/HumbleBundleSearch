import Foundation
import Testing
@testable import LibraryCore

/// Gamekey da Humble no log: so o prefixo, nunca a chave inteira.
@Test func gamekeyIsTruncated() {
    let k = "ABCDEFGH12345678"
    #expect(Redact.gamekey(k) == "ABCD…")
    #expect(!Redact.gamekey(k).contains("EFGH"))
    #expect(Redact.gamekey("AB") == "•••")
}

/// A URL do pedido leva o gamekey no caminho, fora do alcance do secrets.
@Test func networkErrorDropsGamekeyFromOrderURL() {
    let url = URL(string: "https://www.humblebundle.com/api/v1/order/ABCDEFGH12345678?all_tpkds=true")!
    let e = URLError(.timedOut, userInfo: [NSURLErrorFailingURLErrorKey: url])
    let clean = Redact.networkError(e)
    #expect(!"\(clean)".contains("ABCDEFGH12345678"))
    #expect((clean as? URLError)?.code == .timedOut)
}
