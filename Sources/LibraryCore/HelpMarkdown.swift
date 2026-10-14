import Foundation

/// Blocos do texto de Ajuda (Ajuda.md). O Text do SwiftUI so entende
/// markdown de linha; titulos, secoes e listas sao separados aqui.
public enum HelpMarkdown {
    public enum Block: Equatable, Sendable {
        case title(String), heading(String), bullet(String), paragraph(String)
    }

    /// Linhas seguidas viram um paragrafo; linha em branco separa;
    /// "# ", "## " e "- " abrem blocos proprios. Linha indentada logo
    /// depois de um item continua o item.
    public static func blocks(_ md: String) -> [Block] {
        var out: [Block] = []
        var para: [String] = []
        func flush() {
            if !para.isEmpty { out.append(.paragraph(para.joined(separator: " "))); para = [] }
        }
        for raw in md.components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { flush(); continue }
            if line.hasPrefix("## ") { flush(); out.append(.heading(String(line.dropFirst(3)))) }
            else if line.hasPrefix("# ") { flush(); out.append(.title(String(line.dropFirst(2)))) }
            else if line.hasPrefix("- ") { flush(); out.append(.bullet(String(line.dropFirst(2)))) }
            else if raw.hasPrefix("  "), para.isEmpty, case .bullet(let prev)? = out.last {
                out[out.count - 1] = .bullet(prev + " " + line)
            } else { para.append(line) }
        }
        flush()
        return out
    }
}
