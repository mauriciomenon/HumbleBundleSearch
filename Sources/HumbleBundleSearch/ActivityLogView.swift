import SwiftUI
import AppKit
import LibraryCore

/// Janela "Registro de atividade": le o log da pasta de dados do app
/// (atividade.log) — enriquecimento, downloads, guarda, bloqueios. Atualiza
/// sozinha enquanto aberta; filtro por texto (categoria ou livro).
struct ActivityLogView: View {
    @State private var lines: [String] = []
    @State private var filter = ""
    @State private var follow = true
    @State private var which = 0 // 0 atividade · 1 saida do agente das 09:00
    private var file: URL { which == 0 ? Log.url : SyncAgent.logURL }

    private var shown: [String] {
        let f = filter.trimmingCharacters(in: .whitespaces)
        return f.isEmpty ? lines : lines.filter { $0.localizedCaseInsensitiveContains(f) }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Picker("", selection: $which) {
                    Text("Atividade").tag(0)
                    Text("Agente diário").tag(1)
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 200)
                TextField("Filtrar (ex.: enrich, captcha, isbn…)", text: $filter)
                    .textFieldStyle(.roundedBorder)
                Toggle("Acompanhar", isOn: $follow).toggleStyle(.checkbox)
                Button("Copiar") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(shown.joined(separator: "\n"), forType: .string)
                }
                Button("Mostrar no Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([file])
                }
            }
            .padding(8)
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        ForEach(Array(shown.enumerated()), id: \.offset) { i, l in
                            Text(l)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(color(l))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .id(i)
                        }
                    }
                    .padding(8)
                }
                .onChange(of: shown.count) { _, n in
                    if follow, n > 0 { proxy.scrollTo(n - 1, anchor: .bottom) }
                }
                .onAppear {
                    if shown.count > 0 { proxy.scrollTo(shown.count - 1, anchor: .bottom) }
                }
            }
            Divider()
            Text("\(shown.count) de \(lines.count) linhas · \(file.path)")
                .font(.caption).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading).padding(6)
        }
        .task(id: which) {
            while !Task.isCancelled {
                lines = Self.tail(file)
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private func color(_ l: String) -> Color {
        let low = l.lowercased()
        if low.contains("falhou") || low.contains("erro") || low.contains("captcha")
            || low.contains("bloque") { return Palette.accent }
        return .primary
    }

    /// Ultimos ~600 KB (corta no primeiro \n) — o arquivo todo pode ter 4 MB.
    static func tail(_ url: URL) -> [String] {
        guard let h = try? FileHandle(forReadingFrom: url) else { return [] }
        defer { try? h.close() }
        let size = (try? h.seekToEnd()) ?? 0
        let want: UInt64 = 600_000
        try? h.seek(toOffset: size > want ? size - want : 0)
        guard let d = try? h.readToEnd(), var s = String(data: d, encoding: .utf8)
        else { return [] }
        if size > want, let i = s.firstIndex(of: "\n") { s = String(s[s.index(after: i)...]) }
        return s.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
    }
}
