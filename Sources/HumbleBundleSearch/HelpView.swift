import SwiftUI
import LibraryCore

/// Ajuda (menu Ajuda, ⌘?): guia de uso e de seguranca em Resources/Ajuda.md.
struct HelpView: View {
    private let blocks = HelpMarkdown.blocks(HelpView.load())

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(Array(blocks.enumerated()), id: \.offset) { _, b in
                    switch b {
                    case .title(let s):
                        Text(s).font(rounded(.largeTitle, weight: .bold))
                    case .heading(let s):
                        Text(s).font(rounded(.title3, weight: .semibold))
                            .foregroundStyle(Palette.accent).padding(.top, 8)
                    case .bullet(let s):
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text("•").foregroundStyle(.secondary)
                            Text(Self.inline(s))
                        }
                    case .paragraph(let s):
                        Text(Self.inline(s))
                    }
                }
            }
            .font(uiStyle(.body))
            .textSelection(.enabled)
            .frame(maxWidth: 680, alignment: .leading)
            .padding(24)
            .frame(maxWidth: .infinity)
        }
    }

    static func load() -> String {
        let url = Bundle.main.url(forResource: "Ajuda", withExtension: "md")
            ?? Bundle.module.url(forResource: "Ajuda", withExtension: "md")
        guard let url, let s = try? String(contentsOf: url, encoding: .utf8) else {
            return "# Ajuda\n\nO arquivo de ajuda não foi encontrado no app."
        }
        return s
    }

    static func inline(_ s: String) -> AttributedString {
        (try? AttributedString(markdown: s)) ?? AttributedString(s)
    }
}
