import Foundation

/// Segredo nunca vai para log, terminal ou alerta. O erro de rede do
/// URLSession descreve a URL inteira — a do Google leva `key=` — e esse
/// texto ia para o registro de atividade (achado no ensaio de 14/10).
public enum Redact {
    /// Credenciais: escondidas na URL e em chave de JSON.
    static let params = ["key", "api_key", "apikey", "token", "access_token", "refresh_token",
                         "id_token", "client_secret", "code_verifier", "gamekey",
                         "signature", "x-amz-signature", "hmac"]
    /// So na URL: "code" (codigo de autorizacao) e "t" (link assinado da
    /// Humble). Em JSON sao diagnostico ("code":"invalid_grant") e ficam.
    static let urlOnly = ["code", "t"]

    /// "…?q=x&key=SEGREDO&y=1" → "…?q=x&key=•••&y=1"; tambem
    /// `"access_token":"…"` de corpo JSON, inclusive escapado (\"…\") dentro
    /// de texto de erro.
    public static func secrets(_ s: String) -> String {
        guard s.contains("=") || s.contains("\"") else { return s }
        var out = s
        for p in params + urlOnly {
            let e = NSRegularExpression.escapedPattern(for: p)
            out = out.replacingOccurrences(
                of: "((?:^|[?&;~\\s])\(e)=)[^&\\s,;\"'}\\\\]+", with: "$1•••",
                options: [.regularExpression, .caseInsensitive])
        }
        guard out.contains("\"") else { return out }
        for p in params {
            let e = NSRegularExpression.escapedPattern(for: p)
            out = out.replacingOccurrences(
                // valor consome escapes (\/ de "1\/\/SEGREDO"), menos \" que
                // fecha o valor no JSON escapado
                of: "(\\\\?\"\(e)\\\\?\"\\s*:\\s*\\\\?\")(?:[^\"\\\\]|\\\\[^\"])*", with: "$1•••",
                options: [.regularExpression, .caseInsensitive])
        }
        return out
    }

    /// Erro de rede sem URL/userInfo: o codigo basta pra decidir e pro log.
    static func networkError(_ error: Error) -> Error {
        guard let u = error as? URLError else { return error }
        return URLError(u.code)
    }

    /// Gamekey da Humble abre /downloads?key=… sem login: no log so o
    /// prefixo, que basta para achar o pedido na conta.
    static func gamekey(_ k: String) -> String {
        k.count > 4 ? String(k.prefix(4)) + "…" : "•••"
    }
}
