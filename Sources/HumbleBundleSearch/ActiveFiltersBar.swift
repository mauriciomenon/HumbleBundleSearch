import SwiftUI

/// Faixa de filtros ativos no topo da lista do meio. Antes, clicar numa
/// barra das estatisticas (editora, ano, formato…) filtrava a lista sem
/// nenhum sinal na tela — parecia que a biblioteca tinha encolhido.
/// Cada chip remove o seu filtro; "Limpar" tira todos (menos a busca,
/// que ja aparece no proprio campo).
struct ActiveFiltersBar: View {
    @Bindable var model: LibraryModel

    /// (rotulo, acao de remover) de cada filtro ligado, na ordem do menu.
    private var chips: [(String, () -> Void)] {
        var c: [(String, () -> Void)] = []
        if let v = model.formatFilter {
            c.append(("Formato: \(v.uppercased())", { model.formatFilter = nil }))
        }
        if let v = model.publisherFilter {
            c.append(("Editora: \(v)", { model.publisherFilter = nil }))
        }
        if let v = model.authorFilter {
            c.append(("Autor: \(v)", { model.authorFilter = nil }))
        }
        if let v = model.yearFilter {
            c.append(("Compra: \(v)", { model.yearFilter = nil }))
        }
        if let v = model.pubYearFilter {
            c.append(("Publicação: \(v)", { model.pubYearFilter = nil }))
        }
        if let v = model.storeFilter {
            c.append(("Loja: \(v)", { model.storeFilter = nil }))
        }
        if model.pendingOnly {
            c.append(("Só pendentes", { model.pendingOnly = false }))
        }
        if model.dupOnly {
            c.append(("Só duplicadas", { model.dupOnly = false }))
        }
        if model.fuzzyMode {
            c.append(("Busca fuzzy", { model.fuzzyMode = false }))
        }
        return c
    }

    var body: some View {
        let chips = chips
        if !chips.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    Image(systemName: "line.3.horizontal.decrease.circle.fill")
                        .foregroundStyle(Palette.accent)
                    ForEach(chips.indices, id: \.self) { i in
                        Button { chips[i].1() } label: {
                            HStack(spacing: 4) {
                                Text(chips[i].0).lineLimit(1)
                                Image(systemName: "xmark")
                                    .font(.system(size: 8 * uiScale(), weight: .bold))
                            }
                            .font(uiStyle(.caption, weight: .medium))
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(Palette.accent.opacity(0.14), in: .capsule)
                            .foregroundStyle(Palette.accent)
                        }
                        .buttonStyle(.plain)
                        .help("Remover este filtro")
                    }
                    if chips.count > 1 {
                        Button("Limpar") {
                            let q = model.searchText
                            model.clearFilters()
                            model.searchText = q // busca fica, so filtros saem
                        }
                        .buttonStyle(.plain)
                        .font(uiStyle(.caption))
                        .foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 12).padding(.vertical, 6)
            }
            Divider()
        }
    }
}
