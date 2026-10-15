import Foundation

/// "Procurar na página" (⌘F): acha o termo no texto da tela, como no
/// navegador — sem acento nem caixa, sem filtrar nada. Só marca.
public enum FindInPage {
    /// Faixas de `query` em `text` (vazias quando a busca está vazia).
    public static func ranges(of query: String, in text: String) -> [Range<String.Index>] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return [] }
        var out: [Range<String.Index>] = []
        var from = text.startIndex
        while from < text.endIndex,
              let r = text.range(of: q, options: [.caseInsensitive, .diacriticInsensitive],
                                 range: from..<text.endIndex) {
            out.append(r)
            from = r.upperBound
        }
        return out
    }
}
