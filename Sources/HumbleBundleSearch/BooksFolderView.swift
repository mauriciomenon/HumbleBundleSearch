import AppKit
import SwiftUI
import LibraryCore

/// "Baixar livros", de cima para baixo: SITUACAO (numeros grandes + o
/// botao principal, que vira progresso/cancelar durante o download, e o
/// resultado com as falhas), O QUE BAIXAR (pasta, livros, formatos,
/// limites) e ORGANIZAR A PASTA (opcional). Rodape: so Fechar.
struct BooksFolderView: View {
    let model: LibraryModel
    @Bindable var folder: BooksFolderModel
    @Environment(\.dismissWindow) private var dismissWindow
    /// Organizar e opcional: desligado, a secao inteira fica inativa.
    @Pref("books.organizeEnabled") private var organizeEnabled = false

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    SectionCard(title: "Situação", icon: "arrow.down.circle") {
                        DownloadStatusSection(model: model, folder: folder)
                    }
                    SectionCard(title: "O que baixar", icon: "slider.horizontal.3") {
                        DownloadOptionsSection(model: model, folder: folder)
                    }
                    SectionCard(title: "Organizar a pasta", icon: "folder.badge.gearshape") {
                        Toggle("Ativado", isOn: $organizeEnabled)
                            .toggleStyle(.switch)
                            .help("Desligado: os livros ficam com o nome e no lugar em que foram baixados")
                    } content: {
                        if organizeEnabled {
                            OrganizeSection(model: model, folder: folder)
                        } else {
                            Text("Desligado. Os arquivos ficam com o nome do Humble, direto na pasta. Ligue para renomear pelos metadados e separar por editora.")
                                .font(uiStyle(.callout)).foregroundStyle(.secondary)
                        }
                    }
                }
                .padding()
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            HStack {
                Spacer()
                Button("Fechar") { dismissWindow(id: "books") }
                    .keyboardShortcut(.cancelAction)
                    .help("O download continua com a janela fechada")
            }
            .padding(10)
        }
        .task(id: folder.settings) { await folder.refresh(model.db) }
    }
}

private func bytes(_ n: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: n, countStyle: .file)
}

/// Numero grande + rotulo — os tres da situacao.
private struct StatTile: View {
    let value: String
    let label: String
    var detail: String? = nil
    var highlight = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value)
                .font(rounded(.title, weight: .bold)).monospacedDigit()
                .foregroundStyle(highlight ? AnyShapeStyle(Palette.accent) : AnyShapeStyle(.primary))
            Text(label).font(uiStyle(.callout)).foregroundStyle(.secondary)
            if let detail {
                Text(detail).font(uiStyle(.caption)).foregroundStyle(.secondary)
            }
        }
        .frame(minWidth: 120, alignment: .leading)
    }
}

/// Situacao: quanto ja esta na pasta, quanto falta, o que os filtros
/// tiram; o botao principal (ou o progresso + Cancelar); o resultado.
struct DownloadStatusSection: View {
    let model: LibraryModel
    @Bindable var folder: BooksFolderModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let s = folder.summary {
                let missing = s.files - s.have
                HStack(alignment: .top, spacing: 24) {
                    StatTile(value: s.have.formatted(), label: "na pasta",
                             detail: "de \(s.files.formatted()) arquivos")
                    StatTile(value: missing.formatted(), label: "faltam",
                             detail: missing > 0 ? bytes(s.bytesMissing) : "nada a baixar",
                             highlight: missing > 0)
                    StatTile(value: s.skipped.count.formatted(), label: "fora pelos filtros",
                             detail: s.skipped.isEmpty ? nil : "programas ou acima do limite")
                    Spacer(minLength: 12)
                    if !folder.running {
                        Button { folder.start(model.db) } label: {
                            Label(missing > 0 ? "Baixar o que falta" : "Nada a baixar",
                                  systemImage: "arrow.down.circle.fill")
                                .padding(.horizontal, 6)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                        .disabled(folder.settings.formats.isEmpty || missing == 0)
                    }
                }
                // status por loja (mesmos formatos/livros escolhidos)
                if folder.storeSummaries.count > 1 || folder.settings.store != nil {
                    Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 4) {
                        ForEach(folder.storeSummaries, id: \.store) { r in
                            GridRow {
                                Text(storeDisplayName(r.store))
                                    .font(uiStyle(.callout, weight: .semibold))
                                Text("\(r.have.formatted()) de \(r.files.formatted()) na pasta")
                                    .font(uiStyle(.callout)).monospacedDigit()
                                Text(r.files > r.have
                                     ? "faltam \((r.files - r.have).formatted()) · \(bytes(r.bytesMissing))"
                                     : "completo")
                                    .font(uiStyle(.callout))
                                    .foregroundStyle(r.files > r.have ? Palette.accent : .secondary)
                            }
                        }
                    }
                }
                if !s.skipped.isEmpty {
                    DisclosureGroup("Ver o que ficou fora pelos filtros (\(s.skipped.count))") {
                        Text(s.skipped.joined(separator: "\n"))
                            .font(uiStyle(.caption)).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .font(uiStyle(.callout))
                }
            } else {
                ProgressView().controlSize(.small)
            }

            if folder.running {
                VStack(alignment: .leading, spacing: 6) {
                    if let p = folder.progress, p.total > 0 {
                        ProgressView(value: Double(p.done), total: Double(p.total))
                        HStack {
                            Text(p.current.isEmpty ? "Preparando…" : p.current)
                                .lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Text("\(p.done) de \(p.total) · \(bytes(p.bytesDone)) de \(bytes(p.bytesTotal))")
                                .monospacedDigit().foregroundStyle(.secondary)
                        }
                        .font(uiStyle(.callout))
                    } else {
                        ProgressView().progressViewStyle(.linear)
                        Text("Preparando (renovando links, conferindo a pasta)…")
                            .font(uiStyle(.callout)).foregroundStyle(.secondary)
                    }
                    HStack {
                        Spacer()
                        Button("Cancelar download", role: .cancel) { folder.stop() }
                    }
                }
            }

            if let e = folder.error {
                Label(e, systemImage: "exclamationmark.triangle")
                    .font(uiStyle(.callout)).foregroundStyle(Palette.accent)
            }
            if let r = folder.report { ResultView(r: r, folder: folder) }

            Text("Cada arquivo passa pela pasta interna .baixando e só entra na pasta conferido (md5 do Humble ou do servidor). Rodar de novo baixa só o que falta.")
                .font(uiStyle(.caption)).foregroundStyle(.secondary)
        }
    }
}

/// Resultado da ultima rodada; falhas com Copiar/Exportar.
private struct ResultView: View {
    let r: DownloadReport
    let folder: BooksFolderModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label {
                Text((r.cancelled ? "Parado: " : "Concluído: ")
                     + "\(r.downloaded) baixados (\(bytes(r.bytes))) · "
                     + (r.linked == 1 ? "1 cópia vinculada" : "\(r.linked) cópias vinculadas")
                     + " · \(r.alreadyHad) já estavam na pasta"
                     + (r.failures.isEmpty ? "" : " · \(r.failures.count) falharam"))
            } icon: {
                Image(systemName: r.failures.isEmpty ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                    .foregroundStyle(Palette.accent)
            }
            .font(uiStyle(.callout))
            if !r.failures.isEmpty {
                let text = r.failures.joined(separator: "\n")
                HStack {
                    Text("Falhas (\(r.failures.count))").font(uiStyle(.callout, weight: .semibold))
                    Spacer()
                    Button("Copiar") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(text, forType: .string)
                    }
                    Button("Exportar…") { export(text) }
                }
                ScrollView {
                    Text(text).font(uiStyle(.caption)).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 200)
                .padding(8)
                .background(Color(.textBackgroundColor), in: .rect(cornerRadius: 8))
            }
        }
    }

    private func export(_ text: String) {
        let p = NSSavePanel()
        p.nameFieldStringValue = "falhas-download.txt"
        p.allowedContentTypes = [.plainText]
        guard p.runModal() == .OK, let url = p.url else { return }
        do { try text.write(to: url, atomically: true, encoding: .utf8) }
        catch { folder.error = "Não foi possível exportar: \(error.localizedDescription)" }
    }
}

/// O que baixar: pasta, livros (todos/escolhidos), formatos e limites.
struct DownloadOptionsSection: View {
    let model: LibraryModel
    @Bindable var folder: BooksFolderModel
    @State private var choosing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Pasta").font(uiStyle(.callout, weight: .semibold))
                HStack {
                    Image(systemName: "folder").foregroundStyle(Palette.accent)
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
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Livros").font(uiStyle(.callout, weight: .semibold))
                HStack(spacing: 10) {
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
                    if let only = folder.settings.onlyItems {
                        Button("Escolher… (\(only.count))") { choosing = true }
                    }
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("Loja").font(uiStyle(.callout, weight: .semibold))
                Picker("", selection: Binding(
                    get: { folder.settings.store ?? "" },
                    set: { folder.settings.store = $0.isEmpty ? nil : $0 })) {
                    Text("Todas").tag("")
                    ForEach(Array(Set(model.purchases.compactMap(\.store))).sorted(), id: \.self) { s in
                        Text(storeDisplayName(s)).tag(s)
                    }
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
            }
            .sheet(isPresented: $choosing) {
                BookChooser(db: model.db, chosen: Binding(
                    get: { folder.settings.onlyItems ?? [] },
                    set: { folder.settings.onlyItems = $0 }))
            }

            DownloadFormatControls(folder: folder)
        }
        .disabled(folder.running)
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
                            .foregroundStyle(Palette.accent).font(uiStyle(.caption))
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
                    .foregroundStyle(Palette.accent).lineLimit(1)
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
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(Palette.accent)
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

/// Baixar so livros / formatos / tamanho maximo por formato — a mesma
/// view na janela de download e na aba Downloads dos Ajustes.
struct DownloadFormatControls: View {
    @Bindable var folder: BooksFolderModel

    static let formatChoices: [(String, String)] = [
        ("pdf", "PDF"), ("epub", "EPUB"), ("mobi", "MOBI"),
        ("zip", "ZIP (código)"), ("supplement", "Suplementos"),
        ("download", "Outros"), ("installer", "Instaladores"),
    ]

    private var onlyBooks: Bool { folder.settings.formats == DownloadSettings.bookFormats }

    var body: some View {
        // cada grupo: rotulo em cima, opcoes embaixo em linhas que quebram
        // inteiras (FlowLayout + fixedSize) — numa HStack so, a janela
        // estreita espremia e "EPUB" partia em duas linhas
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Baixar").font(uiStyle(.callout, weight: .semibold))
                FlowLayout(spacing: 10) {
                    Button {
                        folder.settings.formats = DownloadSettings.bookFormats
                    } label: { Label("Marcar só livros (PDF, EPUB, MOBI)", systemImage: "book.closed") }
                    // botao de acao, nao estado: em destaque parecia "ligado"
                    // com ZIP e Suplementos marcados embaixo
                    .buttonStyle(.bordered)
                    .disabled(onlyBooks)
                    .fixedSize()
                    Text(onlyBooks ? "Só livros marcados." : "Livros e outros arquivos marcados.")
                        .font(uiStyle(.caption)).foregroundStyle(.secondary).fixedSize()
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Formatos").font(uiStyle(.callout, weight: .semibold))
                FlowLayout(spacing: 14) {
                    ForEach(Self.formatChoices, id: \.0) { f in
                        Toggle(f.1, isOn: Binding(
                            get: { folder.settings.formats.contains(f.0) },
                            set: { on in
                                if on { folder.settings.formats.insert(f.0) }
                                else { folder.settings.formats.remove(f.0) }
                            }))
                        .toggleStyle(.checkbox)
                        .fixedSize()
                    }
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Tamanho máximo por formato").font(uiStyle(.callout, weight: .semibold))
                FlowLayout(spacing: 16) {
                    ForEach(Self.formatChoices.filter { folder.settings.formats.contains($0.0) }, id: \.0) { f in
                        HStack(spacing: 4) {
                            Text(f.1.components(separatedBy: " ").first ?? f.1)
                            TextField("sem limite", value: Binding(
                                get: { folder.settings.maxMB?[f.0] },
                                set: { v in
                                    var m = folder.settings.maxMB ?? [:]
                                    m[f.0] = (v ?? 0) > 0 ? v : nil
                                    folder.settings.maxMB = m.isEmpty ? nil : m
                                }), format: .number)
                                .textFieldStyle(.roundedBorder).frame(width: 80)
                            Text("MB").foregroundStyle(.secondary)
                        }
                        .fixedSize()
                    }
                }
                Text("Vazio = sem limite. Programas (.exe, .dmg, .pkg, .msi…) nunca são baixados.")
                    .font(uiStyle(.caption)).foregroundStyle(.secondary)
            }
        }
        .disabled(folder.running)
    }
}
