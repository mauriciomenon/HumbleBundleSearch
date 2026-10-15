import SwiftUI
import LibraryCore

/// Home: so capas (50% maiores que a capa do detalhe) com as estrelas
/// embaixo, ocupando lista + detalhe. Clique na capa abre a leitura;
/// clique nas estrelas avalia. Um livro comprado em dois bundles aparece
/// uma vez.
struct HomeView: View {
    @Bindable var model: LibraryModel
    let onOpen: (ItemRow) -> Void

    static let pad: CGFloat = 24
    static let gap: CGFloat = 20

    /// Capa que faz caber 6 colunas e 4 linhas (com folga) na area;
    /// janela menor = menos colunas. Altura da capa = 1,35 x largura.
    static func layout(_ size: CGSize) -> (cover: CGFloat, columns: Int) {
        let starsH: CGFloat = 26
        let byWidth = (size.width - 2 * pad - 5 * gap) / 6
        let byHeight = ((size.height - 2 * pad - 3 * gap) / 4 * 0.92 - starsH) / 1.35
        let cover = max(90, min(byWidth, byHeight).rounded(.down))
        let cols = Int((size.width - 2 * pad + gap) / (cover + gap))
        return (cover, max(1, min(6, cols)))
    }

    var body: some View {
        GeometryReader { geo in
            let (cover, cols) = Self.layout(geo.size)
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Self.gap),
                                         count: cols),
                          spacing: Self.gap) {
                    ForEach(Self.unique(model.items)) { row in
                        VStack(spacing: 8) {
                            Button { onOpen(row) } label: {
                                CoverBadge(cover: row.cover.flatMap(URL.init(string:)),
                                           format: formatList(row.formats).first ?? "book",
                                           size: cover)
                            }
                            .buttonStyle(.plain)
                            .help(row.displayTitle ?? row.remoteName)
                            .accessibilityLabel("Ler \(row.displayTitle ?? row.remoteName)")
                            StarRating(rating: row.rating, size: 15) { r in
                                Task { await model.setRating(itemId: row.id, r) }
                            }
                        }
                    }
                }
                .padding(Self.pad)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay {
            if model.items.isEmpty {
                ContentUnavailableView("Nenhum livro aqui", systemImage: "books.vertical")
            }
        }
    }

    /// Primeira copia de cada titulo (as copias da mesma obra tem o
    /// mesmo titulo e a mesma nota).
    static func unique(_ rows: [ItemRow]) -> [ItemRow] {
        var seen = Set<String>()
        return rows.filter { seen.insert(($0.displayTitle ?? $0.remoteName).lowercased()).inserted }
    }
}
