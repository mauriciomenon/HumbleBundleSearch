import Foundation

/// Historico de buscas: mais recente primeiro, sem repetir (ignora caixa e
/// espacos), no maximo `limit`. Navegacao com setas como no Terminal: ↑
/// vai pra mais antiga, ↓ volta; passar da mais nova devolve o rascunho.
public enum SearchHistory {
    public static let limit = 30

    public static func record(_ query: String, in list: [String]) -> [String] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard q.count >= 2 else { return list }
        let key = q.lowercased()
        return Array(([q] + list.filter { $0.lowercased() != key }).prefix(limit))
    }

    /// `index` nil = editando o rascunho. Devolve o novo indice (nil =
    /// rascunho) — ↑ a partir do rascunho vai pra mais recente (0).
    public static func step(_ index: Int?, up: Bool, count: Int) -> Int? {
        guard count > 0 else { return nil }
        if up { return min((index.map { $0 + 1 }) ?? 0, count - 1) }
        guard let i = index, i > 0 else { return nil }
        return i - 1
    }
}
