import Foundation

/// Segredo nunca vai para log, terminal ou alerta. O erro de rede do
/// URLSession descreve a URL inteira — a do Google leva `key=` — e esse
/// texto ia para o registro de atividade (achado no ensaio de 14/10).
public enum Redact {
    static let params = ["key", "api_key", "apikey", "token", "access_token"]

    /// "…?q=x&key=SEGREDO&y=1" → "…?q=x&key=•••&y=1"
    public static func secrets(_ s: String) -> String {
        guard s.contains("=") else { return s }
        var out = s
        for p in params {
            out = out.replacingOccurrences(
                of: "([?&;]\(p)=)[^&\\s,;\"'}]+", with: "$1•••",
                options: [.regularExpression, .caseInsensitive])
        }
        return out
    }

    /// Erro de rede sem URL/userInfo: o codigo basta pra decidir e pro log.
    static func networkError(_ error: Error) -> Error {
        guard let u = error as? URLError else { return error }
        return URLError(u.code)
    }
}
