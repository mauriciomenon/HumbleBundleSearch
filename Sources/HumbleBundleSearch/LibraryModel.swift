import Foundation
import LibraryCore

enum SidebarSel: Hashable {
    case all
    case works
    case stats
    case compare
    case purchase(Int64)

    var key: String {
        switch self {
        case .all: "all"
        case .works: "works"
        case .stats: "stats"
        case .compare: "compare"
        case .purchase(let id): "p\(id)"
        }
    }

    /// Modo ficha de bundle — filtros de itens não se aplicam.
    var isPurchase: Bool {
        if case .purchase = self { return true }
        return false
    }
}

@Observable @MainActor
final class LibraryModel {
    var db: LibraryDatabase?
    var purchases: [PurchaseRow] = []
    var items: [ItemRow] = []
    var works: [WorkRow] = []
    var stats: LibraryStats?
    var formats: [String] = []
    var publishers: [String] = []
    var years: [String] = []
    /// Anos de publicação das edições — filtro separado do ano de compra.
    var pubYears: [String] = []
    var stores: [String] = []
    var lastSync: String = ""
    var syncRuns: [SyncRunRow] = []
    /// Ultimo sync tentou e nao achou sessao — banner persistente ate
    /// a proxima sync bem-sucedida.
    var sessionExpired = false

    /// O agente roda 1x/dia (09:00); sem sync ha >36h significa que o
    /// job esta falhando em silencio (sessao morta, binario movido…).
    var syncStale: Bool {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        f.timeZone = TimeZone(identifier: "UTC")
        // sem POSIX, calendário não-gregoriano parseia o ano errado e o
        // banner de "sync parado" falha
        f.locale = Locale(identifier: "en_US_POSIX")
        guard let d = f.date(from: lastSync) else { return false }
        return Date().timeIntervalSince(d) > 36 * 3600
    }
    /// Busy por OPERAÇÃO, não flag global — um defer solto desligava a
    /// flag no meio de outra operação concorrente (import durante enrich
    /// reativava o botão Enriquecer cedo).
    // contador, nao Set: duas ops "enrich" concorrentes zeravam o flag
    // quando a PRIMEIRA acabava (remove() tirava o token compartilhado)
    private var busyOps = 0
    var isBusy: Bool { busyOps > 0 }
    /// O que está rodando agora ("Importando…", "Sincronizando…") — o
    /// spinner sozinho não dizia qual operação ocupava a app.
    var busyLabel: String?
    /// Serializa TODAS as formas de enriquecimento (all/pending/selecao).
    private var enrichRunning = false
    /// Enrich em andamento em qualquer forma — isBusy sobe DEPOIS do
    /// guard num caminho e deixava uma janela com o retry clicavel.
    var enrichBusy: Bool { enrichRunning || enrichTask != nil }
    private func withBusy<R>(_ op: String,
                             _ work: () async -> R) async -> R {
        let labels: [String: String] = [
            "import": "Importando…", "sync": "Sincronizando…",
            "link": "Vinculando arquivos…", "report": "Gerando relatório…",
            "export": "Exportando…", "enrich": "Enriquecendo…",
        ]
        busyOps += 1
        if busyLabel == nil { busyLabel = labels[op] }
        defer {
            busyOps -= 1
            if busyOps == 0 { busyLabel = nil }
        }
        return await work()
    }
    var alertMessage: String?
    /// Título do alerta — "Importação" genérico escondia erros de sync/export.
    var alertTitle = "Aviso"
    var dataVersion = 0

    var searchText = ""
    var fuzzyMode = false
    var formatFilter: String?
    var publisherFilter: String?
    var yearFilter: String?
    /// Ano de PUBLICAÇÃO da edição (stats clicam aqui), não o de compra.
    var pubYearFilter: String?
    /// Autor exato vindo das barras de stats — não polui a caixa de busca.
    var authorFilter: String?
    var storeFilter: String?
    /// Ordenações persistidas entre sessões — escolher "por autor" não
    /// voltava pra "título" a cada relaunch.
    var sortMode: LibraryDatabase.ItemSort = {
        UserDefaults.standard.string(forKey: "itemSort")
            .flatMap(LibraryDatabase.ItemSort.init) ?? .title
    }() {
        didSet { UserDefaults.standard.set(sortMode.rawValue, forKey: "itemSort") }
    }
    /// Ordenação da lista de bundles na sidebar (nome/data de compra).
    var purchaseSort: LibraryDatabase.PurchaseSort = {
        UserDefaults.standard.string(forKey: "purchaseSort")
            .flatMap(LibraryDatabase.PurchaseSort.init) ?? .recent
    }() {
        didSet { UserDefaults.standard.set(purchaseSort.rawValue, forKey: "purchaseSort") }
    }
    var pendingOnly = false
    var dupOnly = false
    var selection: SidebarSel = .all

    var pendingCount = 0
    var enrichProgress: String?

    var reportURL = ""
    var reportPaste = ""
    var reportRows: [BundleReportRow]?
    /// Resultado da conferencia de downloads de um pedido
    /// (link /downloads?key=…) — lista separada do compare de bundle.
    var dlCheckRows: [DownloadCheckRow]?
    var reportError: String?

    /// mudança nessa chave dispara reload via .task(id:)
    var filterKey: String {
        "\(selection.key)|\(searchText)|\(fuzzyMode)|\(formatFilter ?? "")|\(publisherFilter ?? "")|\(yearFilter ?? "")|\(pubYearFilter ?? "")|\(authorFilter ?? "")|\(storeFilter ?? "")|\(pendingOnly)|\(dupOnly)|\(sortMode.rawValue)|\(purchaseSort.rawValue)"
    }

    var selectedPurchaseId: Int64? {
        if case .purchase(let id) = selection { id } else { nil }
    }

    /// Navegacao programatica (Ver obra, Abrir minha copia, outras copias)
    /// limpa filtros — senao o alvo pode nao estar na lista filtrada e o
    /// detalhe abre em placeholder vazio.
    func clearFilters() {
        searchText = ""; fuzzyMode = false
        formatFilter = nil; publisherFilter = nil; yearFilter = nil
        pubYearFilter = nil; authorFilter = nil
        storeFilter = nil; pendingOnly = false; dupOnly = false
    }

    /// Status de sync/pendência sem reload pesado — o AGENTE diário
    /// escreve no banco por fora; com o app aberto, lastSync/syncRuns/
    /// pendingCount ficavam velhos até alguém mexer num filtro.
    func refreshSyncStatus() async {
        syncRuns = (try? await db?.syncRuns()) ?? syncRuns
        if let s = try? await db?.lastSync() { lastSync = s.finishedAt }
        pendingCount = (try? await db?.pendingCount()) ?? pendingCount
    }

    func load() async {
        if db == nil {
            guard let url = try? LibraryDatabase.defaultURL(),
                  let db = try? LibraryDatabase(path: url.path) else { return }
            self.db = db
        }
        purchases = (try? await db?.purchaseRows(sort: purchaseSort)) ?? []
        works = (try? await db?.workRows()) ?? []
        formats = (try? await db?.distinctFormats()) ?? []
        publishers = (try? await db?.distinctPublishers()) ?? []
        years = (try? await db?.distinctYears()) ?? []
        pubYears = (try? await db?.distinctPubYears()) ?? []
        stores = (try? await db?.distinctStores()) ?? []
        stats = try? await db?.stats()
        // sem debounce: load() também roda no fim de task cancelada
        // (enrich cancelado) — dormir aqui abortava o refresh todo
        await reloadItems(debounced: false)
        syncRuns = (try? await db?.syncRuns()) ?? []
        if let s = try? await db?.lastSync() { lastSync = s.finishedAt }
        dataVersion += 1
    }

    func reloadItems(debounced: Bool = true) async {
        do {
            // debounce de verdade: task cancelada (filtro mudou de novo)
            // morre AQUI no sleep — com try? cada tecla dispararia reload
            if debounced { try await Task.sleep(for: .milliseconds(150)) }
            pendingCount = (try await db?.pendingCount()) ?? 0
            purchases = (try? await db?.purchaseRows(sort: purchaseSort)) ?? purchases
            switch selection {
            case .works:
                var rows = (try await db?.workRows(
                    search: searchText, format: formatFilter,
                    publisher: publisherFilter, year: yearFilter,
                    pubYear: pubYearFilter, author: authorFilter,
                    store: storeFilter, sort: sortMode)) ?? []
                if dupOnly { rows.removeAll { $0.copies < 2 } }
                works = rows
            case .stats:
                stats = try await db?.stats()
            case .compare:
                break
            case .purchase:
                // bundle selecionado mostra a lista INTEIRA do bundle —
                // busca/filtros da sessão anterior escondiam livros e o
                // detalhe caía num fallback duplicado
                items = (try await db?.itemRows(
                    purchaseId: selectedPurchaseId, sort: sortMode)) ?? []
            case .all:
                let fuzzy = fuzzyMode && !searchText.isEmpty
                var rows = try await db?.itemRows(
                    purchaseId: selectedPurchaseId,
                    search: fuzzy ? "" : searchText, format: formatFilter,
                    publisher: publisherFilter, year: yearFilter,
                    pubYear: pubYearFilter, author: authorFilter,
                    store: storeFilter, pendingOnly: pendingOnly,
                    sort: sortMode) ?? []
                if fuzzy {
                    rows = rows
                        .compactMap { row -> (ItemRow, Int)? in
                            // título enriquecido + autores entram no alvo —
                            // só remoteName+bundle ignorava metadados
                            Fuzzy.score(searchText,
                                in: "\(row.displayTitle ?? row.remoteName) "
                                    + "\(row.authors ?? "") \(row.bundle)")
                                .map { (row, $0) }
                        }
                        .sorted { $0.1 < $1.1 }
                        .map(\.0)
                }
                items = rows
            }
        } catch {
            // CancellationError e o debounce funcionando — erro de banco
            // de verdade nao pode sair mudo
            if !(error is CancellationError) {
                Log.write("ui", "reload falhou: \(error)")
            }
        }
    }

    func importFile(_ url: URL) async {
        guard let db else { return }
        await withBusy("import") {
            do {
                let data = try Data(contentsOf: url)
                let r = url.pathExtension.lowercased() == "csv"
                    ? try await db.importCSV(data, source: url.lastPathComponent)
                    : try await db.importHumbleExport(data)
                alertTitle = "Importação"
                alertMessage = "\(r.ordersSeen) compras, \(r.itemsUpserted) itens, \(r.downloadsUpserted) arquivos"
                    + (r.ordersFailed > 0
                       ? " — \(r.ordersFailed) orders ignoradas (payload inválido)"
                       : "")
                await load()
            } catch {
                alertTitle = "Falha na importação"
                alertMessage = error.localizedDescription
            }
        }
    }

    func syncHumble() async {
        guard let db else { return }
        await withBusy("sync") {
            do {
                let r = try await db.syncHumbleAuto()
                sessionExpired = false
                Log.write("sync",
                          "\(r.ordersSeen) orders, \(r.itemsUpserted) itens, "
                          + "\(r.downloadsUpserted) arquivos"
                          + (r.ordersFailed > 0
                             ? " (\(r.ordersFailed) orders falharam)" : ""))
                alertTitle = "Sincronização"
                alertMessage = "Sync: \(r.ordersSeen) compras, \(r.itemsUpserted) itens, \(r.downloadsUpserted) arquivos"
                    + (r.ordersFailed > 0
                       ? " — \(r.ordersFailed) orders falharam na API (parcial)"
                       : "")
                await load()
            } catch is LibraryDatabase.SyncAuthError {
                sessionExpired = true
                alertTitle = "Sincronização"
                alertMessage = "Sem sessão do Humble — faça login no Safari ou cole o cookie em Ajustes (⌘,)"
            } catch {
                alertTitle = "Falha na sincronização"
                alertMessage = error.localizedDescription
            }
        }
    }

    func runReport() async {
        guard let db else { return }
        reportError = nil
        reportRows = nil; dlCheckRows = nil
        // link de pedido (/downloads?key=…) → conferência de baixados;
        // link de bundle (/books/…) → comparacao "devo comprar?"
        if let url = URL(string: reportURL.trimmingCharacters(in: .whitespaces)),
           url.path.contains("/downloads") {
            await runDownloadCheck(url)
            return
        }
        await withBusy("report") {
            do {
                var entries: [BundleEntry]
                if !reportPaste.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    var seen = Set<String>()
                    entries = reportPaste
                        .split(separator: "\n")
                        .map { String($0).trimmingCharacters(in: .whitespaces) }
                        .filter {
                            !$0.isEmpty
                                && seen.insert(LibraryDatabase
                                    .normalizeTitle($0)).inserted
                        }
                        .map { BundleEntry(title: $0) }
                } else if let url = URL(string: reportURL.trimmingCharacters(in: .whitespaces)) {
                    let page = try await BundleScraper.fetch(url)
                    entries = page.entries
                    // bundle encerrado nao tem grid — diz isso em vez de
                    // esperar 15s de render pra achar nada
                    if page.ended {
                        reportRows = []
                        reportError = "Bundle encerrado"
                            + (page.liveRange.map { " (ativo de \($0))." }
                               ?? " — a página não lista mais os itens.")
                        return
                    }
                    // pagina nova do Humble (React): HTML veio sem itens —
                    // renderiza num WKWebView escondido e le o DOM
                    if entries.count < 2 {
                        let rendered = await BundlePageRenderer.fetchTitles(url)
                        if !rendered.isEmpty {
                            entries = rendered.map { BundleEntry(title: $0) }
                        } else if entries.isEmpty {
                            reportError = "A página não listou itens no "
                                + "HTML nem renderizada — cole os títulos "
                                + "abaixo, um por linha."
                            return
                        }
                    }
                } else {
                    reportError = "URL inválida"
                    return
                }
                reportRows = try await db.bundleReport(entries)
            } catch {
                reportError = "Falhou: \(error.localizedDescription)"
            }
        }
    }

    /// "Baixei tudo deste pedido?" — o key= do link /downloads?key=… e o
    /// gamekey. Se o pedido ainda nao esta no banco, ensureOrder busca
    /// so ele na API com a sessao resolvida — sem sync full.
    func runDownloadCheck(_ url: URL) async {
        guard let db else { return }
        await withBusy("report") {
            do {
                guard let key = URLComponents(url: url,
                          resolvingAgainstBaseURL: false)?
                        .queryItems?.first(where: { $0.name == "key" })?.value,
                      !key.isEmpty else {
                    reportError = "Link sem key= — cole o endereço "
                        + "completo da página de downloads."
                    return
                }
                guard try await db.ensureOrder(key) else {
                    reportError = "Pedido não encontrado — nem na "
                        + "biblioteca nem na API do Humble."
                    return
                }
                let rows = try await db.downloadCheck(gamekey: key)
                dlCheckRows = rows
                if rows.isEmpty {
                    reportError = "Pedido sem itens com downloads."
                }
            } catch LibraryDatabase.SyncAuthError.noSession {
                sessionExpired = true
                reportError = "Sessão do Humble expirada — "
                    + "salve uma nova nos Ajustes."
            } catch {
                reportError = "Falhou: \(error.localizedDescription)"
            }
        }
    }

    /// Enrich global da toolbar — virou enrichTask pra poder CANCELAR:
    /// antes rodava solto (spinner mudo, botao Cancelar nao aparecia e
    /// os loops internos nem checavam isCancelled).
    func enrich() {
        guard db != nil, enrichTask == nil, !enrichRunning else { return }
        enrichRunning = true
        enrichTask = Task {
            defer { enrichTask = nil; enrichRunning = false
                    enrichProgress = nil }
            await runEnrichAll()
        }
    }

    private func runEnrichAll() async {
        guard let db else { return }
        await withBusy("enrich") {
            do {
                enrichProgress = "Iniciando…"
                let (r, covers, ol, descs) = try await db.enrichAll { [weak self] phase in
                    Task { @MainActor in
                        self?.enrichProgress = phase
                    }
                }
                if Task.isCancelled {
                    enrichProgress = nil
                    alertTitle = "Enriquecimento"
                    alertMessage = "Cancelado — o que já foi gravado continua na biblioteca."
                    await load()
                    return
                }
                enrichProgress = nil
                Log.write("enrich",
                          "\(r.matched)/\(r.checked) matched, \(r.failed) falhas, "
                          + "\(r.netErrors) rede, \(covers) capas, "
                          + "\(descs) sinopses, ol:\(ol)")
                alertTitle = "Enriquecimento"
                alertMessage = "Enriquecidos: \(r.matched)/\(r.checked)"
                    + (r.failed > 0 ? " (\(r.failed) falhas)" : "")
                    + (r.netErrors > 0
                       ? " (\(r.netErrors) erros de rede — retentar depois)" : "")
                    + " · \(covers) capas · \(descs) sinopses · OL: \(ol)"
                await load()
            } catch {
                alertTitle = "Falha no enriquecimento"
                alertMessage = error.localizedDescription
            }
        }
    }

    func exportCSV() async -> String? {
        do {
            return try await db?.exportCSV()
        } catch {
            // try? silenciava erro de query — exportação que falhava
            // parecia ter funcionado (save dialog abria com nil)
            alertTitle = "Exportar"
            alertMessage = "Exportação falhou: \(error.localizedDescription)"
            return nil
        }
    }

    /// Vincula arquivos de uma pasta — global ou só os downloads de um
    /// item (menu "…" do card Arquivos). O objetivo é achar e abrir o
    /// livro; o escopo por item é só prioridade, não exclusão.
    func linkLocalFolder(_ url: URL, onlyItem itemId: Int64? = nil) async {
        guard let db else { return }
        await withBusy("link") {
            do {
                let n = try await db.linkLocalFiles(in: url, onlyItem: itemId)
                alertTitle = "Vinculação"
                alertMessage = n > 0
                    ? "\(n) arquivos locais vinculados aos downloads"
                    : "Nenhum arquivo da pasta casa com os downloads (por md5)"
                Log.write("files",
                          "vincular \(url.path) item=\(itemId ?? -1): \(n)")
                await load()
            } catch {
                alertTitle = "Falha na vinculação"
                alertMessage = "Varredura falhou: \(error.localizedDescription)"
            }
        }
    }

    /// Varre as pastas globais configuradas (Ajustes, máx. 3) e vincula
    /// tudo que casar por md5 — o item atual atualiza via dataVersion.
    func linkConfiguredFolders() async {
        guard let db else { return }
        let folders = SearchFolders.all
        guard !folders.isEmpty else {
            alertTitle = "Vinculação"
            alertMessage = "Nenhuma pasta configurada — ajuste em Ajustes (⌘,)"
            return
        }
        await withBusy("link") {
            var total = 0, failed = 0
            for path in folders {
                do {
                    total += try await db.linkLocalFiles(
                        in: URL(fileURLWithPath: path))
                } catch {
                    // uma pasta removida não deve fingir "Nada casou" —
                    // vai pro log e pro resumo
                    failed += 1
                    Log.write("files", "vincular \(path): falhou — \(error.localizedDescription)")
                }
            }
            alertTitle = "Vinculação"
            alertMessage = total > 0
                ? "\(total) arquivos vinculados em \(folders.count) pasta(s)"
                : "Nada casou por md5 nas pastas configuradas"
            if failed > 0 {
                alertMessage! += " — \(failed) pasta(s) falharam (ver log)"
            }
            Log.write("files", "vincular pastas globais: \(total)")
            await load()
        }
    }

    func deleteItem(_ id: Int64) async {
        await deleteItems([id])
    }

    /// Apaga vários itens numa transação só — um FTS rebuild no fim,
    /// não um por item (apagar 50 travava a UI por ~30s).
    func deleteItems(_ ids: [Int64]) async {
        do {
            try await db?.deleteItems(ids)
            await load()
        } catch {
            alertTitle = "Falha ao apagar"
            alertMessage = error.localizedDescription
        }
    }

    func deletePurchase(_ id: Int64) async {
        do {
            try await db?.deletePurchase(id)
            if case .purchase(let sel) = selection, sel == id { selection = .all }
            await load()
        } catch {
            alertTitle = "Falha ao apagar"
            alertMessage = error.localizedDescription
        }
    }

    /// Re-tenta enriquecer um item — true casou, false sem match,
    /// nil = erro (o alerta real já foi mostrado; o chamador não deve
    /// sobrescrever com "Sem resultado").
    @discardableResult
    func enrichItem(_ id: Int64) async -> Bool? {
        // mesmo guard dos lotes: o retry solto rodava em paralelo com
        // enrichAll e nao marcava isBusy (botao seguia clicavel).
        // Sem alerta aqui era no-op mudo — o chamador trata nil como
        // "alerta ja exibido" e nao mostraria nada.
        guard !enrichRunning else {
            alertTitle = "Enriquecimento"
            alertMessage = "Já existe um enriquecimento em andamento."
            return nil
        }
        enrichRunning = true
        defer { enrichRunning = false }
        return await withBusy("enrich") {
            do {
                let ok = try await db?.enrichItem(id) ?? false
                // ok==false pode ter escrito mesmo assim (apply na edição
                // já existente) — recarrega sempre pra não ficar stale
                await load()
                return ok
            } catch {
                alertTitle = "Falha ao enriquecer"
                alertMessage = error.localizedDescription
                return nil
            }
        }
    }

    /// Task do enriquecimento em lote — a status bar oferece Cancelar.
    var enrichTask: Task<Void, Never>?

    /// Enriquece a fila inteira de pendentes (sem edição, esqueléticas
    /// ou sem sinopse). Guard: um enriquecimento por vez — o context menu
    /// podia disparar uma segunda passada concorrente na API.
    func enrichPending() {
        // enrichRunning tambem barra enrichAll da toolbar — o guard por
        // enrichTask so via batch-vs-batch e deixava os dois correrem
        // em paralelo (dobra de chamadas na API)
        guard enrichTask == nil, !enrichRunning else { return }
        enrichRunning = true
        enrichTask = Task {
            defer { enrichTask = nil; enrichRunning = false }
            let ids = (try? await db?.pendingItemIds()) ?? []
            await enrichItems(Set(ids))
        }
    }

    /// Re-enriquece os itens selecionados — mesmo guard do enrichPending
    /// (um enriquecimento por vez).
    func enrichSelected(_ ids: Set<Int64>) {
        guard enrichTask == nil, !enrichRunning else { return }
        enrichRunning = true
        enrichTask = Task {
            defer { enrichTask = nil; enrichRunning = false }
            await enrichItems(ids)
        }
    }

    /// Re-enriquece os itens selecionados que ainda são pendentes.
    /// FTS e capas são refeitos uma vez no fim — não a cada item.
    func enrichItems(_ ids: Set<Int64>) async {
        // fila vazia não é "sem resultado" — a pendência pode ter sido
        // resolvida entre a contagem e o clique
        guard !ids.isEmpty else {
            alertTitle = "Enriquecimento"
            alertMessage = "Nenhum item pendente no momento."
            return
        }
        await withBusy("enrich") {
            var ok = 0, n = 0, errs = 0
            for id in ids.sorted() {
                if Task.isCancelled { break }
                n += 1
                enrichProgress = "Enriquecendo \(n)/\(ids.count)…"
                switch try? await db?.enrichItemCore(id) {
                case true: ok += 1
                case nil: errs += 1 // erro real — o try? nao pode virar "sem match"
                default: break
                }
                // educado com a API — o try? é intencional: dormir numa
                // task cancelada só acelera a saída do loop
                try? await Task.sleep(for: .milliseconds(300))
            }
            enrichProgress = nil
            // mesmo cancelado: itens ja gravados PRECISAM entrar no FTS e
            // na lista — o que se pula e so o prefetch de capas (rede)
            try? await db?.rebuildFTS()
            if !Task.isCancelled { _ = await db?.prefetchCovers() }
            await load()
            alertTitle = "Enriquecimento"
            if Task.isCancelled {
                alertMessage = "Cancelado — \(ok)/\(n) itens atualizados antes de parar."
            } else {
                alertMessage = ok == 0 && errs == 0
                    ? "Sem resultados — as fontes externas não indexaram estes títulos."
                    : "Enriquecimento: \(ok)/\(n) atualizados"
                      + (errs > 0 ? " (\(errs) erros — retentar depois)" : ".")
            }
        }
    }

    func setCover(_ editionId: Int64, imageData: Data) async {
        do {
            try await db?.setEditionCover(editionId, imageData: imageData)
            dataVersion += 1
            await load()
        } catch {
            alertTitle = "Capa"
            alertMessage = "Capa falhou: \(error.localizedDescription)"
        }
    }

    /// Versões de capa registradas na edição — seletor do sheet.
    func coverVersions(_ editionId: Int64) async -> [EditionCover] {
        (try? await db?.editionCovers(editionId)) ?? []
    }

    /// Escolhe uma versão registrada como a capa exibida.
    func selectCover(_ editionId: Int64, url: String) async {
        do {
            try await db?.selectEditionCover(editionId, url: url)
            dataVersion += 1
            await load()
        } catch {
            alertTitle = "Capa"
            alertMessage = "Não foi possível trocar a capa: "
                + error.localizedDescription
        }
    }

    /// Extrai a capa embutida do arquivo local vinculado (EPUB/PDF/CBZ)
    /// e registra como versão "Arquivo". Retorna se extraiu algo.
    @discardableResult
    func extractCover(_ editionId: Int64) async -> Bool {
        do {
            guard let url = try await db?.extractEditionCover(
                      editionId: editionId) else {
                alertTitle = "Capa"
                alertMessage = "Nenhum arquivo vinculado com capa extraível "
                    + "(EPUB, PDF ou CBZ)."
                return false
            }
            _ = url
            dataVersion += 1
            await load()
            return true
        } catch {
            alertTitle = "Capa"
            alertMessage = "Extração falhou: \(error.localizedDescription)"
            return false
        }
    }

    func updateEdition(_ id: Int64, publisher: String, pubDate: String,
                       isbn13: String, isbn10: String, pages: Int?,
                       place: String, language: String, kind: String) async {
        do {
            try await db?.updateEdition(
                id, publisher: publisher, pubDate: pubDate, isbn13: isbn13,
                isbn10: isbn10, pages: pages, place: place,
                language: language, kind: kind)
            dataVersion += 1
            await load()
        } catch {
            alertTitle = "Editar metadados"
            alertMessage = "Editar falhou: \(error.localizedDescription)"
        }
    }

    func addManualBook(title: String, authors: [String], publisher: String?,
                       isbn13: String?, pubDate: String?, kind: String,
                       format: String?) async {
        do {
            _ = try await db?.addManualBook(
                title: title, authors: authors, publisher: publisher,
                isbn13: isbn13, pubDate: pubDate, kind: kind, format: format)
            await load()
        } catch {
            alertTitle = "Adicionar livro"
            alertMessage = "Adicionar falhou: \(error.localizedDescription)"
        }
    }

    func updateWork(_ id: Int64, title: String, authors: [String]) async {
        do {
            try await db?.updateWork(id, title: title, authors: authors)
            await load()
        } catch {
            alertTitle = "Editar obra"
            alertMessage = "Editar falhou: \(error.localizedDescription)"
        }
    }

    func moveItem(_ itemId: Int64, toWork workId: Int64) async {
        do {
            try await db?.moveItemToWork(itemId, workId: workId)
            await load()
        } catch {
            alertTitle = "Mover item"
            alertMessage = "Mover falhou: \(error.localizedDescription)"
        }
    }

    /// Mescla N obras: sobrevive a de título alfabeticamente primeiro.
    func mergeWorks(_ ids: Set<Int64>) async {
        guard ids.count > 1 else { return }
        let target = works.filter { ids.contains($0.id) }
            .min { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
            .map(\.id) ?? ids.min()!
        do {
            for id in ids where id != target {
                try await db?.mergeWork(from: id, into: target)
            }
            await load()
        } catch {
            alertTitle = "Mesclar obras"
            alertMessage = "Mesclar falhou: \(error.localizedDescription)"
        }
    }

    func mergeWork(from: Int64, into: Int64) async {
        do { try await db?.mergeWork(from: from, into: into); await load() }
        catch {
            alertTitle = "Mesclar obras"
            alertMessage = "Merge falhou: \(error.localizedDescription)"
        }
    }

    func unlinkItem(_ itemId: Int64) async {
        do { try await db?.unlinkItem(itemId); await load() }
        catch {
            alertTitle = "Desvincular"
            alertMessage = "Desvincular falhou: \(error.localizedDescription)"
        }
    }

    func assignSeries(workId: Int64, name: String, volume: String?) async {
        do { try await db?.assignSeries(workId: workId, name: name, volume: volume); await load() }
        catch {
            alertTitle = "Falha na coleção"
            alertMessage = error.localizedDescription
        }
    }

    /// Séries da obra com volume — o form de série precisa do volume
    /// guardado, senão salvar apaga o que já existia.
    func workSeries(_ workId: Int64) async -> [(name: String, volume: String?)] {
        (try? await db?.workSeries(workId)) ?? []
    }
}
