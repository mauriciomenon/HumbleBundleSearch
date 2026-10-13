import AppKit
import SwiftUI
import LibraryCore

/// `--shot` — renderiza os componentes reais da UI em PNG, sem abrir janela.
/// ImageRenderer não suporta List/ScrollView/NavigationSplitView, então
/// compomos os mesmos subviews (ItemRowView, ItemDetailContent…) em VStacks.
enum Snapshot {
    @MainActor
    static func run() async {
        let model = LibraryModel()
        await model.load()
        guard let db = model.db else { print("sem db"); return }

        let dir = "/tmp/hbs-shots"
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)

        // coluna da lista de livros (largura real ~380)
        save(VStack(alignment: .leading, spacing: 0) {
            ForEach(model.items.prefix(12)) { ItemRowView(row: $0).padding(.horizontal, 10) }
        }.frame(width: 400), "\(dir)/items.png")

        // sidebar de bundles (~250)
        save(VStack(alignment: .leading, spacing: 4) {
            ForEach(model.purchases.prefix(12)) {
                PurchaseRowView(purchase: $0).padding(.horizontal, 10)
            }
        }.frame(width: 250), "\(dir)/sidebar.png")

        // obras (dedup)
        save(VStack(alignment: .leading, spacing: 4) {
            ForEach(model.works.prefix(12)) {
                WorkRowView(work: $0).padding(.horizontal, 10)
            }
        }.frame(width: 380), "\(dir)/works.png")

        // detalhe de um item enriquecido (edição/downloads/cópias pré-carregados)
        // — prefere um com descrição pra cobrir a tela cheia de dados
        var detailRow = model.items.first(where: { $0.cover != nil })
            ?? model.items.first
        for cand in model.items.prefix(40) {
            if let ed = try? await db.editionInfo(itemId: cand.id),
               !(ed.description ?? "").isEmpty {
                detailRow = cand
                break
            }
        }
        if let row = detailRow {
            let edition = try? await db.editionInfo(itemId: row.id)
            let downloads = (try? await db.downloads(itemId: row.id)) ?? []
            let sibs = ((try? await db.copiesOfWork(edition?.workId ?? 0)) ?? [])
                .filter { $0.id != row.id }
            let prov = (try? await db.provenance(itemId: row.id)) ?? []
            save(ItemDetailContent(row: row, downloads: downloads, edition: edition,
                                   siblings: sibs, provenance: prov)
                    .padding().frame(width: 620),
                 "\(dir)/detail.png")
        }

        // livro sem metadados nenhum: os campos continuam na tela, sem dado
        if let bare = model.items.first(where: { $0.needsEnrich }) ?? model.items.last {
            let edition = try? await db.editionInfo(itemId: bare.id)
            let prov = (try? await db.provenance(itemId: bare.id)) ?? []
            save(ItemDetailContent(row: bare, downloads: [], edition: edition, provenance: prov)
                    .padding().frame(width: 620),
                 "\(dir)/detail-bare.png")
        }

        if let s = model.stats {
            save(StatsContent(stats: s).padding().frame(width: 560), "\(dir)/stats.png")
            // rodape da sidebar: conferir que tudo sai no MESMO tamanho
            save(VStack(alignment: .leading, spacing: 8) {
                Divider().opacity(0.6)
                SidebarStatusLine(model: model, onLogin: {})
                AutomationFooter()
            }.padding(12).frame(width: 300), "\(dir)/sidebar-footer.png")
            // formatos dos Ajustes na largura da aba (nada partido no meio)
            save(DownloadFormatControls(folder: model.booksFolder).padding(12).frame(width: 600),
                 "\(dir)/download-formats.png")
            // janela de download: situacao com numeros reais + resultado
            // de exemplo com falhas, e as opcoes
            await model.booksFolder.refresh(db)
            var rep = DownloadReport()
            rep.downloaded = 12; rep.bytes = 312_000_000; rep.linked = 2; rep.alreadyHad = 1865
            rep.failures = ["Learning Git (pdf): HTTP 500", "Linux Pocket Guide (epub): sem link"]
            model.booksFolder.report = rep
            save(VStack(spacing: 16) {
                SectionCard(title: "Situação", icon: "arrow.down.circle") {
                    DownloadStatusSection(model: model, folder: model.booksFolder)
                }
                SectionCard(title: "O que baixar", icon: "slider.horizontal.3") {
                    DownloadOptionsSection(model: model, folder: model.booksFolder)
                }
            }.padding().frame(width: 940), "\(dir)/download-window.png")
            model.booksFolder.report = nil
        }

        // mesma lista em dark mode — pega bug de contraste
        save(VStack(alignment: .leading, spacing: 0) {
            ForEach(model.items.prefix(12)) { ItemRowView(row: $0).padding(.horizontal, 10) }
        }
        .frame(width: 400)
        .environment(\.colorScheme, .dark)
        .background(Color(nsColor: .windowBackgroundColor)),
        "\(dir)/items-dark.png")

        if let row = detailRow {
            let edition = try? await db.editionInfo(itemId: row.id)
            let downloads = (try? await db.downloads(itemId: row.id)) ?? []
            let prov = (try? await db.provenance(itemId: row.id)) ?? []
            save(ItemDetailContent(row: row, downloads: downloads, edition: edition, provenance: prov)
                    .padding().frame(width: 620)
                    .environment(\.colorScheme, .dark)
                    .background(Color(nsColor: .windowBackgroundColor)),
                 "\(dir)/detail-dark.png")
        }

        // detalhe de bundle (compra selecionada na sidebar)
        if let p = model.purchases.first {
            let its = (try? await db.itemRows(purchaseId: p.id)) ?? []
            save(PurchaseDetailContent(purchase: p, items: its)
                    .padding().frame(width: 620), "\(dir)/purchase.png")
        }

        // relatório de bundle com dados reais: alguns títulos meus + alguns fora
        var titles = model.items.prefix(4).map { $0.displayTitle ?? $0.remoteName }
        // edições diferentes: minha anterior (ano maior no bundle) e posterior
        if let t = titles.first {
            titles += ["\(t) (2099)", "\(t) (1990)"]
        }
        titles += ["Designing Data-Intensive Applications", "A Game of Thrones",
                   "livro inexistente xyz 123"]
        if let rows = try? await db.bundleReport(titles.map { BundleEntry(title: $0) }) {
            save(VStack(spacing: 8) {
                ForEach(rows) { ReportRowView(row: $0, onOpenWork: { _ in }) }
            }.padding().frame(width: 560), "\(dir)/compare.png")
        }

        print("shots em \(dir)")
    }

    @MainActor
    private static func save<V: View>(_ view: V, _ path: String) {
        let r = ImageRenderer(content: view)
        r.scale = 2
        guard let img = r.nsImage,
              let tiff = img.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:])
        else { print("snapshot falhou:", path); return }
        try? png.write(to: URL(fileURLWithPath: path))
    }
}
