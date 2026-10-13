import Foundation
import Testing
@testable import LibraryCore

/// Respostas reais do Google viram mensagem certa (nao "salvo" generico).
@Test func googleKeyCheckInterpretsResponses() async {
    func body(_ s: String) -> Data { Data(s.utf8) }
    #expect(GoogleBooksKey.interpret(status: 200, body: body("{}")) == .ok)
    #expect(GoogleBooksKey.interpret(status: 400, body: body(#"{"error":{"message":"API key not valid. Please pass a valid API key.","details":[{"reason":"API_KEY_INVALID"}]}}"#)) == .invalid)
    #expect(GoogleBooksKey.interpret(status: 403, body: body(#"{"error":{"message":"Books API has not been used in project 1 before or it is disabled.","details":[{"reason":"SERVICE_DISABLED"}]}}"#)) == .apiDisabled)
    #expect(GoogleBooksKey.interpret(status: 429, body: body("{}")) == .quota)
    #expect(GoogleBooksKey.interpret(status: 500, body: body("x")) == .other("HTTP 500"))
    // a chave vai na URL da busca de teste
    let r = await GoogleBooksKey.check("ABC") { req in
        #expect(req.url?.query?.contains("key=ABC") == true)
        return (Data(), HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }
    #expect(r == .ok)
}
