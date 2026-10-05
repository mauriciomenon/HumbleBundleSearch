import SwiftUI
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
                Section("Biblioteca") {
                    Label("Todos os livros", systemImage: "books.vertical").tag(SidebarSel.all)
                    Label("Obras (dedup)", systemImage: "square.on.square").tag(SidebarSel.works)
                    Label("Estatísticas", systemImage: "chart.bar").tag(SidebarSel.stats)
                }
                Section("Bundles") {
                    ForEach(model.purchases) { p in
                        VStack(alignment: .leading) {
                            Text(p.title).lineLimit(2)
                            Text("\(String(p.purchasedAt?.prefix(10) ?? "")) · \(p.itemCount) itens")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        .tag(SidebarSel.purchase(p.id))
                    }
                }
            }
            .navigationSplitViewColumnWidth(min: 200, ideal: 250)
            .safeAreaInset(edge: .bottom) {
                if !model.lastSync.isEmpty {
                    Text("Atualizado: \(model.lastSync)")
                        .font(.caption2).foregroundStyle(.secondary).padding(6)
                }
            }
        } content: {
            if model.selection == .stats {
                StatsView(stats: model.stats)
                    .navigationSplitViewColumnWidth(min: 320, ideal: 480)
            } else if model.selection == .works {
                List(model.works, selection: $selectedWork) { w in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(w.title)
                        Text("\(w.copies) cópia(s) · \(w.authors ?? w.series ?? "")")
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                .navigationSplitViewColumnWidth(min: 280, ideal: 360)
                .searchable(text: $model.searchText, prompt: "Título ou autor")
            } else {
                List(model.items, selection: $selectedItem) { row in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(row.remoteName)
                        Text([row.bundle, row.formats].compactMap { $0 }.joined(separator: " — "))
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                .navigationSplitViewColumnWidth(min: 280, ideal: 360)
                .searchable(text: $model.searchText, prompt: "Título, autor, editora, ISBN…")
            }
        } detail: {
            if model.selection == .stats {
                ContentUnavailableView("Estatísticas", systemImage: "chart.bar")
            } else if model.selection == .works {
                if let wid = selectedWork, let w = model.works.first(where: { $0.id == wid }) {
                    WorkDetailView(work: w, model: model)
                } else {
                    ContentUnavailableView("Selecione uma obra", systemImage: "square.on.square")
                }
            } else if let id = selectedItem, let row = model.items.first(where: { $0.id == id }) {
                ItemDetailView(row: row, db: model.db)
            } else {
                ContentUnavailableView("Selecione um livro", systemImage: "book")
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
                } label: {
                    Label("Filtros", systemImage: "line.3.horizontal.decrease.circle")
                }
            }
            ToolbarItem {
                Button { Task { await model.enrich() } } label: {
                    Label("Enriquecer", systemImage: "wand.and.stars")
                }
                .disabled(model.isBusy)
                .help("Busca metadados (ISBN, autor, editora, páginas) no Google Books")
            }
            ToolbarItem {
                Button { Task { await model.syncHumble() } } label: {
                    Label("Sincronizar", systemImage: "arrow.triangle.2.circlepath")
                }
                .disabled(model.isBusy)
                .help("Busca compras novas no Humble via API (cookie em Ajustes)")
            }
            ToolbarItem {
                Button { showImporter = true } label: {
                    Label("Importar…", systemImage: "square.and.arrow.down")
                }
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

struct ItemDetailView: View {
    let row: ItemRow
    let db: LibraryDatabase?
    @State private var downloads: [Download] = []
    @State private var edition: EditionInfo?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Text(row.remoteName).font(.title2).bold()
                if let e = edition {
                    if let a = e.authors { LabeledContent("Autor", value: a) }
                    if let s = e.subtitle { Text(s).foregroundStyle(.secondary) }
                    HStack(spacing: 16) {
                        if let i = e.isbn13 { LabeledContent("ISBN-13", value: i) }
                        if let i = e.isbn10 { LabeledContent("ISBN-10", value: i) }
                    }
                    HStack(spacing: 16) {
                        if let p = e.publisher { LabeledContent("Editora", value: p) }
                        if let d = e.pubDate { LabeledContent("Publicação", value: d) }
                        if let p = e.pages { LabeledContent("Páginas", value: "\(p)") }
                    }
                    if let p = e.place { LabeledContent("Local", value: p) }
                }
                LabeledContent("Bundle", value: row.bundle)
                if let d = row.purchasedAt {
                    LabeledContent("Comprado", value: String(d.prefix(10)))
                }
                if let payee = extrasValue(row.extras, "payee"), edition?.publisher == nil {
                    LabeledContent("Editora", value: payee)
                }
                if let link = extrasValue(row.extras, "url") {
                    LabeledContent("Link", value: link)
                }
                if !row.machineName.isEmpty {
                    LabeledContent("ID", value: row.machineName)
                }
                if !downloads.isEmpty {
                    Text("Arquivos").font(.headline).padding(.top, 8)
                    ForEach(downloads) { dl in
                        LabeledContent(
                            dl.format.uppercased(),
                            value: dl.sizeBytes.map {
                                ByteCountFormatter.string(fromByteCount: $0, countStyle: .file)
                            } ?? "")
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
        }
        .task {
            downloads = (try? await db?.downloads(itemId: row.id)) ?? []
            edition = try? await db?.editionInfo(itemId: row.id)
        }
    }
}
