import SwiftUI
import AppKit
import LibraryCore

private func extrasValue(_ extras: String?, _ key: String) -> String? {
    guard let data = extras?.data(using: .utf8),
          let dict = try? JSONSerialization.jsonObject(with: data) as? [String: String]
    else { return nil }
    return dict[key]
}

struct LibraryView: View {
    @Bindable var model: LibraryModel
    @State private var selectedItem: Int64?
    @State private var selectedWork: Int64?
    @State private var showImporter = false

    var body: some View {
        NavigationSplitView {
            List(selection: $model.selection) {
                Section {
                    Label("Todos os livros", systemImage: "books.vertical.fill")
                        .foregroundStyle(.blue)
                        .badge(model.stats?.totalItems ?? model.items.count)
                        .tag(SidebarSel.all)
                    Label("Obras (dedup)", systemImage: "square.on.square")
                        .foregroundStyle(.indigo)
                        .badge(model.stats?.totalWorks ?? model.works.count)
                        .tag(SidebarSel.works)
                    Label("Estatísticas", systemImage: "chart.bar.fill")
                        .foregroundStyle(Palette.accent)
                        .tag(SidebarSel.stats)
                    Label("Comparar bundle", systemImage: "checkmark.rectangle.stack.fill")
                        .foregroundStyle(.pink)
                        .tag(SidebarSel.compare)
                } header: {
                    Text("Biblioteca")
                        .font(rounded(.caption, weight: .bold))
                        .foregroundStyle(.secondary)
                        .textCase(.uppercase)
                }
                Section {
                    ForEach(model.purchases) { p in
                        PurchaseRowView(purchase: p)
                            .tag(SidebarSel.purchase(p.id))
                    }
                } header: {
                    Label("Bundles", systemImage: "shippingbox.fill")
                        .font(rounded(.caption, weight: .bold))
                        .foregroundStyle(.secondary)
                        .textCase(.uppercase)
                }
            }
            .navigationSplitViewColumnWidth(min: 210, ideal: 260)
            .safeAreaInset(edge: .bottom) {
                if !model.lastSync.isEmpty {
                    Menu {
                        ForEach(model.syncRuns) { r in
                            Label(
                                "\(r.source) — \(String(r.finishedAt?.prefix(16) ?? "")) · \(r.purchasesSeen) compras",
                                systemImage: "clock")
                        }
                    } label: {
                        Label("Atualizado \(String(model.lastSync.prefix(10)))",
                              systemImage: "checkmark.circle.fill")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .symbolRenderingMode(.multicolor)
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .padding(.vertical, 6)
                    .help("Histórico de sincronizações")
                }
            }
        } content: {
            if model.selection == .stats {
                StatsView(stats: model.stats)
                    .navigationSplitViewColumnWidth(min: 340, ideal: 520)
            } else if model.selection == .compare {
                CompareView(model: model)
                    .navigationSplitViewColumnWidth(min: 380, ideal: 560)
            } else if model.selection == .works {
                List(model.works, selection: $selectedWork) { w in
                    WorkRowView(work: w)
                }
                .navigationSplitViewColumnWidth(min: 280, ideal: 380)
                .searchable(text: $model.searchText, prompt: "Título ou autor")
                .overlay {
                    if model.works.isEmpty && !model.searchText.isEmpty {
                        ContentUnavailableView.search(text: model.searchText)
                    }
                }
            } else {
                List(model.items, selection: $selectedItem) { row in
                    ItemRowView(row: row)
                }
                .navigationSplitViewColumnWidth(min: 360, ideal: 480)
                .searchable(text: $model.searchText, prompt: "Título, autor, editora, ISBN…")
                .overlay {
                    if model.items.isEmpty && !model.searchText.isEmpty {
                        ContentUnavailableView.search(text: model.searchText)
                    } else if model.items.isEmpty {
                        ContentUnavailableView("Nenhum livro aqui",
                                               systemImage: "book.closed")
                    }
                }
            }
        } detail: {
            if model.selection == .stats {
                ContentUnavailableView {
                    Label("Estatísticas", systemImage: "chart.bar.fill")
                } description: {
                    Text("Distribuição da biblioteca ao lado.")
                }
            } else if model.selection == .compare {
                ContentUnavailableView {
                    Label("Devo comprar?", systemImage: "checkmark.rectangle.stack")
                } description: {
                    Text("Verde = já tenho · laranja = título parecido · azul = novo.")
                }
            } else if model.selection == .works {
                if let wid = selectedWork, let w = model.works.first(where: { $0.id == wid }) {
                    WorkDetailView(work: w, model: model)
                } else {
                    ContentUnavailableView("Selecione uma obra",
                                           systemImage: "square.on.square")
                }
            } else if let id = selectedItem, let row = model.items.first(where: { $0.id == id }) {
                ItemDetailView(row: row, db: model.db)
            } else if (model.stats?.totalItems ?? 0) == 0 {
                ContentUnavailableView {
                    Label("Biblioteca vazia", systemImage: "books.vertical")
                } description: {
                    Text("Importe um humble-export.json (script em export-humble.js)\n"
                         + "ou configure o cookie em Ajustes e clique em Sincronizar.")
                } actions: {
                    Button("Importar arquivo…") { showImporter = true }
                        .buttonStyle(.borderedProminent)
                }
            } else {
                ContentUnavailableView("Selecione um livro", systemImage: "book.closed")
            }
        }
        .task(id: model.filterKey) {
            await model.reloadItems()
        }
        .toolbar {
            ToolbarItem {
                Menu {
                    Toggle("Busca fuzzy", isOn: $model.fuzzyMode)
                    Divider()
                    Picker("Formato", selection: $model.formatFilter) {
                        Text("Todos").tag(String?.none)
                        ForEach(model.formats, id: \.self) { Text($0.uppercased()).tag(String?($0)) }
                    }
                    Picker("Editora", selection: $model.publisherFilter) {
                        Text("Todas").tag(String?.none)
                        ForEach(model.publishers, id: \.self) { Text($0).tag(String?($0)) }
                    }
                    Picker("Ano", selection: $model.yearFilter) {
                        Text("Todos").tag(String?.none)
                        ForEach(model.years, id: \.self) { Text($0).tag(String?($0)) }
                    }
                    Picker("Loja", selection: $model.storeFilter) {
                        Text("Todas").tag(String?.none)
                        ForEach(model.stores, id: \.self) { Text($0).tag(String?($0)) }
                    }
                    Divider()
                    Picker("Ordenar por", selection: $model.sortMode) {
                        Text("Título").tag(LibraryDatabase.ItemSort.title)
                        Text("Compra recente").tag(LibraryDatabase.ItemSort.recent)
                        Text("Editora").tag(LibraryDatabase.ItemSort.publisher)
                    }
                } label: {
                    Label("Filtros", systemImage: "line.3.horizontal.decrease.circle")
                }
            }
            ToolbarItem {
                Button {
                    let p = NSSavePanel()
                    p.nameFieldStringValue = "biblioteca.csv"
                    p.allowedContentTypes = [.commaSeparatedText]
                    if p.runModal() == .OK, let url = p.url {
                        Task {
                            if let csv = await model.exportCSV() {
                                try? csv.write(to: url, atomically: true, encoding: .utf8)
                            }
                        }
                    }
                } label: {
                    Label("Exportar CSV", systemImage: "square.and.arrow.up")
                }
                .keyboardShortcut("e", modifiers: [.command, .shift])
                .help("Exporta a biblioteca inteira em CSV (re-importável)")
            }
            ToolbarItem {
                Button { Task { await model.enrich() } } label: {
                    Label("Enriquecer", systemImage: "wand.and.stars")
                }
                .disabled(model.isBusy)
                .keyboardShortcut("e", modifiers: .command)
                .help("Busca metadados (ISBN, autor, editora, páginas) no Google Books")
            }
            ToolbarItem {
                Button { Task { await model.syncHumble() } } label: {
                    Label("Sincronizar", systemImage: "arrow.triangle.2.circlepath")
                }
                .disabled(model.isBusy)
                .keyboardShortcut("r", modifiers: .command)
                .help("Busca compras novas no Humble via API (cookie em Ajustes)")
            }
            ToolbarItem {
                Button { showImporter = true } label: {
                    Label("Importar…", systemImage: "square.and.arrow.down")
                }
                .keyboardShortcut("i", modifiers: .command)
            }
            ToolbarItem(placement: .status) {
                if model.isBusy { ProgressView().controlSize(.small) }
            }
        }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.json, .commaSeparatedText]) { result in
            if case .success(let url) = result {
                Task { await model.importFile(url) }
            }
        }
        .alert("Importação", isPresented: Binding(
            get: { model.alertMessage != nil },
            set: { if !$0 { model.alertMessage = nil } })
        ) {
            Button("OK") { model.alertMessage = nil }
        } message: {
            Text(model.alertMessage ?? "")
        }
    }
}

/// Linha de bundle na sidebar.
struct PurchaseRowView: View {
    let purchase: PurchaseRow
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(purchase.title).lineLimit(2)
                .font(rounded(.callout, weight: .medium))
            HStack(spacing: 4) {
                if let store = purchase.store, store != "humble" {
                    Text(store).font(rounded(.caption2, weight: .bold))
                        .foregroundStyle(.purple)
                    Text("·")
                }
                Text(String(purchase.purchasedAt?.prefix(10) ?? ""))
                Text("·")
                Text("\(purchase.itemCount) itens").monospacedDigit()
            }
            .font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// Linha de obra (dedup) na coluna do meio.
struct WorkRowView: View {
    let work: WorkRow
    var body: some View {
        HStack(spacing: 10) {
            CoverBadge(cover: work.cover.flatMap(URL.init(string:)),
                       format: "work", size: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(work.title).font(rounded(.callout, weight: .semibold))
                    .lineLimit(2)
                Text(work.authors ?? work.publisher.map(canonicalPublisher)
                     ?? work.series ?? "")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Text("×\(work.copies)")
                .font(rounded(.caption, weight: .bold)).monospacedDigit()
                .padding(.horizontal, 7).padding(.vertical, 3)
                .background(.indigo.opacity(0.15), in: .capsule)
                .foregroundStyle(.indigo)
        }
    }
}

/// Linha de livro na coluna do meio: capa + título + autores + bundle/formatos.
struct ItemRowView: View {
    let row: ItemRow
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            CoverBadge(cover: row.cover.flatMap(URL.init(string:)),
                       format: row.formats?.split(separator: ",").first
                        .map(String.init) ?? "book")
            VStack(alignment: .leading, spacing: 3) {
                Text(row.displayTitle ?? row.remoteName)
                    .font(rounded(.callout, weight: .semibold))
                    .lineLimit(2)
                if let sub = row.authors
                    ?? extrasValue(row.extras, "payee").map(canonicalPublisher) {
                    Text(sub).font(.caption)
                        .foregroundStyle(.secondary).lineLimit(1)
                }
                HStack(spacing: 6) {
                    Text(row.store.map { $0 == "humble" ? row.bundle : "\(row.bundle) · \($0)" }
                             ?? row.bundle)
                        .font(.caption)
                        .foregroundStyle(.secondary).lineLimit(1)
                        .layoutPriority(-1)
                    Spacer(minLength: 4)
                    ForEach(row.formats?.split(separator: ",")
                        .map { String($0) } ?? [], id: \.self) {
                        FormatChip(format: $0)
                    }
                }
            }
        }
        .padding(.vertical, 3)
    }
}

/// Conteúdo do detalhe (sem ScrollView — permite snapshot headless via ImageRenderer).
struct ItemDetailContent: View {
    let row: ItemRow
    let downloads: [Download]
    let edition: EditionInfo?

    private var primaryFormat: String {
        row.formats?.split(separator: ",").first.map(String.init) ?? "book"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
                // hero
                HStack(alignment: .top, spacing: 16) {
                    CoverBadge(cover: edition?.coverURL, format: primaryFormat, size: 140)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(row.displayTitle ?? row.remoteName)
                            .font(rounded(.title2, weight: .bold))
                        if let s = edition?.subtitle {
                            Text(s).font(.subheadline).foregroundStyle(.secondary)
                        }
                        if let a = edition?.authors {
                            Text(a).font(rounded(.callout, weight: .medium))
                                .foregroundStyle(.primary.opacity(0.75))
                        }
                        HStack(spacing: 6) {
                            ForEach(row.formats?.split(separator: ",")
                                .map { String($0) } ?? [], id: \.self) {
                                FormatChip(format: $0)
                            }
                        }
                    }
                }

                // metadados em grade
                SectionCard(title: "Edição", icon: "info.circle") {
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())],
                              spacing: 12) {
                        if let e = edition {
                            if let p = e.publisher {
                                MetaField(label: "Editora", value: canonicalPublisher(p))
                            }
                            if let d = e.pubDate { MetaField(label: "Publicação", value: d) }
                            if let i = e.isbn13 { MetaField(label: "ISBN-13", value: i) }
                            if let i = e.isbn10 { MetaField(label: "ISBN-10", value: i) }
                            if let p = e.pages { MetaField(label: "Páginas", value: "\(p)") }
                            if let p = e.place { MetaField(label: "Local", value: p) }
                            if let l = e.language { MetaField(label: "Idioma", value: l) }
                        }
                        if let payee = extrasValue(row.extras, "payee"),
                           edition?.publisher == nil {
                            MetaField(label: "Editora", value: payee)
                        }
                    }
                    if edition == nil {
                        Text("Sem metadados — rode Enriquecer")
                            .font(.caption).foregroundStyle(.secondary)
                    } else if edition?.isSkeleton == true {
                        Label("Metadados pendentes — a sincronização diária "
                              + "completa quando a fonte externa permitir",
                              systemImage: "clock.arrow.circlepath")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }

                SectionCard(title: "Compra", icon: "bag") {
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())],
                              spacing: 12) {
                        MetaField(label: "Bundle", value: row.bundle)
                        if let d = row.purchasedAt {
                            MetaField(label: "Comprado em", value: String(d.prefix(10)))
                        }
                        if !row.machineName.isEmpty {
                            MetaField(label: "ID remoto", value: row.machineName)
                        }
                    }
                    if let link = extrasValue(row.extras, "url"),
                       let url = URL(string: link), url.scheme?.hasPrefix("http") == true,
                       let host = url.host?.replacingOccurrences(of: "www.", with: "") {
                        Button {
                            NSWorkspace.shared.open(url)
                        } label: {
                            Label("Ver em \(host)", systemImage: "arrow.up.right.square")
                                .font(.callout)
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(Palette.accent)
                        .padding(.top, 4)
                    }
                }

                if let desc = edition?.description, !desc.isEmpty {
                    SectionCard(title: "Sobre", icon: "text.alignleft") {
                        Text(desc).font(.callout).foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                }

                if let toc = edition?.toc, !toc.isEmpty {
                    SectionCard(title: "Sumário", icon: "list.bullet") {
                        ForEach(toc.prefix(15), id: \.self) {
                            Text($0).font(.caption)
                        }
                        if toc.count > 15 {
                            Text("… e mais \(toc.count - 15)")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }

                if !downloads.isEmpty {
                    SectionCard(title: "Arquivos", icon: "arrow.down.doc") {
                        ForEach(downloads) { dl in
                            HStack {
                                FormatChip(format: dl.format)
                                if let path = dl.localPath {
                                    Image(systemName: "internaldrive")
                                        .foregroundStyle(.green)
                                        .help("No disco: \(path)")
                                    Button("Revelar") {
                                        NSWorkspace.shared.activateFileViewerSelecting(
                                            [URL(fileURLWithPath: path)])
                                    }
                                    .controlSize(.small)
                                    .buttonStyle(.borderless)
                                }
                                Spacer()
                                Text(dl.sizeBytes.map {
                                    ByteCountFormatter.string(fromByteCount: $0, countStyle: .file)
                                } ?? "")
                                .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct ItemDetailView: View {
    let row: ItemRow
    let db: LibraryDatabase?
    @State private var downloads: [Download] = []
    @State private var edition: EditionInfo?

    var body: some View {
        ScrollView {
            ItemDetailContent(row: row, downloads: downloads, edition: edition)
                .padding()
        }
        .task {
            downloads = (try? await db?.downloads(itemId: row.id)) ?? []
            edition = try? await db?.editionInfo(itemId: row.id)
        }
    }
}
