import SwiftUI
import LibraryCore

/// Faixa de filtros ativos no topo da lista do meio. Antes, clicar numa
/// barra das estatisticas (editora, ano, formato…) filtrava a lista sem
/// nenhum sinal na tela — parecia que a biblioteca tinha encolhido.
/// Cada chip remove o seu filtro; "Limpar" tira todos (menos a busca,
/// que ja aparece no proprio campo).
struct ActiveFiltersBar: View {
    @Bindable var model: LibraryModel
    @State private var editing = false
    @State private var draft = SearchQuery()
    @Pref("search.history") private var history: [String] = []
    /// Posicao no historico pelas setas (nil = o que voce esta digitando).
    @State private var historyIndex: Int?
    @State private var typedDraft = ""
    @State private var navigating = false

    private func remember() {
        history = SearchHistory.record(model.searchText, in: history)
    }

    private func stepHistory(up: Bool) -> KeyPress.Result {
        if historyIndex == nil { typedDraft = model.searchText }
        let next = SearchHistory.step(historyIndex, up: up, count: history.count)
        if next == historyIndex && next != nil { return .handled }
        historyIndex = next
        navigating = true
        model.searchText = next.map { history[$0] } ?? typedDraft
        return .handled
    }

    private var isWorks: Bool { model.selection == .works }

    /// "★★★★★" para 5; "★★★ ou mais" para 3.
    static func ratingLabel(_ n: Int) -> String {
        String(repeating: "★", count: n) + (n < 5 ? " ou mais" : "")
    }

    /// So o que ESTA tela aplica: pendentes/fuzzy filtram itens (Todos),
    /// "duplicadas" filtra obras. Antes o chip de um aparecia no outro
    /// sem efeito nem controle para desligar.
    @ViewBuilder
    private var filterMenu: some View {
        Menu {
            if isWorks {
                Toggle("Só obras duplicadas", isOn: $model.dupOnly)
            } else {
                Toggle("Busca fuzzy", isOn: $model.fuzzyMode)
                Toggle("Só pendentes de metadados"
                       + (model.pendingCount > 0 ? " (\(model.pendingCount))" : ""),
                       isOn: $model.pendingOnly)
                if model.pendingCount > 0 {
                    Button("Completar dados dos pendentes (\(model.pendingCount))…") {
                        model.enrichPending()
                    }
                    .disabled(model.isBusy)
                }
                Button("Condições avançadas (regex, não contém…)…") {
                    draft = model.listConditions ?? SearchQuery()
                    editing = true
                }
            }
            Divider()
            Picker("Formato", selection: $model.formatFilter) {
                Text("Todos").tag(String?.none)
                ForEach(model.formats, id: \.self) {
                    Text(LibraryDatabase.formatDisplayName($0).uppercased()).tag(String?($0))
                }
            }
            Picker("Editora", selection: $model.publisherFilter) {
                Text("Todas").tag(String?.none)
                ForEach(model.publishers, id: \.self) { Text($0).tag(String?($0)) }
            }
            Picker("Ano de compra", selection: $model.yearFilter) {
                Text("Todos").tag(String?.none)
                ForEach(model.years, id: \.self) { Text($0).tag(String?($0)) }
            }
            Picker("Ano de publicação", selection: $model.pubYearFilter) {
                Text("Todos").tag(String?.none)
                ForEach(model.pubYears, id: \.self) { Text($0).tag(String?($0)) }
            }
            Picker("Loja", selection: $model.storeFilter) {
                Text("Todas").tag(String?.none)
                ForEach(model.stores, id: \.self) { Text(storeDisplayName($0)).tag(String?($0)) }
            }
            Picker("Avaliação", selection: $model.ratingFilter) {
                Text("Todas").tag(Int?.none)
                ForEach([5, 4, 3, 2, 1], id: \.self) { n in
                    Text(Self.ratingLabel(n)).tag(Int?(n))
                }
                Text("Sem avaliação").tag(Int?(0))
            }
        } label: {
            // setinha propria: a do sistema herda .tint(Palette.accent) da
            // raiz da janela e fica roxa; escondemos e desenhamos a nossa.
            // Dentro do Text: o label de Menu no macOS descarta views extras
            // (um HStack com Image ao lado nao aparecia)
            Label {
                Text("Filtrar  ")
                    + Text(Image(systemName: "chevron.down"))
                        .font(.caption.weight(.semibold))
                        .foregroundColor(.secondary)
            } icon: {
                Image(systemName: "line.3.horizontal.decrease.circle")
            }
            .font(uiStyle(.body, weight: .semibold))
        }
        // botao de verdade: antes era texto de legenda sem borda, perdido
        // entre as linhas da faixa
        .menuStyle(.button)
        .menuIndicator(.hidden)
        // primary: impede o tint roxo da raiz de pintar icone/texto do label
        .tint(.primary)
        .buttonStyle(.bordered)
        .controlSize(.large)
        .fixedSize()
        .help("Filtrar por formato, editora, ano, loja…")
    }

    /// (rotulo, acao de remover) de cada filtro ligado, na ordem do menu.
    private var chips: [(String, () -> Void)] {
        var c: [(String, () -> Void)] = []
        if let v = model.formatFilter {
            c.append(("Formato: \(LibraryDatabase.formatDisplayName(v).uppercased())", { model.formatFilter = nil }))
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
            c.append(("Loja: \(storeDisplayName(v))", { model.storeFilter = nil }))
        }
        if let v = model.ratingFilter {
            c.append((v == 0 ? "Sem avaliação" : "Avaliação: \(Self.ratingLabel(v))",
                      { model.ratingFilter = nil }))
        }
        if !isWorks && model.pendingOnly {
            c.append(("Só pendentes", { model.pendingOnly = false }))
        }
        if isWorks && model.dupOnly {
            c.append(("Só duplicadas", { model.dupOnly = false }))
        }
        if !isWorks, let q = model.listConditions {
            let label = model.listConditionsError.map { "Condições: \($0)" }
                ?? "Condições (\(q.root.ruleCount))"
            c.append((label, { model.listConditions = nil }))
        }
        if !isWorks && model.fuzzyMode {
            c.append(("Busca fuzzy", { model.fuzzyMode = false }))
        }
        return c
    }

    var body: some View {
        let chips = chips
        VStack(spacing: 0) {
        // busca grande no topo da lista (mesmo texto do campo da toolbar,
        // que fica pequeno no canto e ninguem via)
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(Palette.accent)
            TextField(isWorks ? "Buscar obras: título ou autor"
                              : "Buscar: título, autor, editora, ISBN",
                      text: $model.searchText)
                .textFieldStyle(.plain)
                .font(uiStyle(.title3))
                .onSubmit(remember)
                .onKeyPress(.upArrow) { stepHistory(up: true) }
                .onKeyPress(.downArrow) { stepHistory(up: false) }
                .onChange(of: model.searchText) {
                    // digitou de novo: sai da navegacao pelo historico
                    if navigating { navigating = false } else { historyIndex = nil }
                }
                // busca que ficou parada 2 s tambem entra no historico
                .task(id: model.searchText) {
                    try? await Task.sleep(for: .seconds(2))
                    if !Task.isCancelled { remember() }
                }
            if !model.searchText.isEmpty {
                Button { model.searchText = "" } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.borderless).foregroundStyle(.secondary)
                    .help("Limpar busca")
            }
            Menu {
                if history.isEmpty {
                    Text("Nenhuma busca ainda")
                } else {
                    Section("Buscas recentes (↑ ↓ no campo)") {
                        ForEach(history.prefix(15), id: \.self) { q in
                            Button(q) { model.searchText = q; remember() }
                        }
                    }
                    Divider()
                    Button("Limpar histórico", role: .destructive) { history = [] }
                }
            } label: {
                Image(systemName: "clock.arrow.circlepath")
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .help("Buscas recentes")
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .background(.background, in: .rect(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Palette.accent.opacity(0.5), lineWidth: 1.5))
        .padding(.horizontal, 12).padding(.top, 10)
        // sempre visivel: e o lugar de APLICAR filtro, nao so de ver.
        // Ordenar fica FORA do ScrollView, no canto direito: os chips rolam
        // e ele nao muda de lugar (mesmo icone do ordenar da barra lateral)
        HStack(spacing: 0) {
        ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    filterMenu
                    if chips.isEmpty {
                        Text("nenhum filtro")
                            .font(uiStyle(.caption)).foregroundStyle(.tertiary)
                    }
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
            // vale para Todos, Obras (workRows recebe o mesmo sortMode),
            // bundle, compra e Extras
            Group {
                Menu {
                    Picker("Ordenar por", selection: $model.sortMode) {
                        Text("Título").tag(LibraryDatabase.ItemSort.title)
                        Text("Autor").tag(LibraryDatabase.ItemSort.author)
                        Text("Editora").tag(LibraryDatabase.ItemSort.publisher)
                        Text("Ano de publicação").tag(LibraryDatabase.ItemSort.pubYear)
                        Text("Compra recente").tag(LibraryDatabase.ItemSort.recent)
                        Text("Cópias").tag(LibraryDatabase.ItemSort.copies)
                        Text("Avaliação").tag(LibraryDatabase.ItemSort.rating)
                    }
                    .pickerStyle(.inline)
                } label: {
                    Image(systemName: "arrow.up.arrow.down.circle")
                        .foregroundStyle(.secondary)
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden)
                .fixedSize()
                .padding(.trailing, 12)
                .help("Ordenar a lista")
            }
        }
        }
        // ⌥⌘F da barra de menus abre as condicoes avancadas
        .onChange(of: model.uiCommand, initial: true) { _, cmd in
            guard cmd == .advancedConditions else { return }
            if !isWorks { draft = model.listConditions ?? SearchQuery(); editing = true }
            model.uiCommand = nil
        }
        .sheet(isPresented: $editing) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Condições avançadas na lista").font(uiStyle(.headline))
                RuleEditor(query: $draft,
                           books: model.listSearchBooks.filter { model.listBeforeConditions.contains($0.id) },
                           distinct: false)
                HStack {
                    if model.listConditions != nil {
                        Button("Remover", role: .destructive) {
                            model.listConditions = nil; editing = false
                        }
                    }
                    Spacer()
                    Button("Cancelar", role: .cancel) { editing = false }
                    Button("Aplicar") {
                        // so linhas vazias: nao ha filtro (o chip mostrava
                        // "Condições (1)" sem filtrar nada)
                        model.listConditions = draft.root.ruleCount > 0 ? draft : nil
                        editing = false
                    }
                    .keyboardShortcut(.defaultAction)
                }
            }
            .padding()
            .frame(minWidth: 860, minHeight: 420)
            .task { await model.loadListSearchBooks() } // contagens de saida (com extras)
        }
        Divider()
    }
}
