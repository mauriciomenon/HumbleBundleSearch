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
    /// Faixa dos botoes − + ↺ no topo da Home.
    static let barH: CGFloat = 34

    /// Tamanho escolhido nos botoes − / + (1 = padrao: 6 x 4).
    @Pref("homeZoom") private var zoom = 1.0

    /// Capa padrao faz caber 6 colunas e 4 linhas (com folga) na area;
    /// `zoom` aumenta/diminui a partir dela. Altura da capa = 1,35 x largura.
    static func layout(_ size: CGSize, zoom: Double = 1) -> (cover: CGFloat, columns: Int) {
        let starsH: CGFloat = 26
        let h = size.height - barH
        let byWidth = (size.width - 2 * pad - 5 * gap) / 6
        let byHeight = ((h - 2 * pad - 3 * gap) / 4 * 0.92 - starsH) / 1.35
        let cover = max(60, (min(byWidth, byHeight) * zoom).rounded(.down))
        let fit = Int((size.width - 2 * pad + gap) / (cover + gap))
        // 6 colunas no padrao; + tira coluna, − poe (6/zoom), nunca alem
        // do que cabe na largura
        let wanted = Int((6 / zoom).rounded())
        return (cover, max(1, min(wanted, fit)))
    }

    private var zoomBar: some View {
        HStack(spacing: 4) {
            Spacer()
            // ordenar as capas: mesmo icone dos outros, bem discreto (sem
            // borda, cinza claro) ao lado do − + ; mesma pref de Ajustes → Home
            Menu {
                Picker("Ordenar as capas por", selection: $model.homeSort) {
                    Text("Título").tag(LibraryDatabase.ItemSort.title)
                    Text("Autor").tag(LibraryDatabase.ItemSort.author)
                    Text("Editora").tag(LibraryDatabase.ItemSort.publisher)
                    Text("Ano de publicação").tag(LibraryDatabase.ItemSort.pubYear)
                    Text("Compra recente").tag(LibraryDatabase.ItemSort.recent)
                    Text("Cópias").tag(LibraryDatabase.ItemSort.copies)
                    Text("Avaliação").tag(LibraryDatabase.ItemSort.rating)
                }
                .pickerStyle(.inline)
                Toggle("Ordem invertida", isOn: $model.homeReversed)
            } label: {
                Image(systemName: "arrow.up.arrow.down.circle")
                    .imageScale(.small)
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden)
            // a barra pinta tudo de Palette.accent; aqui cinza, discreto
            .tint(.gray.opacity(0.6))
            .fixedSize()
            .padding(.trailing, 4)
            .help("Ordenar as capas")
            Button { zoom = max(0.5, zoom - 0.1) } label: { Image(systemName: "minus") }
                .help("Capas menores")
                .disabled(zoom <= 0.5)
            Button { zoom = min(2, zoom + 0.1) } label: { Image(systemName: "plus") }
                .help("Capas maiores")
                .disabled(zoom >= 2)
            Button { zoom = 1 } label: { Image(systemName: "arrow.counterclockwise") }
                .help("Voltar ao tamanho padrão")
                .disabled(abs(zoom - 1) < 0.01)
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .tint(Palette.accent)
        .padding(.horizontal, Self.pad)
        .frame(height: Self.barH)
    }

    var body: some View {
        GeometryReader { geo in
            let (cover, cols) = Self.layout(geo.size, zoom: zoom)
            VStack(spacing: 0) {
            zoomBar
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Self.gap),
                                         count: cols),
                          spacing: Self.gap) {
                    let rows = model.homeAllCopies ? model.items : Self.unique(model.items)
                    ForEach(HomeGrouping.sections(rows, by: model.homeGroup,
                                                  storeName: storeDisplayName,
                                                  publisherName: canonicalPublisher)) { s in
                        Section {
                            ForEach(s.rows) { row in tile(row, cover: cover) }
                        } header: {
                            if model.homeGroup != .none {
                                Text("\(s.id) (\(s.rows.count))")
                                    .font(rounded(.title3, weight: .bold))
                                    .foregroundStyle(Palette.accent)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.top, 8)
                            }
                        }
                    }
                }
                .padding(.horizontal, Self.pad).padding(.bottom, Self.pad)
            }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contextMenu { HomeSettingsMenuItem(model: model) }
        .overlay {
            if model.items.isEmpty {
                ContentUnavailableView("Nenhum livro aqui", systemImage: "books.vertical")
            }
        }
    }

    /// Capa (clique abre a leitura) + estrelas.
    private func tile(_ row: ItemRow, cover: CGFloat) -> some View {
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

    /// Primeira copia de cada titulo+autores (as copias da mesma obra tem
    /// os dois iguais e a mesma nota). So o titulo escondia homonimos de
    /// autores diferentes ("Democracy" de dois autores virava uma capa).
    static func unique(_ rows: [ItemRow]) -> [ItemRow] {
        var seen = Set<String>()
        return rows.filter {
            seen.insert(($0.displayTitle ?? $0.remoteName).lowercased()
                        + "\u{1F}" + ($0.authors ?? "").lowercased()).inserted
        }
    }
}

/// Botao direito na Home (barra lateral ou area das capas): abre os
/// Ajustes direto na aba Home.
struct HomeSettingsMenuItem: View {
    let model: LibraryModel
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        Button("Ajustes da Home…") {
            model.settingsTab = "home"
            openSettings()
        }
    }
}
