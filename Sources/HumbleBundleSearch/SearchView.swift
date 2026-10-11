import SwiftUI
import LibraryCore

/// Pesquisa avancada: condicoes campo/operador/valor (contem, nao contem,
/// igual, diferente, regex, vazio, maior/menor…) por E ou OU, com
/// "diferenciar maiusculas" por condicao. Consulta e rolagem ficam no
/// modelo — o livro aberto daqui volta com tudo como estava.
struct SearchView: View {
    @Bindable var model: LibraryModel
    var onOpenItem: (Int64) -> Void

    var body: some View {
        let outcome = Result { try AdvancedSearch.filter(model.searchBooks, model.searchQuery) }
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                SectionCard(title: "Pesquisa avançada", icon: "magnifyingglass") {
                    HStack(spacing: 12) {
                        DownloadShortcut().buttonStyle(.link).font(uiStyle(.caption))
                        SavedSearchesMenu(model: model)
                    }
                } content: {
                    RuleEditor(query: $model.searchQuery, books: model.searchBooks)
                }
                switch outcome {
                case .failure(let e):
                    Label(e.localizedDescription, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                case .success(let hits):
                    ResultsList(hits: AdvancedSearch.distinctWorks(hits),
                                total: AdvancedSearch.distinctWorks(model.searchBooks).count,
                                onOpen: onOpenItem)
                }
            }
            .padding()
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .restoringScroll($model.searchOffset)
        .task { await model.loadSearchBooks() }
    }
}

/// Pesquisas salvas: carregar, salvar a atual com nome, apagar.
private struct SavedSearchesMenu: View {
    @Bindable var model: LibraryModel
    @State private var naming = false
    @State private var name = ""

    var body: some View {
        Menu {
            let names = model.savedSearches.keys.sorted {
                $0.localizedStandardCompare($1) == .orderedAscending
            }
            ForEach(names, id: \.self) { n in
                Button(n) { if let q = model.savedSearches[n] { model.searchQuery = q } }
            }
            if !names.isEmpty { Divider() }
            Button("Salvar pesquisa atual…") { name = ""; naming = true }
            if !names.isEmpty {
                Menu("Apagar") {
                    ForEach(names, id: \.self) { n in
                        Button(n, role: .destructive) { model.savedSearches[n] = nil }
                    }
                }
            }
        } label: {
            Label("Salvas", systemImage: "bookmark")
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .alert("Salvar pesquisa", isPresented: $naming) {
            TextField("Nome", text: $name)
            Button("Salvar") {
                let n = name.trimmingCharacters(in: .whitespaces)
                if !n.isEmpty { model.savedSearches[n] = model.searchQuery }
            }
            Button("Cancelar", role: .cancel) {}
        } message: {
            Text("Mesmo nome substitui a pesquisa salva antes.")
        }
    }
}

/// Editor de condicoes — usado na Pesquisa e no "Filtrar" da lista.
/// `books` alimenta os indicadores de saida (quantos livros passam em
/// cada condicao e em cada grupo).
struct RuleEditor: View {
    @Binding var query: SearchQuery
    var books: [SearchBook] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            GroupEditor(group: $query.root, books: books, depth: 0, onRemove: nil)
            Button("Limpar tudo") { query = SearchQuery() }
                .font(uiStyle(.callout))
        }
    }
}

private extension SearchLogic {
    /// Rotulo curto do conector entre dois itens.
    var short: String {
        switch self {
        case .and: "E"
        case .or: "OU"
        case .nand: "NÃO E"
        case .nor: "NÃO OU"
        }
    }

    /// O que o grupo exige, em linguagem direta.
    var explain: String {
        switch self {
        case .and: "o livro precisa atender a todas"
        case .or: "basta atender a uma"
        case .nand: "não pode atender a todas ao mesmo tempo"
        case .nor: "não pode atender a nenhuma"
        }
    }

    var icon: String {
        switch self {
        case .and: "arrow.triangle.merge"
        case .or: "arrow.triangle.branch"
        case .nand: "xmark.circle"
        case .nor: "nosign"
        }
    }
}

/// Um grupo como cartão: cabeçalho com a lógica, itens separados por
/// conectores (seta + E/OU/NÃO E/NÃO OU) e a saída do grupo no pé.
/// Recursivo — subgrupo é outro cartão, recuado, em tom mais forte.
private struct GroupEditor: View {
    @Binding var group: SearchGroup
    let books: [SearchBook]
    let depth: Int
    /// nil no grupo raiz (não se remove)
    let onRemove: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header.padding(.bottom, 12)
            ForEach(Array(group.items.enumerated()), id: \.element.id) { i, item in
                if i > 0 { Connector(logic: group.logic) }
                itemView(i, item)
            }
            HStack {
                Button { group.items.append(.rule(SearchRule())) } label: {
                    Label("Condição", systemImage: "plus")
                }
                Button { group.items.append(.group(SearchGroup())) } label: {
                    Label("Grupo", systemImage: "plus.square.on.square")
                }
                .help("Subgrupo com lógica própria — misture E, OU, NÃO E, NÃO OU")
            }
            .font(uiStyle(.callout))
            .padding(.top, 12)
            GroupOutput(count: Result { try AdvancedSearch.count(books, group) },
                        root: onRemove == nil)
                .padding(.top, 14)
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 12)
            .fill(Palette.accent.opacity(0.04 + 0.04 * Double(depth))))
        .overlay(RoundedRectangle(cornerRadius: 12)
            .strokeBorder(Palette.accent.opacity(0.22), lineWidth: 1))
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: group.logic.icon).foregroundStyle(Palette.accent)
            Text(onRemove == nil ? "Livros que atendem a" : "Grupo:")
                .font(uiStyle(.callout, weight: .semibold))
            Picker("", selection: $group.logic) {
                ForEach(SearchLogic.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .labelsHidden().fixedSize()
            Text("— \(group.logic.explain)")
                .font(uiStyle(.caption)).foregroundStyle(.secondary)
            Spacer()
            if let onRemove {
                Button(action: onRemove) { Image(systemName: "minus.circle") }
                    .buttonStyle(.borderless)
                    .help("Remover o grupo inteiro")
            }
        }
    }

    @ViewBuilder
    private func itemView(_ i: Int, _ item: SearchItem) -> some View {
        switch item {
        case .rule(let r):
            HStack(spacing: 10) {
                RuleRow(rule: Binding(
                    get: { if case .rule(let r) = group.items[i] { r } else { SearchRule() } },
                    set: { group.items[i] = .rule($0) }),
                    canRemove: group.items.count > 1 || onRemove != nil) {
                    group.items.removeAll { $0.id == item.id }
                }
                RuleOutput(count: Result { try AdvancedSearch.count(books, r) })
            }
        case .group:
            AnyView(GroupEditor(group: Binding(
                get: { if case .group(let g) = group.items[i] { g } else { SearchGroup() } },
                set: { group.items[i] = .group($0) }),
                books: books, depth: depth + 1,
                onRemove: { group.items.removeAll { $0.id == item.id } }))
                .padding(.leading, 18)
        }
    }
}

/// Entre dois itens: linha, seta e a lógica do grupo — a relação fica
/// visível em vez de implícita numa chave lá no topo.
private struct Connector: View {
    let logic: SearchLogic

    var body: some View {
        HStack(spacing: 8) {
            Rectangle().fill(Palette.accent.opacity(0.35)).frame(width: 24, height: 1)
            Image(systemName: "arrow.down").foregroundStyle(Palette.accent.opacity(0.7))
            Text(logic.short)
                .font(uiStyle(.caption, weight: .bold))
                .padding(.horizontal, 10).padding(.vertical, 3)
                .background(Palette.accent.opacity(0.14), in: .capsule)
                .foregroundStyle(Palette.accent)
            Rectangle().fill(Palette.accent.opacity(0.35)).frame(height: 1)
        }
        .padding(.vertical, 10)
    }
}

/// "→ N" à direita de cada condição: quantos livros ela sozinha deixa passar.
private struct RuleOutput: View {
    let count: Result<Int?, Error>

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "arrow.right")
            switch count {
            case .success(let n?): Text("\(n)")
            case .success(nil): Text("—")
            case .failure: Image(systemName: "exclamationmark.triangle")
            }
        }
        .font(uiStyle(.caption, weight: .semibold))
        .foregroundStyle({ if case .failure = count { Color.orange } else { Color.secondary } }())
        .frame(minWidth: 56, alignment: .leading)
        .help({
            switch count {
            case .success(let n?): "\(n) livros atendem a esta condição sozinha"
            case .success(nil): "Condição sem valor — não filtra"
            case .failure(let e): e.localizedDescription
            }
        }())
    }
}

/// Pé do grupo: seta de saída e quantos livros saem dele.
private struct GroupOutput: View {
    let count: Result<Int?, Error>
    let root: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "arrow.turn.down.right")
                .font(uiStyle(.callout, weight: .bold))
                .foregroundStyle(Palette.accent)
            Text(root ? "Resultado:" : "Saída do grupo:")
                .font(uiStyle(.callout, weight: .semibold))
            switch count {
            case .success(let n?):
                Text("\(n) livros")
                    .font(uiStyle(.callout, weight: .bold))
                    .padding(.horizontal, 10).padding(.vertical, 3)
                    .background(Palette.accent, in: .capsule)
                    .foregroundStyle(.white)
            case .success(nil):
                Text("sem condição preenchida — não filtra")
                    .font(uiStyle(.caption)).foregroundStyle(.secondary)
            case .failure(let e):
                Label(e.localizedDescription, systemImage: "exclamationmark.triangle")
                    .font(uiStyle(.caption)).foregroundStyle(.orange)
            }
        }
    }
}

private struct RuleRow: View {
    @Binding var rule: SearchRule
    let canRemove: Bool
    let onRemove: () -> Void

    /// Maior/menor so em campo numerico; o resto em todos.
    private var ops: [SearchOp] {
        SearchOp.allCases.filter {
            rule.field.isNumeric || ($0 != .greater && $0 != .less)
        }
    }

    var body: some View {
        HStack(spacing: 8) {
            Picker("Campo", selection: $rule.field) {
                ForEach(SearchField.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .labelsHidden()
            .frame(width: 170)
            .onChange(of: rule.field) { _, f in
                // trocou pra campo de texto com maior/menor: volta a "contem"
                if !f.isNumeric && (rule.op == .greater || rule.op == .less) {
                    rule.op = .contains
                }
            }
            Picker("Operador", selection: $rule.op) {
                ForEach(ops, id: \.self) { Text($0.label).tag($0) }
            }
            .labelsHidden()
            .frame(width: 150)
            TextField(rule.op == .regex || rule.op == .notRegex ? "expressão regular" : "valor",
                      text: $rule.value)
                .textFieldStyle(.roundedBorder)
                .disabled(!rule.op.needsValue)
                .opacity(rule.op.needsValue ? 1 : 0.4)
            Toggle("Aa", isOn: $rule.caseSensitive)
                .toggleStyle(.button)
                .disabled(!rule.op.needsValue || rule.field.isNumeric)
                .help(rule.caseSensitive
                      ? "Diferencia maiúsculas e acentos"
                      : "Ignora maiúsculas e acentos (clique para diferenciar)")
            Button(action: onRemove) { Image(systemName: "minus.circle") }
                .buttonStyle(.borderless)
                .disabled(!canRemove)
                .help("Remover condição")
        }
    }
}

private struct ResultsList: View {
    let hits: [(book: SearchBook, copies: Int)]
    let total: Int
    let onOpen: (Int64) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("\(hits.count) de \(total) livros")
                .font(uiStyle(.subheadline, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.bottom, 6)
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(hits, id: \.book.id) { h in
                    Button { onOpen(h.book.id) } label: { row(h.book, copies: h.copies) }
                        .buttonStyle(.plain)
                    Divider()
                }
            }
        }
    }

    private func row(_ b: SearchBook, copies: Int) -> some View {
        var parts: [String] = [
            b.authors.isEmpty ? "sem autor" : b.authors.joined(separator: "; "),
            b.publisher ?? "sem editora", b.pubYear ?? "sem ano",
            b.formats.joined(separator: ", ").uppercased()]
        if copies > 1 { parts.append("\(copies) cópias") }
        return VStack(alignment: .leading, spacing: 2) {
            Text(b.title).font(uiStyle(.body, weight: .medium)).lineLimit(1)
            Text(parts.joined(separator: " · "))
                .font(uiStyle(.caption))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}
