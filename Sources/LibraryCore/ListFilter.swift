import Foundation

/// Filtro rapido (⌘F) dentro de uma lista ja na tela — livros de um bundle,
/// relatorio do Comparar bundle. Sem banco: cada palavra digitada tem que
/// aparecer em algum dos campos, sem diferenciar acento nem caixa.
public enum ListFilter {
    public static func matches(_ query: String, _ fields: [String?]) -> Bool {
        let words = fold(query).split(separator: " ")
        guard !words.isEmpty else { return true }
        let hay = fold(fields.compactMap { $0 }.joined(separator: " "))
        return words.allSatisfy { hay.contains($0) }
    }

    static func fold(_ s: String) -> String {
        s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
    }
}
