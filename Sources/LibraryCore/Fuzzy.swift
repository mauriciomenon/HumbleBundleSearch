import Foundation

public enum Fuzzy {
    /// fzf-lite: todos os chars do padrão aparecem em ordem no alvo
    /// (ambos normalizados — sem acento/caixa). Score menor = melhor:
    /// penaliza gaps entre matches e comprimento excedente do alvo.
    /// ponytail: subsequence matching em vez de Levenshtein — O(n),
    /// zero tabelas extras; upgrade = edit-distance se usuários pedirem typos.
    public static func score(_ pattern: String, in target: String) -> Int? {
        let p = Array(LibraryDatabase.normalizeTitle(pattern))
        guard !p.isEmpty else { return nil } // vazio nao e match em tudo
        let t = Array(LibraryDatabase.normalizeTitle(target))
        var ti = t.startIndex
        var score = 0
        for pc in p {
            guard let found = t[ti...].firstIndex(of: pc) else { return nil }
            score += t.distance(from: ti, to: found) * 2
            ti = t.index(after: found)
        }
        return score + (t.count - p.count) / 4
    }
}
