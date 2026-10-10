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
                    RuleEditor(query: $model.searchQuery)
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

private struct RuleEditor: View {
    @Binding var query: SearchQuery

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("", selection: $query.matchAll) {
                Text("Todas as condições (E)").tag(true)
                Text("Qualquer condição (OU)").tag(false)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()

            ForEach($query.rules) { $rule in
                RuleRow(rule: $rule, canRemove: query.rules.count > 1) {
                    query.rules.removeAll { $0.id == rule.id }
                }
            }

            HStack {
                Button {
                    query.rules.append(SearchRule())
                } label: { Label("Condição", systemImage: "plus") }
                Button("Limpar") { query = SearchQuery() }
            }
            .font(uiStyle(.callout))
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
