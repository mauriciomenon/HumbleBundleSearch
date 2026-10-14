import Foundation

/// Conferir a chave do Google Books com uma busca de verdade e dizer em
/// portugues o que esta errado — "salvo" nao provava que a chave funcionava.
public enum GoogleBooksKey {
    /// Onde criar: ativar a Books API no projeto e gerar a chave.
    public static let enableURL = URL(string: "https://console.cloud.google.com/apis/library/books.googleapis.com")!
    public static let credentialsURL = URL(string: "https://console.cloud.google.com/apis/credentials")!

    public enum Result: Equatable, Sendable {
        case ok
        case invalid          // chave nao existe / digitada errado
        case apiDisabled      // Books API nao ativada no projeto
        case quota            // cota do dia acabou
        case other(String)
    }

    public static func check(
        _ key: String,
        fetch: @Sendable (URLRequest) async throws -> (Data, URLResponse) = { try await URLSession.shared.data(for: $0) }
    ) async -> Result {
        var c = URLComponents(string: "https://www.googleapis.com/books/v1/volumes")!
        c.queryItems = [.init(name: "q", value: "isbn:9781492077213"), .init(name: "key", value: key)]
        do {
            let (data, resp) = try await fetch(URLRequest(url: c.url!))
            return interpret(status: (resp as? HTTPURLResponse)?.statusCode ?? 0, body: data)
        } catch {
            return .other(Redact.secrets(error.localizedDescription))
        }
    }

    static func interpret(status: Int, body: Data) -> Result {
        if status == 200 { return .ok }
        let text = String(decoding: body, as: UTF8.self)
        if text.contains("API_KEY_INVALID") || text.contains("API key not valid") { return .invalid }
        if text.contains("SERVICE_DISABLED") || text.contains("has not been used") || text.contains("is disabled") {
            return .apiDisabled
        }
        if status == 429 || text.contains("RATE_LIMIT_EXCEEDED") || text.contains("Quota exceeded") { return .quota }
        return .other("HTTP \(status)")
    }

    public static func message(_ r: Result) -> String {
        switch r {
        case .ok: "Chave funcionando: o Google respondeu a uma busca de teste."
        case .invalid: "O Google não reconhece esta chave. Confira se copiou a chave inteira."
        case .apiDisabled: "A chave existe, mas a Books API não está ativada no projeto. Use “1. Ativar a Books API”."
        case .quota: "A chave funciona, mas a cota do dia acabou. Volta a funcionar amanhã."
        case .other(let s): "Não foi possível testar: \(s)"
        }
    }
}
