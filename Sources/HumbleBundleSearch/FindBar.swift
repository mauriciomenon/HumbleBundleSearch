import LibraryCore
import SwiftUI

/// "Procurar na página" (⌘F): o termo vai pelo ambiente; cada `FindText`
/// marca as ocorrências e soma quantas achou (preferencia), e a barra mostra
/// o total. Não filtra nem esconde nada; a busca da biblioteca é outra.
private struct FindQueryKey: EnvironmentKey { static let defaultValue = "" }
extension EnvironmentValues {
    var findQuery: String {
        get { self[FindQueryKey.self] }
        set { self[FindQueryKey.self] = newValue }
    }
}

struct FindHitsKey: PreferenceKey {
    static let defaultValue = 0
    static func reduce(value: inout Int, nextValue: () -> Int) { value += nextValue() }
}

/// Text que marca o termo procurado (fundo amarelo, como no navegador).
struct FindText: View {
    let text: String
    @Environment(\.findQuery) private var query
    init(_ text: String) { self.text = text }

    var body: some View {
        let ranges = FindInPage.ranges(of: query, in: text)
        Text(marked(ranges)).preference(key: FindHitsKey.self, value: ranges.count)
    }

    private func marked(_ ranges: [Range<String.Index>]) -> AttributedString {
        var a = AttributedString(text)
        for r in ranges {
            guard let lo = AttributedString.Index(r.lowerBound, within: a),
                  let hi = AttributedString.Index(r.upperBound, within: a) else { continue }
            a[lo..<hi].backgroundColor = .yellow
            a[lo..<hi].foregroundColor = .black
        }
        return a
    }
}

/// Barra do ⌘F no topo da janela. Esc ou ✕ fecha e limpa as marcas.
struct FindBar: View {
    @Bindable var model: LibraryModel
    let hits: Int
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "text.magnifyingglass").foregroundStyle(.secondary)
            TextField("Procurar na página", text: $model.findQuery)
                .textFieldStyle(.plain).focused($focused)
                .onExitCommand { model.closeFind() }
            if !model.findQuery.isEmpty {
                Text(hits == 0 ? "nenhum" : hits == 1 ? "1 ocorrência" : "\(hits) ocorrências")
                    .font(uiStyle(.caption)).foregroundStyle(.secondary).monospacedDigit()
            }
            Button { model.closeFind() } label: { Image(systemName: "xmark.circle.fill") }
                .buttonStyle(.plain).foregroundStyle(.secondary).help("Fechar (Esc)")
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(.regularMaterial, in: .rect(cornerRadius: 8))
        .frame(maxWidth: 360)
        .padding(8)
        .onAppear { focused = true }
        .onChange(of: model.findFocusTick) { focused = true }
    }
}
