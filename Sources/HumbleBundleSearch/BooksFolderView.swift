import AppKit
import SwiftUI
import LibraryCore

/// "Baixar livros": baixa os arquivos pra uma pasta (padrao
/// ~/Downloads/LivrosComprados) e organiza: nome por padrao com os
/// metadados, pasta por editora, editoras que mantem o nome; com previa
/// antes de mexer e desfazer depois.
struct BooksFolderView: View {
    let model: LibraryModel
    @Bindable var folder: BooksFolderModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                SectionCard(title: "Baixar livros", icon: "arrow.down.circle") {
                    DownloadSection(model: model, folder: folder)
                }
                SectionCard(title: "Organizar a pasta", icon: "folder.badge.gearshape") {
                    OrganizeSection(model: model, folder: folder)
                }
            }
            .padding()
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .task(id: folder.settings) { await folder.refresh(model.db) }
    }
}

private func bytes(_ n: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: n, countStyle: .file)
}

private struct DownloadSection: View {
    let model: LibraryModel
    @Bindable var folder: BooksFolderModel
    @State private var choosing = false

    private static let formatChoices: [(String, String)] = [
        ("pdf", "PDF"), ("epub", "EPUB"), ("mobi", "MOBI"),
        ("zip", "ZIP (código)"), ("supplement", "Suplementos"),
        ("download", "Outros"), ("installer", "Instaladores"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Pasta:").foregroundStyle(.secondary)
                Text(folder.settings.root).textSelection(.enabled).lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                Button("Escolher…", action: choose)
                Button("Padrão") { folder.settings.root = DownloadSettings.defaultRoot }
                    .disabled(folder.settings.root == DownloadSettings.defaultRoot)
                Button("Mostrar no Finder") {
                    NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: folder.settings.root)
                }
                .disabled(!FileManager.default.fileExists(atPath: folder.settings.root))
            }
            .disabled(folder.running)

            HStack(spacing: 12) {
                Text("Formatos:").foregroundStyle(.secondary)
                ForEach(Self.formatChoices, id: \.0) { f in
                    Toggle(f.1, isOn: Binding(
                        get: { folder.settings.formats.contains(f.0) },
                        set: { on in
                            if on { folder.settings.formats.insert(f.0) }
                            else { folder.settings.formats.remove(f.0) }
                        }))
                }
            }
            .disabled(folder.running)

            HStack(spacing: 10) {
                Text("Livros:").foregroundStyle(.secondary)
                Picker("", selection: Binding(
                    get: { folder.settings.onlyItems != nil },
                    set: { only in
                        folder.settings.onlyItems = only ? (folder.settings.onlyItems ?? []) : nil
                        if only { choosing = true }
                    })) {
                    Text("Todos").tag(false)
                    Text("Só os escolhidos").tag(true)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                if folder.settings.onlyItems != nil {
                    Button("Escolher…") { choosing = true }
                }
            }
            .disabled(folder.running)
            .sheet(isPresented: $choosing) {
                BookChooser(db: model.db, chosen: Binding(
                    get: { folder.settings.onlyItems ?? [] },
                    set: { folder.settings.onlyItems = $0 }))
            }

            if let s = folder.summary {
                Text("\(s.files) arquivos · \(s.have) já na pasta · "
                     + (s.files == s.have ? "nada a baixar" : "faltam \(bytes(s.bytesMissing))"))
                    .font(uiStyle(.callout))
            }

            HStack {
                if folder.running {
                    Button("Parar", role: .cancel) { folder.stop() }
                } else {
                    Button {
                        folder.start(model.db)
                    } label: { Label("Baixar o que falta", systemImage: "arrow.down.circle.fill") }
                    .buttonStyle(.borderedProminent)
                    .disabled(folder.settings.formats.isEmpty
                              || (folder.summary.map { $0.files == $0.have } ?? false))
                }
            }

            if let p = folder.progress, p.total > 0 {
                ProgressView(value: Double(p.done), total: Double(p.total)) {
                    Text(p.current).lineLimit(1).truncationMode(.middle)
                } currentValueLabel: {
                    Text("\(p.done) de \(p.total) · \(bytes(p.bytesDone)) de \(bytes(p.bytesTotal))")
                }
            }

            if let e = folder.error {
                Label(e, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            }
            if let r = folder.report {
                Text((r.cancelled ? "Parado. " : "Pronto. ")
                     + "\(r.downloaded) baixados (\(bytes(r.bytes))), "
                     + (r.linked == 1 ? "1 cópia vinculada" : "\(r.linked) cópias vinculadas")
                     + ", \(r.alreadyHad) já estavam na pasta"
                     + (r.failures.isEmpty ? "." : ", \(r.failures.count) falharam."))
                    .font(uiStyle(.callout))
                if !r.failures.isEmpty {
                    DisclosureGroup("Falhas (\(r.failures.count))") {
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(r.failures, id: \.self) {
                                Text($0).font(uiStyle(.caption)).textSelection(.enabled)
                            }
                        }
                    }
                }
            }
            Text("Cada arquivo passa pela pasta interna .baixando e só aparece na pasta depois de conferido (md5 do Humble). Rodar de novo baixa só o que falta.")
                .font(uiStyle(.caption)).foregroundStyle(.secondary)
        }
    }

    private func choose() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.canCreateDirectories = true
        p.prompt = "Usar esta pasta"
        if p.runModal() == .OK, let url = p.url { folder.settings.root = url.path }
    }
}

private struct OrganizeSection: View {
    let model: LibraryModel
    @Bindable var folder: BooksFolderModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Nome:").foregroundStyle(.secondary)
                TextField(OrganizeOptions.defaultPattern, text: $folder.options.pattern)
                    .textFieldStyle(.roundedBorder)
                Button("Padrão") { folder.options.pattern = OrganizeOptions.defaultPattern }
            }
            HStack(spacing: 6) {
                Text("Inserir:").font(uiStyle(.caption)).foregroundStyle(.secondary)
                ForEach(OrganizeOptions.tokens, id: \.self) { t in
                    Button(t) { folder.options.pattern += t }
                        .buttonStyle(.link).font(uiStyle(.caption))
                }
            }
            Toggle("Uma pasta por editora", isOn: $folder.options.byPublisher)

            if !folder.publishers.isEmpty {
                DisclosureGroup("Por editora: renomear ou manter o nome (\(folder.publishers.count))") {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(folder.publishers, id: \.name) { p in
                            HStack {
                                Text("\(p.name) (\(p.files))").lineLimit(1)
                                Spacer()
                                Picker("", selection: Binding(
                                    get: { folder.options.keepName.contains(p.name) },
                                    set: { keep in
                                        if keep { folder.options.keepName.insert(p.name) }
                                        else { folder.options.keepName.remove(p.name) }
                                    })) {
                                    Text("Renomear").tag(false)
                                    Text("Manter nome").tag(true)
                                }
                                .pickerStyle(.segmented).labelsHidden().fixedSize()
                            }
                        }
                    }
                }
            }

            HStack {
                Button("Pré-visualizar") { Task { await folder.makePreview(model.db) } }
                if let moves = folder.preview?.filter({ $0.from != $0.to }), !moves.isEmpty {
                    Button("Aplicar (\(moves.count) arquivos)") {
                        Task { await folder.apply(model.db) }
                    }
                    .buttonStyle(.borderedProminent)
                    // nome editado a mao pode colidir: so aplica sem problema
                    .disabled(!BookOrganizer.validate(moves, root: folder.settings.root).isEmpty)
                }
                if let kept = folder.preview?.filter({ $0.kept != nil && $0.kept != "editora marcada para manter o nome" }).count,
                   kept > 0 {
                    Text("\(kept) mantêm o nome original (sem metadados confiáveis)")
                        .font(uiStyle(.caption)).foregroundStyle(.secondary)
                }
                if let last = folder.lastBatch {
                    Button("Desfazer última organização (\(last.files))") {
                        Task { await folder.undo(model.db) }
                    }
                }
            }
            .disabled(folder.running || folder.organizing)

            if let msg = folder.organizeMessage {
                Text(msg).font(uiStyle(.callout))
            }
            if let moves = folder.preview {
                if moves.isEmpty {
                    Text("Nada a mudar: a pasta já está nesse formato.").font(uiStyle(.callout))
                } else {
                    let problems = BookOrganizer.validate(moves, root: folder.settings.root)
                    ForEach(problems, id: \.self) {
                        Label($0, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange).font(uiStyle(.caption))
                    }
                    PreviewTree(moves: Binding(get: { folder.preview ?? [] },
                                               set: { folder.preview = $0 }),
                                root: folder.settings.root)
                }
            }
        }
        .onChange(of: folder.options) { folder.preview = nil } // previa velha nao aplica
    }
}

/// Previa em arvore: pasta de destino → arquivos (de onde vem → nome
/// novo). O nome e editavel; vale ao apertar Enter ou sair do campo.
private struct PreviewTree: View {
    @Binding var moves: [FileMove]
    let root: String

    private func rel(_ p: String) -> String {
        p.hasPrefix(root + "/") ? String(p.dropFirst(root.count + 1)) : p
    }

    /// Pasta relativa do destino ("" = raiz) → indices em `moves`.
    private var groups: [(folder: String, idx: [Int])] {
        var by: [String: [Int]] = [:]
        for (i, m) in moves.enumerated() {
            let dir = (rel(m.to) as NSString).deletingLastPathComponent
            by[dir, default: []].append(i)
        }
        return by.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            .map { ($0, by[$0]!) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(groups, id: \.folder) { g in
                DisclosureGroup {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(g.idx, id: \.self) { i in
                            PreviewRow(move: $moves[i])
                        }
                    }
                    .padding(.leading, 8)
                } label: {
                    Label("\(g.folder.isEmpty ? "(pasta principal)" : g.folder) — \(g.idx.count)",
                          systemImage: "folder")
                        .font(uiStyle(.callout, weight: .medium))
                }
            }
        }
    }
}

private struct PreviewRow: View {
    @Binding var move: FileMove
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 6) {
            Text(URL(fileURLWithPath: move.from).lastPathComponent)
                .foregroundStyle(.secondary).lineLimit(1).frame(width: 300, alignment: .leading)
            Image(systemName: "arrow.right").foregroundStyle(.tertiary)
            if let why = move.kept {
                // sem dado confiavel: nome original, sem edicao — renomear
                // com metadado duvidoso espalharia o erro pela pasta
                Text(text).lineLimit(1)
                Label(why, systemImage: "lock")
                    .foregroundStyle(.orange).lineLimit(1)
                    .help("Mantém o nome original: \(why)")
            } else {
                TextField("nome", text: $text)
                    .textFieldStyle(.plain)
                    .focused($focused)
                    .onSubmit(commit)
                    .onChange(of: focused) { _, f in if !f { commit() } }
            }
        }
        .font(uiStyle(.caption))
        .onAppear { text = URL(fileURLWithPath: move.to).lastPathComponent }
        .onChange(of: move.to) { _, t in text = URL(fileURLWithPath: t).lastPathComponent }
    }

    /// Nome higienizado so ao confirmar — por tecla, espaco no fim sumia
    private func commit() {
        move = BookOrganizer.renamed(move, to: text)
        text = URL(fileURLWithPath: move.to).lastPathComponent
    }
}

/// Escolha dos livros a baixar: busca simples por titulo/autor/editora,
/// uma linha por obra (marcar a obra marca todas as copias).
private struct BookChooser: View {
    let db: LibraryDatabase?
    @Binding var chosen: Set<Int64>
    @Environment(\.dismiss) private var dismiss
    @State private var works: [(book: SearchBook, ids: [Int64])] = []
    @State private var filter = ""
    @State private var error: String?

    private var visible: [(book: SearchBook, ids: [Int64])] {
        let q = filter.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return works }
        return works.filter { w in
            ([w.book.title, w.book.publisher ?? ""] + w.book.authors)
                .contains { $0.localizedCaseInsensitiveContains(q) }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                TextField("Filtrar por título, autor ou editora", text: $filter)
                    .textFieldStyle(.roundedBorder)
                Button("Marcar visíveis") { for w in visible { chosen.formUnion(w.ids) } }
                Button("Desmarcar visíveis") { for w in visible { chosen.subtract(w.ids) } }
            }
            if let error {
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            }
            List(visible, id: \.book.id) { w in
                Toggle(isOn: Binding(
                    get: { !chosen.isDisjoint(with: w.ids) },
                    set: { on in if on { chosen.formUnion(w.ids) } else { chosen.subtract(w.ids) } })) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(w.book.title).lineLimit(1)
                        Text([w.book.authors.isEmpty ? "sem autor" : w.book.authors.joined(separator: "; "),
                              w.book.publisher ?? "sem editora"].joined(separator: " · "))
                            .font(uiStyle(.caption)).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            }
            HStack {
                Text("\(works.filter { !chosen.isDisjoint(with: $0.ids) }.count) livros escolhidos")
                    .foregroundStyle(.secondary)
                Spacer()
                Button("OK") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding()
        .frame(minWidth: 640, minHeight: 520)
        .task {
            do {
                let all = try await db?.searchBooks() ?? []
                var order: [Int64] = []
                var by: [Int64: (book: SearchBook, ids: [Int64])] = [:]
                for b in all {
                    let key = b.workId ?? -b.id // sem obra: o proprio item
                    if by[key] == nil { order.append(key); by[key] = (b, []) }
                    by[key]!.ids.append(b.id)
                }
                works = order.compactMap { by[$0] }
            } catch {
                self.error = "Não foi possível ler os livros: \(error.localizedDescription)"
            }
        }
    }
}

/// Atalho pra janela "Baixar livros" nas outras telas. So abre a janela —
/// nao leva selecao/pesquisa junto (download e pesquisa ficam separados).
struct DownloadShortcut: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button { openWindow(id: "books") } label: {
            Label("Baixar livros…", systemImage: "arrow.down.circle")
        }
        .help("Abre a janela de baixar e organizar os livros (⌘⇧D)")
    }
}
