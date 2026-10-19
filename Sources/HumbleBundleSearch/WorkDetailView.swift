import SwiftUI
import LibraryCore

struct WorkDetailView: View {
    let work: WorkRow
    var model: LibraryModel
    var onOpenItem: ((Int64) -> Void)? = nil
    @State private var copies: [CopyRow] = []
    @State private var copyFiles: [Int64: [Download]] = [:]
    @Environment(\.openWindow) private var openWindow
    @State private var seriesName = ""
    @State private var seriesVolume = ""
    @State private var mergeTarget: Int64 = 0
    @State private var unlinkConfirm: CopyRow?
    @State private var mergeConfirm = false
    @State private var moveCopy: CopyRow?
    @State private var moveSearch = ""
    @State private var editTitle = ""
    @State private var editAuthors = ""

    /// Cópias agrupadas por edição, na ordem em que aparecem.
    private var groupedCopies: [(Int64, String, [CopyRow])] {
        var order: [Int64] = []
        var map: [Int64: [CopyRow]] = [:]
        for c in copies {
            let k = c.editionId ?? 0
            if map[k] == nil { order.append(k) }
            map[k, default: []].append(c)
        }
        return order.map { k in
            let group = map[k] ?? []
            let first = group[0]
            let label = [
                first.publisher.map(canonicalPublisher),
                first.pubDate.flatMap { Int($0.prefix(4)).map(String.init) },
                first.isbn13.map { "ISBN \($0)" },
            ].compactMap { $0 }.joined(separator: " · ")
            return (k, label, group)
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                // hero
                HStack(alignment: .top, spacing: 16) {
                    CoverBadge(cover: work.cover.flatMap(URL.init(string:)),
                               format: "work", size: 64)
                    VStack(alignment: .leading, spacing: 6) {
                        FindText(work.title)
                            .font(rounded(.title2, weight: .bold))
                        if let a = work.authors {
                            FindText(a).font(rounded(.callout, weight: .medium))
                                .foregroundStyle(.primary.opacity(0.75))
                        }
                        HStack(spacing: 6) {
                            Text(work.copies == 1 ? "×1 cópia" : "×\(work.copies) cópias")
                                .font(uiStyle(.caption, weight: .bold))
                                .padding(.horizontal, 8).padding(.vertical, 4)
                                .background(Palette.accent.opacity(0.15), in: .capsule)
                                .foregroundStyle(Palette.accent)
                            if let s = work.series {
                                FormatChip(format: s)
                            }
                        }
                        // mesmo lugar da ficha do livro: pe da secao, rente
                        // a borda de baixo da capa, alinhadas ao chip de cima
                        Spacer(minLength: 0)
                        StarRating(rating: work.rating, size: 16) { r in
                            Task { await model.setRating(workId: work.id, r) }
                        }
                    }
                    .frame(minHeight: 64 * 1.35, alignment: .top)
                }
                if let b = work.bundles {
                    Text(b).font(uiStyle(.caption)).foregroundStyle(.secondary)
                }

                SectionCard(title: "Editar obra", icon: "pencil") {
                    VStack(alignment: .leading, spacing: 8) {
                        TextField("Título", text: $editTitle)
                            .textFieldStyle(.roundedBorder)
                        HStack {
                            TextField("Autores (separados por ;)", text: $editAuthors)
                                .textFieldStyle(.roundedBorder)
                            Button("Salvar") {
                                Task {
                                    await model.updateWork(
                                        work.id, title: editTitle,
                                        authors: editAuthors
                                            .split(separator: ";")
                                            .map(String.init))
                                }
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(Palette.accent)
                            .disabled(editTitle.trimmingCharacters(in: .whitespaces).isEmpty)
                        }
                    }
                }

                SectionCard(title: "Coleção / série", icon: "books.vertical") {
                    HStack {
                        TextField("Nome da coleção/série", text: $seriesName)
                            .textFieldStyle(.roundedBorder)
                        TextField("Vol.", text: $seriesVolume)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 56)
                        Button("Salvar") {
                            Task {
                                await model.assignSeries(
                                    workId: work.id, name: seriesName,
                                    volume: seriesVolume.isEmpty ? nil : seriesVolume)
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(Palette.accent)
                    }
                }

                SectionCard(title: "Cópias", icon: "square.on.square") {
                    ForEach(groupedCopies, id: \.0) { (_, label, group) in
                        if !label.isEmpty || groupedCopies.count > 1 {
                            Text(label.isEmpty ? "Edição sem metadados" : label)
                                .font(uiStyle(.caption, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .padding(.top, 6)
                        }
                        ForEach(group) { c in
                            // ações ao topo — mesma régua do "⋯" dos cards
                            HStack(alignment: .top) {
                                VStack(alignment: .leading, spacing: 2) {
                                    FindText(c.remoteName).font(uiStyle(.callout, weight: .medium))
                                    FindText("\(c.bundle) — \(c.purchasedAt?.prefix(10) ?? "")")
                                        .font(uiStyle(.caption)).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if let onOpenItem {
                                    Button {
                                        onOpenItem(c.id)
                                    } label: {
                                        Image(systemName: "arrow.right.circle")
                                    }
                                    .controlSize(.small)
                                    .help("Abre esta cópia na lista de livros")
                                }
                                Button("Mover") {
                                    moveSearch = ""
                                    moveCopy = c
                                }
                                .controlSize(.small)
                                .help("Religa esta cópia a outra obra")
                                Button("Desvincular") {
                                    unlinkConfirm = c
                                }
                                .controlSize(.small)
                                .help("Tira a cópia da edição — volta para a fila de dados a completar")
                            }
                            // mesmas acoes de arquivo do detalhe do livro
                            if let files = copyFiles[c.id], !files.isEmpty {
                                FilesGrid(downloads: files,
                                          onOpenFormat: { f in
                                              Task { await model.openReader(itemId: c.id, format: f, title: c.remoteName) }
                                          },
                                          onDownloadFile: { f in
                                              guard !model.refuseIfRestoring("Download") else { return }
                                              model.booksFolder.startOne(model.db, item: c.id, format: f)
                                              model.showBooks(works: [work.id])
                                          })
                                .padding(.top, 4)
                            }
                            if c.id != group.last?.id { Divider() }
                        }
                    }
                }

                SectionCard(title: "Mesclar", icon: "arrow.triangle.merge") {
                    HStack {
                        Picker("Obra a absorver", selection: $mergeTarget) {
                            Text("escolher…").tag(Int64(0))
                            ForEach(model.works.filter { $0.id != work.id }) {
                                Text($0.title).tag($0.id)
                            }
                        }
                        Button("Absorver nesta") {
                            mergeConfirm = true
                        }
                        .disabled(mergeTarget == 0)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
        }
        .sheet(item: $moveCopy) { c in
            MoveCopySheet(copy: c, currentWorkId: work.id,
                          works: model.works, search: $moveSearch) { target in
                Task { await model.moveItem(c.id, toWork: target) }
            }
        }
        .confirmationDialog("Desvincular esta cópia?",
                            isPresented: Binding(
                                get: { unlinkConfirm != nil },
                                set: { if !$0 { unlinkConfirm = nil } }),
                            titleVisibility: .visible) {
            Button("Desvincular") {
                if let c = unlinkConfirm {
                    Task { await model.unlinkItem(c.id) }
                }
            }
            Button("Cancelar", role: .cancel) { unlinkConfirm = nil }
        } message: {
            Text("A cópia sai da edição e volta para a fila de "
                 + "busca de dados — a próxima passada tenta casá-la de novo.")
        }
        .confirmationDialog("Absorver a obra nesta?",
                            isPresented: $mergeConfirm,
                            titleVisibility: .visible) {
            Button("Absorver") {
                let from = mergeTarget
                mergeTarget = 0
                Task { await model.mergeWork(from: from, into: work.id) }
            }
            Button("Cancelar", role: .cancel) { mergeConfirm = false }
        } message: {
            let t = model.works.first(where: { $0.id == mergeTarget })?.title ?? ""
            Text("\"\(t)\" é absorvida por \"\(work.title)\" — edições, autores "
                 + "e séries migram. Não tem desfazer.")
        }
        .task(id: model.dataVersion) {
            copies = await model.read("cópias da obra") { try await model.db?.copiesOfWork(work.id) } ?? []
            var files: [Int64: [Download]] = [:]
            for c in copies {
                files[c.id] = await model.read("arquivos da cópia") { try await model.db?.downloads(itemId: c.id) } ?? []
            }
            copyFiles = files
            if seriesName.isEmpty, let s = await model.workSeries(work.id).first {
                seriesName = s.name
                seriesVolume = s.volume ?? "" // volume guardado — sem isso salvar apagava
            } else if seriesName.isEmpty {
                seriesName = work.series ?? ""
            }
            if editTitle.isEmpty {
                editTitle = work.title
                // GROUP_CONCAT ja separa por "; " (o mesmo do campo): autor
                // com virgula ("Smith, Jr.") nao vira dois
                editAuthors = work.authors ?? ""
            }
        }
    }
}

/// Sheet de "mover cópia": lista pesquisável de obras destino.
struct MoveCopySheet: View {
    let copy: CopyRow
    let currentWorkId: Int64
    let works: [WorkRow]
    @Binding var search: String
    var onPick: (Int64) -> Void
    @Environment(\.dismiss) private var dismiss

    private var candidates: [WorkRow] {
        let base = works.filter { $0.id != currentWorkId }
        guard !search.isEmpty else { return base }
        let q = search.folding(options: [.diacriticInsensitive, .caseInsensitive],
                               locale: .current)
        return base.filter {
            ($0.title + " " + ($0.authors ?? ""))
                .folding(options: [.diacriticInsensitive, .caseInsensitive],
                         locale: .current)
                .contains(q)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Mover \"\(copy.remoteName)\" para")
                .font(uiStyle(.headline, weight: .semibold))
            TextField("Buscar obra…", text: $search)
                .textFieldStyle(.roundedBorder)
            List(candidates) { w in
                Button {
                    onPick(w.id)
                    dismiss()
                } label: {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(w.title).font(uiStyle(.callout))
                        if let a = w.authors {
                            Text(a).font(uiStyle(.caption)).foregroundStyle(.secondary)
                        }
                    }
                }
                .buttonStyle(.plain)
            }
            .frame(minHeight: 220)
        }
        .padding()
        .frame(width: 420)
    }
}
