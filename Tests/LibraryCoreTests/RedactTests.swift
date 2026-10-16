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

/// Red team 16/10: parametros de OAuth, link assinado da Humble (t=st=…~hmac=)
/// e chaves em corpo JSON tambem saem do log.
@Test func redactCoversOAuthSignedLinksAndJSON() {
    let r = Redact.secrets("https://dl.humble.com/a.pdf?gamekey=G1&t=st=1~exp=2~hmac=abc&ttl=3 code=x")
    #expect(!r.contains("G1") && !r.contains("hmac=abc") && r.contains("ttl=3"))
    #expect(Redact.secrets("https://o/?code=4/abc&state=s") == "https://o/?code=•••&state=s")
    #expect(Redact.secrets(#"{"access_token":"FAKE-TOKEN","expires_in":3599}"#) == #"{"access_token":"•••","expires_in":3599}"#)
    #expect(Redact.secrets(#"{"refresh_token" : "1//r"}"#).contains("•••"))
}


/// Red team 16/10 (2a rodada): "code" em JSON e diagnostico e fica; JSON
/// escapado dentro de texto de erro tambem tem o token escondido.
@Test func redactKeepsDiagnosticsAndHandlesEscapedJSON() {
    #expect(Redact.secrets(#"{"error":"x","code":"invalid_grant"}"#) == #"{"error":"x","code":"invalid_grant"}"#)
    let escaped = #"server(\"{\"access_token\":\"FAKE-TOKEN\",\"expires_in\":1}\")"#
    let r = Redact.secrets(escaped)
    #expect(!r.contains("FAKE-TOKEN") && r.contains("expires_in"))
}


/// Red team 16/10 (3a): credencial no inicio do texto (corpo de formulario).
@Test func redactAtStartOfText() {
    #expect(Redact.secrets("refresh_token=SEGREDO&grant_type=refresh_token") == "refresh_token=•••&grant_type=refresh_token")
}


/// Revisao 16/10 (codex): barras escapadas no valor JSON nao vazam.
@Test func redactEscapedSlashesInJSON() {
    let r = Redact.secrets(#"{"refresh_token":"1\/\/SEGREDO","x":1}"#)
    #expect(!r.contains("SEGREDO") && r.contains(#""x":1"#))
}
