import Foundation
import Testing
@testable import LibraryCore

@Test func secretsAreRedacted() {
    let s = "erro NSErrorFailingURLStringKey=https://www.googleapis.com/books/v1/volumes?q=isbn:1&maxResults=5&key=AIzaFAKEFAKE123, x"
    let r = Redact.secrets(s)
    #expect(!r.contains("AIzaFAKEFAKE123"))
    #expect(r.contains("&key=•••"))
    #expect(r.contains("maxResults=5"))
    #expect(Redact.secrets("https://x.test/?token=abc&q=1") == "https://x.test/?token=•••&q=1")
    #expect(Redact.secrets("sem segredo") == "sem segredo")
}

@Test func networkErrorDropsURL() {
    let url = URL(string: "https://www.googleapis.com/books/v1/volumes?key=AIzaFAKE")!
    let e = URLError(.cancelled, userInfo: [NSURLErrorFailingURLErrorKey: url])
    let clean = Redact.networkError(e)
    #expect(!"\(clean)".contains("AIzaFAKE"))
    #expect((clean as? URLError)?.code == .cancelled)
}
