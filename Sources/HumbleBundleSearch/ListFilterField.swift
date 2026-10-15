import SwiftUI

/// Campo "Filtrar esta lista" (⌘F) das telas com lista propria: bundle e
/// Comparar bundle. O texto fica no model; o foco vem do ⌘F (listFocusTick).
struct ListFilterField: View {
    @Bindable var model: LibraryModel
    var prompt = "Filtrar esta lista (⌘F)"
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "line.3.horizontal.decrease.circle").foregroundStyle(.secondary)
            TextField(prompt, text: $model.listFilter)
                .textFieldStyle(.plain)
                .focused($focused)
                .onExitCommand { model.listFilter = ""; focused = false }
            if !model.listFilter.isEmpty {
                Button { model.listFilter = "" } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
                    .help("Limpar filtro (Esc)")
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 8))
        .onChange(of: model.listFocusTick) { focused = true }
    }
}
