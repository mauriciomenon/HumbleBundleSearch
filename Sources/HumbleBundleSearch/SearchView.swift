import SwiftUI
import LibraryCore

/// Pesquisa avancada: condicoes campo/operador/valor (contem, nao contem,
/// igual, diferente, regex, vazio, maior/menor…) por E ou OU, com
/// "diferenciar maiusculas" por condicao. Consulta e rolagem ficam no
/// modelo — o livro aberto daqui volta com tudo como estava.
struct SearchView: View {
    @Bindable var model: LibraryModel
    var onOpenItem: (Int64) -> Void

    /// Livros que passam pela barra direta (todos, se vazia ou invalida —
    /// o erro aparece embaixo).
    private var directBooks: [SearchBook] {
        guard let d = try? DirectSearch.parse(model.directQuery),
              let hits = try? AdvancedSearch.filter(model.searchBooks, SearchQuery(root: d))
        else { return model.searchBooks }
        return hits
    }

    var body: some View {
        // direta E avancada: as duas valem juntas
        let outcome = Result { () throws -> [SearchBook] in
            var items: [SearchItem] = [.group(model.searchQuery.root)]
            if let d = try DirectSearch.parse(model.directQuery) { items.insert(.group(d), at: 0) }
            return try AdvancedSearch.filter(model.searchBooks,
                                             SearchQuery(root: SearchGroup(logic: .and, items: items)))
        }
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                DirectSearchBar(text: $model.directQuery)
                SectionCard(title: "Pesquisa avançada", icon: "magnifyingglass") {
                    HStack(spacing: 12) {
                        DownloadShortcut { model.showBooks() }.buttonStyle(.link).font(uiStyle(.caption))
                        SavedSearchesMenu(model: model)
                    }
                } content: {
                    // contagens do editor ja sobre o que a barra direta deixou
                    // passar: "Resultado" bate com a lista (direta AND avancada)
                    RuleEditor(query: $model.searchQuery, books: directBooks)
                }
                switch outcome {
                case .failure(let e):
                    Label(e.localizedDescription, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(Palette.accent)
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
        .task(id: model.dataVersion) { await model.loadSearchBooks() }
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

/// Barra de pesquisa direta: uma linha com operadores (&& || ! AND OR
/// NOT NAND NOR, parênteses, campo:valor). Mostra como foi entendida.
private struct DirectSearchBar: View {
    @Binding var text: String
    @State private var help = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: "text.magnifyingglass").foregroundStyle(Palette.accent)
                TextField("Pesquisa direta — ex.: python && !editora:packt   ou   (rust || go) AND autor:vazio",
                          text: $text)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.body, design: .monospaced))
                if !text.isEmpty {
                    Button { text = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.borderless).foregroundStyle(.secondary)
                }
                Button { help.toggle() } label: { Image(systemName: "questionmark.circle") }
                    .buttonStyle(.borderless)
                    .popover(isPresented: $help) { syntax.padding().frame(width: 460) }
            }
            switch Result(catching: { try DirectSearch.parse(text) }) {
            case .success(let g?):
                Text("Entendido como: " + AdvancedSearch.describe(g, rule: AdvancedSearch.phrase))
                    .font(uiStyle(.caption)).foregroundStyle(.secondary).textSelection(.enabled)
            case .success(nil):
                EmptyView()
            case .failure(let e):
                Label(e.localizedDescription, systemImage: "exclamationmark.triangle")
                    .font(uiStyle(.caption)).foregroundStyle(Palette.accent)
            }
        }
    }

    private var syntax: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Pesquisa direta").font(uiStyle(.headline))
            Group {
                Text("`&&` `AND` — os dois").font(uiStyle(.callout))
                Text("`||` `OR` — qualquer um")
                Text("`!termo` `-termo` `NOT` — negação (colado ao termo; `editora:!packt`)")
                Text("`a NAND b NAND c` — nem todos · `a NOR b NOR c` — nenhum")
                Text("operadores só em MAIÚSCULAS: not, or minúsculos são texto")
                Text("`( )` agrupa · termos lado a lado = AND")
                Text("termo solto procura em título, autor e editora")
                Text("`autor:\"Zed Shaw\"` `editora:packt` (contém) · `ano:=2022` (igual)")
                Text("`ano:>2020` `ano:<2020` · `titulo:/^rust/` (regex) · `autor:vazio`")
                Text("campos: titulo autor editora ano compra formato bundle loja isbn sinopse idioma")
            }
            .font(uiStyle(.callout))
            Text("A pesquisa direta vale junto (AND) com a avançada abaixo.")
                .font(uiStyle(.caption)).foregroundStyle(.secondary)
        }
    }
}

/// Editor de condicoes — usado na Pesquisa e no "Filtrar" da lista.
/// Primeira linha: a operacao entre os blocos e a construcao inteira com
/// letras (A, B, …) que identificam cada condicao abaixo.
struct RuleEditor: View {
    @Binding var query: SearchQuery
    var books: [SearchBook] = []
    /// true: conta obras (Pesquisa); false: conta copias, como a lista
    /// "Todos os livros" que as condicoes filtram
    var distinct = true

    /// Letra de cada condicao, na ordem em que aparecem (A, B, …, Z, AA…).
    private var letters: [UUID: String] {
        var out: [UUID: String] = [:]
        func walk(_ g: SearchGroup) {
            for item in g.items {
                switch item {
                case .rule(let r): out[r.id] = Self.letter(out.count)
                case .group(let sub): walk(sub)
                }
            }
        }
        walk(query.root)
        return out
    }

    static func letter(_ i: Int) -> String {
        let a = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ")
        return i < 26 ? String(a[i]) : String(a[i / 26 - 1]) + String(a[i % 26])
    }

    var body: some View {
        let letters = letters
        VStack(alignment: .leading, spacing: 14) {
            // linha 1: a construção inteira, com a operação de cada ligação
            // (escolhida no conector entre os itens)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text("Cada ligação tem sua operação — clique no AND/OR entre os itens")
                        .font(uiStyle(.caption)).foregroundStyle(.secondary)
                    Spacer()
                    Button("Limpar tudo") { query = SearchQuery() }.font(uiStyle(.callout))
                }
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("Construção:").font(uiStyle(.callout, weight: .semibold))
                    Text(AdvancedSearch.describe(query.root) { letters[$0.id] ?? "?" })
                        .font(.system(.body, design: .monospaced).weight(.semibold))
                        .foregroundStyle(Palette.accent)
                        .textSelection(.enabled)
                }
            }
            .padding(12)
            .background(Palette.accent.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))

            GroupEditor(group: $query.root, books: books, distinct: distinct, letters: letters, depth: 0, onRemove: nil)
        }
    }
}

private extension SearchLogic {
    /// Rotulo curto do conector entre dois itens.
    var short: String {
        switch self {
        case .and: "AND"
        case .or: "OR"
        case .nand: "NAND"
        case .nor: "NOR"
        }
    }

    /// O que o grupo exige, em linguagem direta (dica do seletor).
    var explain: String {
        switch self {
        case .and: "o livro precisa atender a todas"
        case .or: "basta atender a uma"
        case .nand: "não pode atender a todas ao mesmo tempo"
        case .nor: "não pode atender a nenhuma"
        }
    }
}

/// Um grupo: itens separados por um conector compacto e a saída no pé.
/// O raiz não tem cabeçalho (a operação dele está na linha de construção);
/// subgrupo é um cartão recuado com a própria operação e as letras que contém.
private struct GroupEditor: View {
    @Binding var group: SearchGroup
    let books: [SearchBook]
    let distinct: Bool
    let letters: [UUID: String]
    let depth: Int
    /// nil no grupo raiz (não se remove)
    let onRemove: (() -> Void)?

    private var span: String {
        var ls: [String] = []
        func walk(_ g: SearchGroup) {
            for i in g.items {
                switch i {
                case .rule(let r): if let l = letters[r.id] { ls.append(l) }
                case .group(let s): walk(s)
                }
            }
        }
        walk(group)
        return ls.count > 1 ? "\(ls.first!)–\(ls.last!)" : (ls.first ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let onRemove {
                HStack(spacing: 8) {
                    Text("Bloco \(span)").font(uiStyle(.callout, weight: .semibold))
                    Spacer()
                    Button(action: onRemove) { Image(systemName: "minus.circle") }
                        .buttonStyle(.borderless)
                        .help("Remover o bloco inteiro")
                }
                .padding(.bottom, 12)
            }
            ForEach(Array(group.items.enumerated()), id: \.element.id) { i, item in
                if i > 0 {
                    Connector(logic: Binding(get: { group.link(i - 1) },
                                             set: { group.setLink(i - 1, $0) }))
                }
                itemView(i, item)
            }
            HStack {
                Button { group.append(.rule(SearchRule())) } label: {
                    Label("Condição", systemImage: "plus")
                }
                Button { group.append(.group(SearchGroup())) } label: {
                    Label("Bloco", systemImage: "plus.square.on.square")
                }
                .help("Bloco entre parênteses — cada ligação com sua operação (AND, OR, NAND, NOR)")
            }
            .font(uiStyle(.callout))
            .padding(.top, 14)
            GroupOutput(count: Result { try AdvancedSearch.count(books, group, distinct: distinct) },
                        root: onRemove == nil)
                .padding(.top, 14)
        }
        .padding(onRemove == nil ? 0 : 16)
        .background(onRemove == nil ? nil : RoundedRectangle(cornerRadius: 12)
            .fill(Palette.accent.opacity(0.04 + 0.04 * Double(depth))))
        .overlay(onRemove == nil ? nil : RoundedRectangle(cornerRadius: 12)
            .strokeBorder(Palette.accent.opacity(0.22), lineWidth: 1))
    }

    private func index(of id: SearchItem.ID) -> Int? { group.items.firstIndex { $0.id == id } }

    @ViewBuilder
    private func itemView(_ i: Int, _ item: SearchItem) -> some View {
        switch item {
        case .rule(let r):
            HStack(spacing: 10) {
                Text(letters[r.id] ?? "?")
                    .font(.system(.callout, design: .monospaced).weight(.bold))
                    .frame(width: 28, height: 24)
                    .background(Palette.accent.opacity(0.15), in: RoundedRectangle(cornerRadius: 6))
                    .foregroundStyle(Palette.accent)
                // pelo id, nao pelo indice: o campo de texto confirma o valor
                // DEPOIS do clique em remover — o indice velho estourava ou
                // gravava na linha vizinha
                RuleRow(rule: Binding(
                    get: { if let j = index(of: item.id), case .rule(let r) = group.items[j] { r } else { r } },
                    set: { if let j = index(of: item.id) { group.items[j] = .rule($0) } }),
                    canRemove: group.items.count > 1 || onRemove != nil) {
                    group.remove(id: item.id)
                }
                RuleOutput(count: Result { try AdvancedSearch.count(books, r, distinct: distinct) })
            }
        case .group:
            AnyView(GroupEditor(group: Binding(
                get: { if let j = index(of: item.id), case .group(let g) = group.items[j] { g } else { SearchGroup() } },
                set: { if let j = index(of: item.id) { group.items[j] = .group($0) } }),
                books: books, distinct: distinct, letters: letters, depth: depth + 1,
                onRemove: { group.remove(id: item.id) }))
                .padding(.leading, 38)
        }
    }
}

/// Entre dois itens: a operação DESTA ligação (cada uma a sua — A AND B
/// OR C), alinhada à coluna das letras. Clique troca.
private struct Connector: View {
    @Binding var logic: SearchLogic

    var body: some View {
        Menu {
            ForEach(SearchLogic.allCases, id: \.self) { l in
                Button { logic = l } label: {
                    if l == logic { Label(l.label, systemImage: "checkmark") } else { Text(l.label) }
                }
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "arrow.down").font(uiStyle(.caption2))
                Text(logic.short).font(uiStyle(.caption, weight: .bold))
                Image(systemName: "chevron.down").font(uiStyle(.caption2))
            }
        }
        .menuStyle(.button).buttonStyle(.plain).fixedSize()
        .help("Operação entre o item de cima e o de baixo: \(logic.explain). "
              + "AND/NAND ligam antes de OR/NOR.")
        .foregroundStyle(Palette.accent)
        .padding(.horizontal, 8).padding(.vertical, 2)
        .background(Palette.accent.opacity(0.10), in: .capsule)
        .padding(.vertical, 8)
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
        .foregroundStyle({ if case .failure = count { Palette.accent } else { Color.secondary } }())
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
            Text(root ? "Resultado:" : "Saída do bloco:")
                .font(uiStyle(.callout, weight: .semibold))
            switch count {
            case .success(let n?):
                Text("\(n) livros")
                    .font(uiStyle(.callout, weight: .bold))
                    .padding(.horizontal, 10).padding(.vertical, 3)
                    .background(Palette.accent, in: .capsule)
                    .foregroundStyle(Palette.onAccent)
            case .success(nil):
                Text("sem condição preenchida — não filtra")
                    .font(uiStyle(.caption)).foregroundStyle(.secondary)
            case .failure(let e):
                Label(e.localizedDescription, systemImage: "exclamationmark.triangle")
                    .font(uiStyle(.caption)).foregroundStyle(Palette.accent)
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
