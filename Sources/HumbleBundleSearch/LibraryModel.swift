import AppKit
import Foundation
import LibraryCore

enum SidebarSel: Hashable {
    /// Tela inicial: capas grandes + estrelas; clique abre a leitura.
    case home
    case all
    case works
    case stats
    case compare
    case search
    /// Baixar e organizar os arquivos dos livros (antes, janela propria)
    case books
    /// cupom, jogo, assinatura, previa, revista: listados com download,
    /// fora de toda contagem de livros
    case extras
    case purchase(Int64)
    /// Compra (pedido na loja) - aba COMPRAS; varios bundles na Fanatical
    case order(String)

    var key: String {
        switch self {
        case .extras: "extras"
        case .home: "home"
        case .all: "all"
        case .works: "works"
        case .stats: "stats"
        case .compare: "compare"
        case .search: "search"
        case .books: "books"
        case .purchase(let id): "p\(id)"
        case .order(let k): "o\(k)"
        }
    }

    /// Modo ficha de bundle — filtros de itens não se aplicam.
    var isPurchase: Bool {
        if case .purchase = self { return true }
        return false
    }
}

/// Pedido da barra de menus para a janela principal — quem executa e a
/// janela (ela tem as sheets, a selecao e os paineis). Cada observador
/// zera so os casos que atende.
enum UICommand: Equatable {
    case addBook, importFile, importFolder, exportCSV, resetColumns, back
    case readSelected, enrichSelected, deleteSelected, mergeSelected
    case focusSearch, advancedConditions
}

@Observable @MainActor
final class LibraryModel {
    var db: LibraryDatabase?
    var purchases: [PurchaseRow] = []
    var items: [ItemRow] = []
    var works: [WorkRow] = []
    var stats: LibraryStats?
    /// Estado da tela de Estatisticas no modelo, nao na view: o "Voltar"
    /// de um livro aberto de la recria a view e devolve lista aberta,
    /// "exibir mais" e rolagem como estavam.
    var statsUI = StatsUI()
    /// Pesquisa avancada: consulta gravada no banco (app_prefs) — sobrevive a
    /// fechar o app), livros carregados uma vez por abertura da tela.
    var searchQuery = SearchQuery() {
        didSet { persist("search.query", searchQuery) }
    }
    /// Pesquisas salvas com nome (nome → consulta), tambem no banco.
    var savedSearches: [String: SearchQuery] = [:] {
        didSet { persist("search.saved", savedSearches) }
    }
    /// Pesquisa direta (linha com operadores), combinada por E com a avancada.
    var directQuery = "" {
        didSet { persist("search.direct", directQuery) }
    }
    /// So grava depois de ler do banco — senao o valor padrao do inicio
    /// sobrescreveria o salvo antes de ser lido.
    private var prefsLoaded = false
    var searchBooks: [SearchBook] = []
    var searchOffset: CGFloat = 0
    /// Condicoes avancadas aplicadas a lista de livros (Filtrar), nil = sem.
    var listConditions: SearchQuery?
    /// Regex invalida etc. — mostrado no chip em vez de filtrar errado.
    var listConditionsError: String?
    /// Livros da lista (busca + filtros) ANTES das condicoes: o editor
    /// conta sobre eles, como a lista mostra — nao sobre a biblioteca toda.
    var listBeforeConditions: Set<Int64> = []
    let booksFolder = BooksFolderModel()
    /// Livro aberto no leitor da direita (no lugar da ficha); nil = ficha.
    var reading: ReaderTarget?
    /// Formatos do mesmo livro no disco — trocar PDF↔EPUB no leitor.
    var readingOthers: [ReaderTarget] = []
    var readerError: String?

    /// Abre o arquivo do formato pedido (ou o primeiro legivel no disco).
    /// Arquivo ausente: diz o porque em vez de nao fazer nada.
    func openReader(itemId: Int64, format: String?, title: String) async {
        guard let db else { return }
        readerError = nil
        let dls: [Download]
        do { dls = try await db.downloads(itemId: itemId) } catch {
            readerError = "Não foi possível ler os arquivos: \(error.localizedDescription)"
            Log.write("reader", "downloads de \(itemId): \(error)")
            return
        }
        let onDisk = dls.compactMap { d -> ReaderTarget? in
            guard let p = d.localPath, FileManager.default.fileExists(atPath: p) else { return nil }
            return ReaderTarget(itemId: itemId, path: p, format: d.format, title: title)
        }
        let order = ["pdf", "epub", "mobi", "azw3"]
        // chip "PDF" tambem abre o "pdf 2" (2o PDF do livro) se so ele estiver no disco
        let pick = onDisk.first { $0.format.lowercased() == format?.lowercased() }
            ?? format.flatMap { f in onDisk.first {
                LibraryDatabase.baseFormat($0.format.lowercased()) == f.lowercased() } }
            ?? (format == nil ? onDisk.min { (order.firstIndex(of: $0.format.lowercased()) ?? 99)
                                            < (order.firstIndex(of: $1.format.lowercased()) ?? 99) } : nil)
        guard let pick else {
            readerError = "\(format?.uppercased() ?? "Nenhum arquivo") deste livro não está no disco. "
                + "Baixe em Arquivo → Baixar livros (⌘⇧D)."
            return
        }
        readingOthers = onDisk
        reading = pick
    }

    func closeReader() { reading = nil; readingOthers = []; readerError = nil }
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
    /// Enrich global em processo separado (--enrich): sobrevive ao app
    /// fechar, commita por item e morre de verdade no Cancelar (SIGKILL
    /// se o SIGTERM nao bastar). O monitor so le o status file do filho.
    var enrichChildRunning = false
    private var enrichMonitor: Task<Void, Never>?
    /// Cancelar clicado — o fim do monitor distingue "matado" de "acabou".
    private var enrichUserCancelled = false
    /// Enrich em andamento em qualquer forma — isBusy sobe DEPOIS do
    /// guard num caminho e deixava uma janela com o retry clicavel.
    var enrichBusy: Bool {
        enrichRunning || enrichTask != nil || enrichChildRunning
    }
    /// Relatorio/Comparar rodando — "Buscando pagina…" so pode aparecer
    /// com isto true; isBusy generico exibia o texto durante enrich,
    /// import e sync que nao tinham pagina nenhuma.
    var reportRunning = false
    /// copia do dia em andamento (restaurar espera por ela)
    private var dailyBackupTask: Task<Void, Never>?
    /// restoreBackup do comeco ao fim: import, sync, download e Completar
    /// dados gravariam no banco no meio da restauracao.
    private(set) var restoring = false
    /// true = recusado (alerta ja exibido).
    func refuseIfRestoring(_ title: String) -> Bool {
        guard restoring else { return false }
        alertTitle = title
        alertMessage = "Espere a restauração terminar."
        return true
    }
    private func withBusy<R>(_ op: String,
                             _ work: () async -> R) async -> R {
        let labels: [String: String] = [
            "import": "Importando…", "sync": "Sincronizando…",
            "link": "Vinculando arquivos…", "report": "Gerando relatório…",
            "enrich": "Completando dados…", "restore": "Restaurando cópia…",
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
    /// Estrelas: nil = qualquer; 0 = sem avaliacao; n = n ou mais.
    var ratingFilter: Int?
    /// Ordenações persistidas entre sessões — escolher "por autor" não
    /// voltava pra "título" a cada relaunch.
    /// Lidas do banco em loadPrefs (antes dele, o padrao).
    var sortMode: LibraryDatabase.ItemSort = .title {
        didSet { PrefStore.shared.set("itemSort", sortMode.rawValue) }
    }
    /// Ordem das capas na Home (Ajustes → Home), separada da ordem da lista.
    var homeSort: LibraryDatabase.ItemSort = .title {
        didSet { PrefStore.shared.set("homeSort", homeSort.rawValue) }
    }
    /// Demais opcoes da Home (Ajustes → Home). Um valor so: o que mudar
    /// nos Ajustes ou na propria Home aparece nos dois lugares.
    var homeReversed = false { didSet { PrefStore.shared.set("homeReversed", homeReversed) } }
    /// nil = todas; 0 = so sem avaliacao; n = n estrelas ou mais.
    var homeMinRating: Int? { didSet { PrefStore.shared.set("homeMinRating", homeMinRating ?? -1) } }
    /// nil = todas as lojas.
    var homeStore: String? { didSet { PrefStore.shared.set("homeStore", homeStore ?? "") } }
    /// So livros que abrem no leitor (PDF ou EPUB).
    var homeReadableOnly = false { didSet { PrefStore.shared.set("homeReadableOnly", homeReadableOnly) } }
    /// Cada copia (mesmo livro em bundles diferentes) em vez de uma capa por titulo.
    var homeAllCopies = false { didSet { PrefStore.shared.set("homeAllCopies", homeAllCopies) } }
    var homeGroup: HomeGroup = .none { didSet { PrefStore.shared.set("homeGroup", homeGroup.rawValue) } }

    /// Volta a Home ao padrao (inclui o tamanho das capas).
    func resetHome() {
        homeSort = .title; homeReversed = false; homeMinRating = nil; homeStore = nil
        homeReadableOnly = false; homeAllCopies = false; homeGroup = .none
        PrefStore.shared.set("homeZoom", 1.0)
    }
    /// Aba aberta nos Ajustes — o botao direito na Home abre direto na dela.
    var settingsTab = "geral"
    /// Ordenação da lista de bundles na sidebar (nome/data de compra).
    var purchaseSort: LibraryDatabase.PurchaseSort = .recent {
        didSet { PrefStore.shared.set("purchaseSort", purchaseSort.rawValue) }
    }
    /// Ordem invertida (mais antigo primeiro / Z→A).
    var purchaseReversed = false {
        didSet { PrefStore.shared.set("purchaseReversed", purchaseReversed) }
    }
    /// Lojas de Z a A (agrupado por loja)
    var purchaseStoresReversed = false {
        didSet { PrefStore.shared.set("purchaseStoresReversed", purchaseStoresReversed) }
    }
    var pendingOnly = false
    /// ordem com que `purchases` foi lida (recarrega so se mudar)
    private var purchasesSortedBy: String?
    private var purchaseOrderKey: String { "\(purchaseSort.rawValue)|\(purchaseReversed)|\(purchaseStoresReversed)" }
    var dupOnly = false
    var selection: SidebarSel = .home
    var uiCommand: UICommand?
    /// Itens/obras selecionados na janela — a barra de menus habilita
    /// "Ler", "Apagar", "Mesclar" por aqui.
    /// A selecao sobrevive a troca de tela (⌘3 → Estatisticas); apagar ou
    /// juntar so vale com a lista dela na tela, senao ⌘⌫ apagava um livro
    /// que o usuario nem via (revisao codex, 14/10).
    var showsItemList: Bool {
        switch selection {
        case .all, .extras, .purchase, .order: true
        default: false
        }
    }
    /// ⌘F "procurar na página": marca o termo no texto da tela (FindBar).
    /// Independente da busca da biblioteca (⇧⌘F).
    var findVisible = false
    var findQuery = ""
    var findFocusTick = 0
    func openFind() { findVisible = true; findFocusTick += 1 }
    func closeFind() { findVisible = false; findQuery = "" }
    var selectedItemCount = 0
    var selectedWorkCount = 0

    var pendingCount = 0
    /// Sem chave do Google Books o enriquecimento nao tem fonte de sinopse.
    /// Atualizado junto com a contagem de pendentes (nao a cada redesenho:
    /// ler o Keychain na view e caro).
    var googleKeyMissing = false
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
        "\(listConditions.map { String(describing: $0) } ?? "")|\(selection.key)|\(searchText)|\(fuzzyMode)|\(formatFilter ?? "")|\(publisherFilter ?? "")|\(yearFilter ?? "")|\(pubYearFilter ?? "")|\(authorFilter ?? "")|\(storeFilter ?? "")|\(ratingFilter.map(String.init) ?? "")|\(pendingOnly)|\(dupOnly)|\(sortMode.rawValue)|\(homeSort.rawValue)|\(homeReversed)|\(homeMinRating ?? -1)|\(homeStore ?? "")|\(homeReadableOnly)|\(purchaseOrderKey)"
    }

    var selectedPurchaseId: Int64? {
        if case .purchase(let id) = selection { id } else { nil }
    }

    /// Compras (pedidos) na ordem dos bundles - aba COMPRAS.
    /// Por nome: ordena pelo titulo exibido (pedido multi-bundle vira
    /// "Pedido de AAAA-MM-DD"), nao pelo 1o p.title cru do group.
    var orders: [OrderRow] {
        let grouped = OrderRow.group(purchases)
        guard purchaseSort == .title else { return grouped }
        return grouped.sorted {
            let cmp = $0.title.localizedStandardCompare($1.title)
            return purchaseReversed ? cmp == .orderedDescending : cmp == .orderedAscending
        }
    }

    /// Onde o usuario estava antes de um salto programatico (Ver obra,
    /// outra copia, barra de stats, Comparar) — o "Voltar" restaura
    /// secao, filtros e selecao. Sem isso o salto era sem volta.
    struct NavSnap {
        var selection: SidebarSel
        var items: Set<Int64>, works: Set<Int64>
        var search: String, fuzzy: Bool
        var format, publisher, year, pubYear, author, store: String?
        var pendingOnly: Bool, dupOnly: Bool
        var conditions: SearchQuery?
        var rating: Int?
    }
    var backStack: [NavSnap] = []

    func snapshot(items: Set<Int64>, works: Set<Int64>) -> NavSnap {
        NavSnap(selection: selection, items: items, works: works,
                search: searchText, fuzzy: fuzzyMode,
                format: formatFilter, publisher: publisherFilter,
                year: yearFilter, pubYear: pubYearFilter,
                author: authorFilter, store: storeFilter,
                pendingOnly: pendingOnly, dupOnly: dupOnly,
                conditions: listConditions, rating: ratingFilter)
    }

    /// Empilha o estado atual (teto de 30 — historico infinito nao ajuda).
    func pushBack(items: Set<Int64>, works: Set<Int64>) {
        backStack.append(snapshot(items: items, works: works))
        if backStack.count > 30 { backStack.removeFirst() }
    }

    /// Vai para Baixar livros (secao embutida) com "Voltar" para onde estava.
    func showBooks(items: Set<Int64> = [], works: Set<Int64> = []) {
        guard selection != .books else { return }
        pushBack(items: items, works: works)
        selection = .books
    }

    /// Leitura do banco pra tela. Falha nao vira "vazio" calado (detalhe
    /// sem arquivos, lista sem bundles): vai pro log e avisa — uma vez por
    /// tipo de leitura, pra nao empilhar alertas.
    func read<T>(_ what: String, _ f: () async throws -> T?) async -> T? {
        do { return try await f() } catch {
            Log.write("ui", "ler \(what) falhou: \(error)")
            if !reportedReads.contains(what) {
                reportedReads.insert(what)
                alertTitle = "Erro ao ler a biblioteca"
                alertMessage = "Não foi possível ler \(what): \(error.localizedDescription)"
            }
            return nil
        }
    }
    private var reportedReads = Set<String>()

    /// Opcoes do app no banco. Chaves que ainda estao no UserDefaults (versao
    /// anterior) entram no banco e saem de la, uma vez.
    static let prefKeys = ["search.query", "search.saved", "books.download", "books.organize"]

    func loadPrefs(_ db: LibraryDatabase) async {
        var old: [String: Data] = [:]
        for k in Self.prefKeys { if let d = UserDefaults.standard.data(forKey: k) { old[k] = d } }
        // PrefStore ja carregado pelo SharedDatabase.attach
        sortMode = PrefStore.shared.get("itemSort", as: String.self)
            .flatMap(LibraryDatabase.ItemSort.init) ?? .title
        homeSort = PrefStore.shared.get("homeSort", as: String.self)
            .flatMap(LibraryDatabase.ItemSort.init) ?? .title
        homeReversed = PrefStore.shared.get("homeReversed", as: Bool.self) ?? false
        homeMinRating = PrefStore.shared.get("homeMinRating", as: Int.self).flatMap { $0 < 0 ? nil : $0 }
        homeStore = PrefStore.shared.get("homeStore", as: String.self).flatMap { $0.isEmpty ? nil : $0 }
        homeReadableOnly = PrefStore.shared.get("homeReadableOnly", as: Bool.self) ?? false
        homeAllCopies = PrefStore.shared.get("homeAllCopies", as: Bool.self) ?? false
        homeGroup = PrefStore.shared.get("homeGroup", as: String.self).flatMap(HomeGroup.init) ?? .none
        purchaseSort = PrefStore.shared.get("purchaseSort", as: String.self)
            .flatMap(LibraryDatabase.PurchaseSort.init) ?? .store
        purchaseReversed = PrefStore.shared.get("purchaseReversed", as: Bool.self) ?? false
        purchaseStoresReversed = PrefStore.shared.get("purchaseStoresReversed", as: Bool.self) ?? false
        do {
            if !old.isEmpty {
                try await db.adoptPrefs(old)
                for k in old.keys { UserDefaults.standard.removeObject(forKey: k) }
                Log.write("ui", "opcoes movidas do UserDefaults pro banco: \(old.keys.sorted())")
            }
        } catch {
            Log.write("ui", "adotar opcoes antigas falhou: \(error)")
        }
        // cada opcao por si: uma ilegivel nao deixa as outras no padrao (e
        // o proximo salvamento gravaria o padrao por cima das boas)
        var bad: [String] = []
        func read<T: Decodable & Sendable>(_ key: String, _ t: T.Type, _ fallback: T) async -> T {
            do { return try await db.pref(key, as: t) ?? fallback } catch {
                bad.append(key)
                // o valor ilegivel fica guardado em <chave>.ilegivel antes
                // de poder ser sobrescrito
                do { try await db.quarantinePref(key) } catch {
                    Log.write("ui", "guardar opcao ilegivel \(key) falhou: \(error)")
                }
                Log.write("ui", "opcao \(key) ilegivel: \(error)")
                return fallback
            }
        }
        searchQuery = await read("search.query", SearchQuery.self, SearchQuery())
        // so linhas vazias (sobras de teste/edicao): volta ao modelo inicial
        // em vez de guardar e reabrir A, B, C em branco para sempre
        if searchQuery.root.ruleCount == 0 { searchQuery = SearchQuery() }
        savedSearches = await read("search.saved", [String: SearchQuery].self, [:])
        directQuery = await read("search.direct", String.self, "")
        booksFolder.settings = await read("books.download", DownloadSettings.self, DownloadSettings())
        booksFolder.options = await read("books.organize", OrganizeOptions.self, OrganizeOptions())
        if !bad.isEmpty {
            alertMessage = "Não foi possível ler as opções salvas (\(bad.joined(separator: ", "))). "
                + "Elas voltaram ao padrão; o valor antigo ficou guardado no banco como <opção>.ilegivel."
        }
        prefsLoaded = true
        booksFolder.attach(db)
    }

    /// Grava uma opcao no banco em segundo plano; falha aparece, nao some.
    func persist<T: Encodable & Sendable>(_ key: String, _ value: T) {
        guard prefsLoaded, let db else { return }
        Task {
            do { try await db.setPref(key, value) } catch {
                Log.write("ui", "opcao \(key) nao gravada: \(error)")
                alertMessage = "Não foi possível gravar a opção (\(key)): \(error.localizedDescription)"
            }
        }
    }

    /// Filtra a lista pelas condicoes avancadas (mesma regra da Pesquisa).
    /// Condicao invalida nao filtra: o erro aparece no chip.
    func applyConditions(_ rows: [ItemRow]) async throws -> [ItemRow] {
        listConditionsError = nil
        listBeforeConditions = Set(rows.map(\.id))
        guard let q = listConditions else { return rows }
        let books = try await db?.searchBooks() ?? []
        do {
            let ok = Set(try AdvancedSearch.filter(books, q).map(\.id))
            return rows.filter { ok.contains($0.id) }
        } catch {
            listConditionsError = error.localizedDescription
            return rows
        }
    }

    /// Livros (COM extras) para as contagens do editor de condicoes da
    /// lista: na secao Extras a lista so tem extras e a base da Pesquisa
    /// (sem extras) zerava todas as contagens.
    var listSearchBooks: [SearchBook] = []

    func loadListSearchBooks() async {
        do {
            listSearchBooks = try await db?.searchBooks() ?? []
        } catch {
            Log.write("ui", "condicoes: leitura falhou: \(error)")
        }
    }

    /// Livros da pesquisa — relidos a cada abertura da tela (enriquecimento
    /// pode ter mudado autor/editora desde a ultima vez).
    func loadSearchBooks() async {
        do {
            searchBooks = try await db?.searchBooks(includeExtras: false) ?? []
        } catch {
            Log.write("ui", "pesquisa: leitura falhou: \(error)")
            alertMessage = "Não foi possível ler a biblioteca para a pesquisa: \(error.localizedDescription)"
        }
    }

    /// Abre/fecha a lista de uma lacuna da saude, ou cresce ate `limit`.
    func showHealth(_ gap: HealthGap?, limit: Int = StatsUI.page) {
        statsUI.openGap = gap
        statsUI.gapShown = limit
        guard let gap else { statsUI.gapBooks = []; return }
        Task {
            do {
                let books = try await db?.healthBooks(gap, limit: limit) ?? []
                // clique rapido em outra lacuna: resposta velha nao entra
                if statsUI.openGap == gap { statsUI.gapBooks = books }
            } catch {
                Log.write("ui", "lista da saude (\(gap.rawValue)) falhou: \(error)")
            }
        }
    }

    /// Restaura secao + filtros; devolve a selecao pra view reaplicar.
    func popBack() -> NavSnap? {
        guard let s = backStack.popLast() else { return nil }
        selection = s.selection
        searchText = s.search; fuzzyMode = s.fuzzy
        formatFilter = s.format; publisherFilter = s.publisher
        yearFilter = s.year; pubYearFilter = s.pubYear
        authorFilter = s.author; storeFilter = s.store
        pendingOnly = s.pendingOnly; dupOnly = s.dupOnly
        listConditions = s.conditions
        ratingFilter = s.rating
        return s
    }

    /// Nome legivel da secao — rotulo do botao "Voltar para …".
    func sectionName(_ sel: SidebarSel) -> String {
        switch sel {
        case .home: "Home"
        case .all: "Todos os livros"
        case .works: "Livros (Obras)"
        case .stats: "Estatísticas"
        case .compare: "Comparar bundle"
        case .search: "Pesquisa"
        case .books: "Baixar livros"
        case .extras: "Extras"
        case .purchase(let id):
            purchases.first { $0.id == id }?.title ?? "bundle"
        case .order(let k):
            orders.first { $0.id == k }?.title ?? "compra"
        }
    }

    /// Todas as copias (todo tipo), mais recente primeiro.
    func backups() -> [BackupFile] {
        guard let path = db?.path else { return [] }
        refreshBackupUsage()
        return Backups.list(in: LibraryDatabase.backupDir(for: path))
    }

    /// Ocupacao das copias para o rodape da barra lateral.
    var backupUsage: (total: Int64, limit: Int64, overLimit: Bool) = (0, 0, false)

    func refreshBackupUsage() {
        guard let path = db?.path else { return }
        backupUsage = Backups.usage(in: LibraryDatabase.backupDir(for: path))
    }

    /// Depois da copia do dia: se nem apagando o permitido coube no limite,
    /// avisa uma vez por dia (o rodape segue mostrando).
    func warnIfBackupsOverLimit() {
        refreshBackupUsage()
        let today = Date().formatted(.iso8601.year().month().day())
        // outro alerta na tela: nao sobrescreve; tenta de novo na proxima abertura
        guard backupUsage.overLimit, alertMessage == nil,
              PrefStore.shared.get(BackupPrefs.lastOverWarnDayKey, as: String.self) != today else { return }
        PrefStore.shared.set(BackupPrefs.lastOverWarnDayKey, today)
        let size = { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }
        alertTitle = "Backups acima do limite"
        alertMessage = "As cópias ocupam \(size(backupUsage.total)), acima do limite de \(size(backupUsage.limit)). "
            + "Nada mais foi apagado para não perder a última cópia completa. "
            + "Apague backups em Ajustes → Backups ou aumente o limite."
    }

    /// O limite apagou copias (aqui ou no agente das 09:00): avisa uma vez.
    /// Le do banco, nao do PrefStore: o agente grava de outro processo.
    func warnIfLimitRemoved(_ db: LibraryDatabase) async {
        // outro alerta na tela: a chave fica para a proxima abertura
        guard alertMessage == nil,
              let msg = try? await db.pref(BackupPrefs.lastLimitRemovedKey, as: String.self),
              alertMessage == nil else { return }
        alertTitle = "Backups antigos apagados pelo limite"
        alertMessage = "O limite de \(BackupPrefs.maxGB) GB apagou \(msg). Detalhes no Registro de atividade. "
            + "Para guardar mais, aumente o limite em Ajustes → Backups."
        try? await db.setPref(BackupPrefs.lastLimitRemovedKey, nil as String?)
    }

    /// Apaga uma copia; erro vira alerta (nao some calado).
    func deleteBackup(_ b: BackupFile) {
        guard let path = db?.path else { return }
        do { try Backups.delete(b.url, in: LibraryDatabase.backupDir(for: path)) } catch {
            alertTitle = "Cópia não apagada"
            alertMessage = error.localizedDescription
        }
    }

    /// Volta a biblioteca a uma copia diaria. Antes de restaurar, guarda
    /// o estado atual como copia "antes-de-restaurar" — desfazer o desfazer.
    func restoreBackup(_ url: URL) async {
        guard let db, let path = db.path else { return }
        // import/sync/vinculacao/download entre awaits gravariam ids do
        // banco de antes no banco restaurado
        guard !isBusy, !enrichBusy, !booksFolder.running, !isbnAuditRunning else {
            alertTitle = "Restauração adiada"
            alertMessage = "Uma importação, sincronização, busca de dados, conferência de ISBN ou download está em andamento. Espere terminar e restaure de novo."
            return
        }
        // enriquecimento rodando gravaria por cima da copia restaurada (e o
        // guarda dele mediria a restauracao como dano): segura o lock dele
        guard let lockFd = EnrichJob.acquireLock() else {
            alertTitle = "Restauração adiada"
            alertMessage = "Uma busca de dados está em andamento. Cancele ou espere terminar e restaure de novo."
            return
        }
        defer { close(lockFd) }
        restoring = true
        booksFolder.refuseStart = true
        defer { restoring = false; booksFolder.refuseStart = false }
        // a copia do dia le o banco por conexao propria: no meio da
        // restauracao gravaria uma completa sem capas
        // aviso que ja estava na tela (ex.: backups apagados pelo limite)
        // nao some com o "Cópia restaurada"
        await withBusy("restore") {
            await dailyBackupTask?.value
            // depois da espera: a copia do dia pode ter avisado no meio dela
            let earlier = alertMessage.map { (alertTitle, $0) }
            var undoMade: URL?
            do {
                // uma por restauracao (nome unico): restaurar A e depois B nao
                // apaga o estado ORIGINAL de antes de A
                let stamp = Date().formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false)
                    .dateTimeSeparator(.standard).timeSeparator(.omitted))
                let undo = LibraryDatabase.backupDir(for: path)
                    .appendingPathComponent("antes-de-restaurar-\(stamp).sqlite")
                try await db.snapshot(to: undo)
                undoMade = undo
                // diaria leve nao tem capas: o estado atual (undo) e a completa
                // mais recente da pasta repoem cover_blobs depois do restore;
                // os antes-de-restaurar antigos (mais novo primeiro) tem as capas
                // de antes de uma restauracao anterior (completa A, depois leve B)
                let olderUndos = Backups.list(in: undo.deletingLastPathComponent())
                    .map(\.url).filter {
                        $0.lastPathComponent.hasPrefix("antes-de-restaurar") && $0.lastPathComponent != undo.lastPathComponent
                    }
                try await db.restore(from: url, coversFrom: [undo] + olderUndos)
                Log.write("backup", "restaurado de \(url.lastPathComponent)")
                // opcoes tambem voltaram: recarrega o cache e o que o model guarda
                SharedDatabase.attach(db)
                alertMessage = nil
                await loadPrefs(db)
                await load()
                let extra = alertMessage
                alertTitle = "Cópia restaurada"
                alertMessage = "Biblioteca voltou a \(url.lastPathComponent). "
                    + "O estado anterior ficou em \(undo.lastPathComponent) (aparece na lista de cópias)."
                    + (extra.map { "\n\n" + $0 } ?? "")
                    + (earlier.map { "\n\n" + $0.1 } ?? "")
            } catch {
                var msg = error.localizedDescription
                Log.write("backup", "restaurar \(url.lastPathComponent) falhou: \(error)"
                    + (undoMade.map { "; estado anterior em \($0.lastPathComponent)" } ?? ""))
                // falha DEPOIS de sobrescrever (migracao, disco ocupado) deixava a
                // biblioteca pela metade (copia leve sem capas): volta ao estado
                // de antes, que esta inteiro em undo
                if let undoMade {
                    do {
                        try await db.restore(from: undoMade, keepCurrentPolicy: false)
                        msg += " A biblioteca voltou ao estado de antes."
                    } catch {
                        msg += " Não deu para voltar sozinho: restaure \(undoMade.lastPathComponent) em Ajustes → Backups."
                        Log.write("backup", "voltar de \(undoMade.lastPathComponent) falhou: \(error)")
                    }
                    SharedDatabase.attach(db)
                    alertMessage = nil
                    await loadPrefs(db)
                    await load()
                    let extra = alertMessage
                    alertTitle = "Falha ao restaurar"
                    alertMessage = msg + (extra.map { "\n\n" + $0 } ?? "")
                        + (earlier.map { "\n\n" + $0.1 } ?? "")
                } else {
                    alertTitle = "Falha ao restaurar"
                    alertMessage = msg
                }
            }
        }
    }

    /// Navegacao programatica (Ver obra, Abrir minha copia, outras copias)
    /// limpa filtros — senao o alvo pode nao estar na lista filtrada e o
    /// detalhe abre em placeholder vazio.
    func clearFilters() {
        searchText = ""; fuzzyMode = false
        formatFilter = nil; publisherFilter = nil; yearFilter = nil
        pubYearFilter = nil; authorFilter = nil
        storeFilter = nil; pendingOnly = false; dupOnly = false
        listConditions = nil; ratingFilter = nil
    }

    /// Clique nas estrelas: grava no banco (todas as copias da obra) e
    /// atualiza as listas na hora, sem recarregar (a rolagem nao pula).
    /// Com ordem/filtro por estrelas a lista precisa recarregar.
    func setRating(itemId: Int64, _ rating: Int?) async {
        guard let db else { return }
        do { try await db.setRating(itemId: itemId, rating) } catch {
            alertTitle = "Avaliação não gravada"
            alertMessage = error.localizedDescription
            return
        }
        await refreshAfterRating()
    }

    func setRating(workId: Int64, _ rating: Int?) async {
        guard let db else { return }
        do { try await db.setRating(workId: workId, rating) } catch {
            alertTitle = "Avaliação não gravada"
            alertMessage = error.localizedDescription
            return
        }
        await refreshAfterRating()
    }

    /// As copias irmas mudam junto: rele as linhas do banco e troca so a
    /// nota de cada uma (mesma ordem, mesma selecao).
    private func refreshAfterRating() async {
        let activeSort = selection == .home ? homeSort : sortMode
        let homeFiltered = selection == .home && homeMinRating != nil
        if activeSort == .rating || ratingFilter != nil || homeFiltered {
            await reloadItems(debounced: false)
            return
        }
        guard let db else { return }
        if let fresh = try? await db.itemRows(scope: .all) {
            let byId = Dictionary(uniqueKeysWithValues: fresh.map { ($0.id, $0.rating) })
            for i in items.indices { items[i].rating = byId[items[i].id] ?? nil }
        }
        if let fresh = try? await db.workRows() {
            let byId = Dictionary(uniqueKeysWithValues: fresh.map { ($0.id, $0.rating) })
            for i in works.indices { works[i].rating = byId[works[i].id] ?? nil }
        }
    }

    /// Status de sync/pendência sem reload pesado — o AGENTE diário
    /// escreve no banco por fora; com o app aberto, lastSync/syncRuns/
    /// pendingCount ficavam velhos até alguém mexer num filtro.
    func refreshSyncStatus() async {
        syncRuns = await read("histórico de sync") { try await db?.syncRuns() } ?? syncRuns
        if let s = await read("último sync", { try await db?.lastSync() }) { lastSync = s.finishedAt }
        pendingCount = await read("pendentes") { try await db?.pendingCount() } ?? pendingCount
        // fora da thread principal: build com assinatura nova faz o macOS
        // pedir o Keychain e, aqui, o pedido congelava a janela inteira
        // (biblioteca vazia ate clicar em Permitir — 15/10)
        googleKeyMissing = await Task.detached(priority: .utility) { GoogleBooks.apiKey == nil }.value
    }

    func load() async {
        if db == nil {
            // HBS_DB: abre uma COPIA (smoke/ensaio) — a GUI nunca toca o
            // banco real nesses modos
            let env = ProcessInfo.processInfo.environment["HBS_DB"]
            // falha ao abrir NAO pode virar biblioteca vazia calada — o
            // usuario acharia que perdeu tudo. Diz o que houve e onde estao
            // as copias; nada e alterado.
            let opened: LibraryDatabase
            let path: String
            do {
                path = try env ?? LibraryDatabase.defaultURL().path
                opened = try LibraryDatabase(path: path)
            } catch {
                Log.write("ui", "abrir a biblioteca falhou: \(error)")
                alertTitle = "Não foi possível abrir a biblioteca"
                alertMessage = "\(error.localizedDescription)\n\nNada foi alterado. "
                    + "As cópias de segurança ficam em Application Support/"
                    + "HumbleBundleSearch/backups (Ajustes → Backups)."
                return
            }
            self.db = opened
            // capas, respostas das fontes, bloqueios e jobs moram neste banco
            SharedDatabase.attach(opened)
            await loadPrefs(opened)
            // copia do dia (7 guardadas) — em segundo plano, nao trava a UI
            let dir = LibraryDatabase.backupDir(for: path)
            dailyBackupTask = Task.detached { [weak self] in
                let made: URL?
                do { made = try opened.dailyBackup(dir: dir) }
                catch {
                    Log.write("backup", "copia diaria falhou: \(error)")
                    await self?.warnIfLimitRemoved(opened)
                    return
                }
                // sempre: o que o agente apagou tambem precisa de aviso
                await self?.warnIfLimitRemoved(opened)
                // so com copia nova o limite rodou; sem ela o aviso diria
                // "nada mais foi apagado" sem ter tentado (o rodape segue)
                if made != nil { await self?.warnIfBackupsOverLimit() }
                // depois da copia do dia: capas de arquivo das regras antigas
                // (uma vez por versao da regra, sem rede, sem pedir nada)
                do {
                    if let n = try await opened.repairBookCoversIfNeeded(backupDir: dir), n > 0 {
                        await MainActor.run { self?.dataVersion += 1 }
                        await self?.load()
                    }
                } catch { Log.write("covers", "conserto automatico falhou: \(error)") }
            }
        }
        guard let db else { return }
        // leitura que falha mostra o erro (uma vez), nao uma lista vazia
        var failures: [String] = []
        func read<T>(_ what: String, _ fallback: T, _ f: () async throws -> T) async -> T {
            do { return try await f() } catch {
                Log.write("ui", "ler \(what) falhou: \(error)")
                failures.append("\(what): \(error.localizedDescription)")
                return fallback
            }
        }
        purchases = await read("compras", purchases) {
            try await db.purchaseRows(sort: purchaseSort, reversed: purchaseReversed,
                                    storesReversed: purchaseStoresReversed)
        }
        purchasesSortedBy = purchaseOrderKey
        works = await read("obras", works) { try await db.workRows() }
        formats = await read("formatos", formats) { try await db.distinctFormats() }
        publishers = await read("editoras", publishers) { try await db.distinctPublishers() }
        years = await read("anos", years) { try await db.distinctYears() }
        pubYears = await read("anos de publicação", pubYears) { try await db.distinctPubYears() }
        stores = await read("lojas", stores) { try await db.distinctStores() }
        stats = await read("estatísticas", stats) { try await db.stats() }
        // sem debounce: load() também roda no fim de task cancelada
        // (enrich cancelado) — dormir aqui abortava o refresh todo
        await reloadItems(debounced: false)
        syncRuns = await read("histórico de sync", syncRuns) { try await db.syncRuns() }
        if let s = await read("último sync", nil, { try await db.lastSync() }) {
            lastSync = s.finishedAt
        }
        refreshBackupUsage()
        if !failures.isEmpty {
            alertTitle = "Parte da biblioteca não pôde ser lida"
            alertMessage = failures.joined(separator: "\n")
                + "\n\nOs dados continuam no banco; detalhes no log."
        }
        // enrich em processo separado sobreviveu ao relaunch — adota
        // banner + Cancelar do job que outra sessao deixou rodando
        if enrichMonitor == nil, let st = EnrichJob.read(),
           EnrichJob.alive(st.pid) {
            startEnrichMonitor()
        }
        dataVersion += 1
    }

    func reloadItems(debounced: Bool = true) async {
        do {
            // debounce de verdade: task cancelada (filtro mudou de novo)
            // morre AQUI no sleep — com try? cada tecla dispararia reload
            if debounced { try await Task.sleep(for: .milliseconds(150)) }
            pendingCount = (try await db?.pendingCount()) ?? 0
            // bundles nao dependem de busca/filtro: so quando a ordem deles muda
            // (antes: a cada tecla na busca)
            if purchaseOrderKey != purchasesSortedBy {
                purchases = await read("bundles") {
                    try await db?.purchaseRows(sort: purchaseSort, reversed: purchaseReversed,
                                    storesReversed: purchaseStoresReversed)
                } ?? purchases
                purchasesSortedBy = purchaseOrderKey
            }
            switch selection {
            case .works:
                var rows = (try await db?.workRows(
                    search: searchText, format: formatFilter,
                    publisher: publisherFilter, year: yearFilter,
                    pubYear: pubYearFilter, author: authorFilter,
                    store: storeFilter, minRating: ratingFilter, sort: sortMode)) ?? []
                if dupOnly { rows.removeAll { $0.copies < 2 } }
                works = rows
            case .stats:
                stats = try await db?.stats()
            case .compare, .search, .books:
                break
            case .purchase:
                // bundle selecionado mostra a lista INTEIRA do bundle —
                // busca/filtros da sessão anterior escondiam livros e o
                // detalhe caía num fallback duplicado
                items = (try await db?.itemRows(
                    purchaseId: selectedPurchaseId, sort: sortMode)) ?? []
            case .home:
                // a biblioteca inteira, sem filtros (a Home nao mostra a
                // barra de filtros — filtro escondido sumiria com livros)
                var rows = (try await db?.itemRows(store: homeStore, minRating: homeMinRating,
                                                   scope: .library, sort: homeSort)) ?? []
                if homeReadableOnly {
                    rows = rows.filter { formatList($0.formats).contains { ["pdf", "epub"].contains($0) } }
                }
                if homeReversed { rows.reverse() }
                items = rows
            case .all, .extras, .order:
                let fuzzy = fuzzyMode && !searchText.isEmpty
                let loadedFor = selection
                var rows: [ItemRow] = []
                if case .order(let key) = selection {
                    // livros de todos os bundles do pedido, na ordem da lista
                    for pid in orders.first(where: { $0.id == key })?.purchaseIds ?? [] {
                        rows += (try await db?.itemRows(
                            purchaseId: pid,
                            search: fuzzy ? "" : searchText, format: formatFilter,
                            publisher: publisherFilter, year: yearFilter,
                            pubYear: pubYearFilter, author: authorFilter,
                            store: storeFilter, pendingOnly: pendingOnly,
                            minRating: ratingFilter, sort: sortMode)) ?? []
                        if Task.isCancelled { return }
                    }
                } else {
                    rows = try await db?.itemRows(
                        purchaseId: selection == .all ? selectedPurchaseId : nil,
                        search: fuzzy ? "" : searchText, format: formatFilter,
                        publisher: publisherFilter, year: yearFilter,
                        pubYear: pubYearFilter, author: authorFilter,
                        store: storeFilter, pendingOnly: pendingOnly,
                        minRating: ratingFilter,
                        scope: selection == .extras ? .extras : .library,
                        sort: sortMode) ?? []
                }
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
                rows = try await applyConditions(rows)
                // outra secao/pedido escolhido no meio da carga: nao publica
                // os livros desta sob a nova selecao
                guard selection == loadedFor else { return }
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
        await importFiles([url])
    }

    /// Varios arquivos soltos juntos: um resumo so — um alerta por arquivo
    /// fazia o sucesso do ultimo apagar a falha dos anteriores.
    func importFiles(_ urls: [URL]) async {
        guard let db, !urls.isEmpty, !refuseIfRestoring("Importação") else { return }
        await withBusy("import") {
            var lines: [String] = []
            var failed = 0
            var imported = 0
            for url in urls {
                let prefix = urls.count > 1 ? "\(url.lastPathComponent): " : ""
                do {
                    let data = try Data(contentsOf: url)
                    let r = url.pathExtension.lowercased() == "csv"
                        ? try await db.importCSV(data, source: url.lastPathComponent)
                        : try await db.importHumbleExport(data)
                    imported += 1
                    lines.append(prefix
                        + "\(r.ordersSeen) compras, \(r.itemsUpserted) itens, \(r.downloadsUpserted) arquivos"
                        + (r.ordersFailed > 0
                           ? " — \(r.ordersFailed) orders ignoradas (payload inválido)"
                           : ""))
                } catch {
                    failed += 1
                    lines.append(urls.count > 1
                        ? prefix + "falhou: \(error.localizedDescription)"
                        : error.localizedDescription)
                }
            }
            // load() pode avisar de leitura parcial: anexa, nao apaga
            let earlier = alertMessage
            alertMessage = nil
            if imported > 0 { await load() }
            let loadWarning = alertMessage
            alertTitle = failed > 0 ? "Falha na importação" : "Importação"
            alertMessage = lines.joined(separator: "\n")
                + (loadWarning.map { "\n\n" + $0 } ?? "")
                + (earlier.map { "\n\n" + $0 } ?? "")
        }
    }

    /// Biblioteca do Kobo/Kindle/Apple Books lida do app local (ou de um
    /// arquivo escolhido). Leitura fora da main: copia e le o banco.
    func importPlatform(_ p: EbookPlatform, from url: URL? = nil) async {
        guard let db, !refuseIfRestoring(p.displayName) else { return }
        await withBusy("import") {
            do {
                let books = try await Task.detached { try p.read(url) }.value
                let r = try await db.importPlatform(p, books)
                alertTitle = p.displayName
                alertMessage = "\(r.books) livros importados"
                    + (r.files > 0 ? ", \(r.files) com arquivo sem DRM no Mac." : ".")
                await load()
            } catch {
                alertTitle = "Falha ao importar do \(p.displayName)"
                alertMessage = error.localizedDescription
                Log.write("import", "\(p.store) falhou: \(error)")
            }
        }
    }

    /// Google Play Livros: conecta (OAuth no navegador) e ja sincroniza.
    func connectGooglePlay(clientId: String, clientSecret: String) async {
        let ok = await withBusy("sync") { () async -> Bool in
            do {
                try await GoogleOAuth.connect(clientId: clientId, clientSecret: clientSecret) { url in
                    Task { @MainActor in NSWorkspace.shared.open(url) }
                }
                // cliente gravado so DEPOIS do login: cancelar a tentativa com
                // outro cliente deixava cliente novo + refresh token antigo
                // (Keychain fora da main: pedido de acesso nao congela a janela)
                let saved = await Task.detached(priority: .userInitiated) {
                    Keychain.set(clientId, account: GoogleOAuth.clientIdAccount)
                        && Keychain.set(clientSecret, account: GoogleOAuth.clientSecretAccount)
                }.value
                guard saved else {
                    throw GoogleOAuth.Failure.server("o Keychain não guardou o cliente OAuth")
                }
                return true
            } catch {
                alertTitle = "Falha ao conectar o Google Play Livros"
                alertMessage = Redact.secrets(error.localizedDescription)
                Log.write("googleplay", "conectar falhou: \(Redact.secrets(error.localizedDescription))")
                return false
            }
        }
        if ok { await syncGooglePlay() }
    }

    /// Le a biblioteca pela API com o refresh token guardado.
    func syncGooglePlay() async {
        guard let db, !refuseIfRestoring("Google Play Livros") else { return }
        await withBusy("sync") {
            do {
                let r = try await GooglePlayBooks.sync(into: db)
                alertTitle = "Google Play Livros"
                alertMessage = "\(r.books) livros sincronizados (com DRM: sem arquivo para baixar)."
                await load()
            } catch {
                alertTitle = "Falha ao sincronizar o Google Play Livros"
                alertMessage = Redact.secrets(error.localizedDescription)
                Log.write("googleplay", "sync falhou: \(Redact.secrets(error.localizedDescription))")
            }
        }
    }

    /// Pasta ou .zip do Google Takeout ("Play Livros").
    func importGooglePlayTakeout(_ url: URL) async {
        guard let db, !refuseIfRestoring("Google Play Livros (Takeout)") else { return }
        let skip = [booksFolder.settings.root]
        await withBusy("import") {
            do {
                let r = try await db.importGooglePlayTakeout(url, skipping: skip)
                alertTitle = "Google Play Livros (Takeout)"
                alertMessage = "\(r.platform.books) livros da lista, \(r.folder.files) arquivos enviados por você "
                    + "(\(r.folder.newBooks) livros novos). Arquivos lidos: \(r.recognized.count); ignorados: \(r.ignored.count) — detalhes no registro de atividade."
                await load()
            } catch {
                alertTitle = "Falha ao importar o Takeout"
                alertMessage = error.localizedDescription
                Log.write("googleplay", "takeout falhou: \(error)")
            }
        }
    }

    /// Arquivo → Importar pasta de livros: livros soltos (Casa do Codigo,
    /// editora, Kobo) entram na loja escolhida. A pasta de downloads do app
    /// fica de fora (os arquivos dela ja sao da biblioteca).
    func importFolder(_ url: URL, store: String) async {
        guard let db, !refuseIfRestoring("Importar pasta") else { return }
        let skip = [booksFolder.settings.root]
        await withBusy("import") {
            do {
                let r = try await db.importFolder(url, store: store, skipping: skip) { done, total in
                    // so enquanto roda: progresso atrasado nao revive o rotulo
                    Task { @MainActor in if self.isBusy { self.busyLabel = "Importando pasta… \(done)/\(total)" } }
                }
                alertTitle = "Importar pasta de livros"
                alertMessage = "\(r.newBooks) livros novos, \(r.linkedCopies) cópias ligadas a livros que você já tinha, "
                    + "\(r.existing) já existentes, \(r.noISBN) sem ISBN (\(r.files) arquivos)."
                await load()
            } catch {
                alertTitle = "Falha ao importar a pasta"
                alertMessage = error.localizedDescription
            }
        }
    }

    /// Pedidos da Fanatical (token da janela de login em Ajustes → Contas).
    func syncFanatical() async {
        guard let db, !refuseIfRestoring("Fanatical") else { return }
        guard let token = Fanatical.token else {
            alertTitle = "Fanatical"
            alertMessage = "Entre na sua conta da Fanatical em Ajustes → Contas (⌘,)."
            return
        }
        await withBusy("sync") {
            do {
                let r = try await db.syncFanatical(FanaticalAPI(token: token))
                alertTitle = "Fanatical"
                alertMessage = "\(r.orders) pedidos, \(r.items) itens (\(r.games) jogos/bônus em Extras), \(r.files) arquivos."
                await load()
            } catch is Fanatical.NotLoggedIn {
                alertTitle = "Fanatical"
                alertMessage = "A sessão da Fanatical expirou — entre de novo em Ajustes → Contas."
            } catch {
                alertTitle = "Falha ao sincronizar a Fanatical"
                alertMessage = Redact.secrets(error.localizedDescription)
                Log.write("sync", "fanatical falhou: \(error)")
            }
        }
    }

    func syncHumble() async {
        guard let db, !refuseIfRestoring("Sincronizar") else { return }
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
                alertMessage = "Sem sessão do Humble — entre na sua conta em Ajustes → Contas (⌘,)"
            } catch {
                alertTitle = "Falha na sincronização"
                alertMessage = error.localizedDescription
            }
        }
    }

    func runReport() async {
        guard let db else { return }
        reportRunning = true
        defer { reportRunning = false }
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

    /// Enrich global da toolbar: processo separado (`--enrich` no
    /// próprio binário). Roda fora da UI — a janela nunca trava, o app
    /// pode fechar que o filho continua commitando por item, e o
    /// Cancelar mata o pid de verdade. Se ja ha um enrich vivo (desta
    /// sessao ou orfao de uma anterior), apenas adota o monitoramento.
    /// `items`: lote escolhido (pendentes/selecionados) — tambem no
    /// processo separado, dentro do guarda (`--enrich-items`).
    func enrich(items: [Int64]? = nil) {
        if refuseIfRestoring("Completar dados") { return }
        guard db != nil, enrichTask == nil, !enrichRunning,
              !enrichChildRunning else { return }
        if let st = EnrichJob.read(), EnrichJob.alive(st.pid) {
            startEnrichMonitor()
            return
        }
        if let items, items.isEmpty {
            alertTitle = "Completar dados"
            alertMessage = "Nenhum item pendente no momento."
            return
        }
        EnrichJob.clear() // status de processo morto
        guard let exe = Bundle.main.executableURL else { return }
        let p = Process()
        p.executableURL = exe
        p.arguments = items.map { ["--enrich-items", $0.map(String.init).joined(separator: ",")] }
            ?? ["--enrich"]
        // stdout/stderr do filho vao pro mesmo log circular do app —
        // o resumo (matched/failed/covers) fica la quando o job acaba
        var logFH: FileHandle?
        if !FileManager.default.fileExists(atPath: Log.url.path) {
            FileManager.default.createFile(atPath: Log.url.path, contents: nil)
        }
        if let fh = FileHandle(forWritingAtPath: Log.url.path) {
            fh.seekToEndOfFile()
            p.standardOutput = fh
            p.standardError = fh
            logFH = fh
        }
        // sem isto o fd do log ficava aberto no app pra sempre
        let fhToClose = logFH
        p.terminationHandler = { _ in try? fhToClose?.close() }
        do {
            try p.run()
        } catch {
            alertTitle = "Falha ao completar dados"
            alertMessage = error.localizedDescription
            return
        }
        enrichProgress = "Completando dados em segundo plano…"
        startEnrichMonitor()
    }

    /// Enquanto o filho vive: mostra a fase do status file + restantes.
    /// Quando morre (fim, kill ou crash): limpa, recarrega e avisa.
    private func startEnrichMonitor() {
        guard enrichMonitor == nil else { return }
        enrichChildRunning = true
        let started = Date().timeIntervalSince1970
        enrichMonitor = Task { [weak self] in
            defer {
                self?.enrichMonitor = nil
                self?.enrichChildRunning = false
                self?.enrichProgress = nil
            }
            var seen = false
            var misses = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                if Task.isCancelled { break }
                guard let self else { return }
                let st = EnrichJob.read()
                if let st, EnrichJob.alive(st.pid) {
                    seen = true
                    let pend = (try? await self.db?.pendingCount())
                        ?? self.pendingCount
                    // a fila andou: a lista mostra o que o filho ja gravou
                    // (antes ficava velha ate o fim do processo)
                    let moved = pend != self.pendingCount
                    self.pendingCount = pend
                    if moved { await self.reloadItems(debounced: false) }
                    self.enrichProgress = st.phase.isEmpty
                        ? "Completando dados em segundo plano (restam \(pend))…"
                        : "\(st.phase) — restam \(pend)"
                    continue
                }
                // sem status ainda = filho arrancando (Process.run e
                // assincrono); status sumido depois de existir = acabou
                if st == nil && !seen {
                    misses += 1
                    if misses <= 10 { continue }
                }
                break // fim, kill ou crash
            }
            guard let self else { return }
            EnrichJob.clear()
            await self.load()
            self.alertTitle = "Completar dados"
            if self.enrichUserCancelled {
                self.alertMessage =
                    "Cancelado — o que já foi gravado continua na biblioteca."
            } else if let res = EnrichJob.lastResult(),
                      // tolerancia: adotado pode ter comecado antes do monitor
                      res.updated >= started - 10 {
                // resumo real do job: matched/checked/falhas/capas/
                // sinopses e quantos ficaram pendentes
                self.alertMessage = res.summary
            } else {
                self.alertMessage =
                    "Encerrado sem resumo — veja o log (Ajustes → Ver log)."
            }
            self.enrichUserCancelled = false
        }
    }

    /// Cancelar de verdade: SIGTERM primeiro — o filho cancela o laco e o
    /// guarda confere/desfaz o que ja gravou (ate 120 s, main.swift) —,
    /// SIGKILL so depois disso (125 s). Matar em 2 s apagava o undo log e a
    /// rodada ficava sem conferencia nenhuma.
    func cancelEnrich() {
        enrichTask?.cancel()
        guard let st = EnrichJob.read(), EnrichJob.alive(st.pid)
        else { return }
        // so marca quando ha filho pra matar — senao o flag ficava sujo
        // e o proximo job que ACABAVA exibia "Cancelado" no box
        enrichUserCancelled = true
        kill(st.pid, SIGTERM)
        let pid = st.pid
        Task.detached {
            try? await Task.sleep(for: .seconds(125))
            if EnrichJob.alive(pid) { kill(pid, SIGKILL) }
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

    /// Varre as pastas com livros configuradas (Ajustes → Geral) e vincula
    /// tudo que casar por md5 — o item atual atualiza via dataVersion.
    func linkConfiguredFolders() async {
        guard let db, !refuseIfRestoring("Pastas com livros") else { return }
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
            // compra (pedido) que ficou sem nenhum bundle: sai da selecao
            if case .order(let k) = selection, !orders.contains(where: { $0.id == k }) {
                selection = .all
            }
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
        if refuseIfRestoring("Completar dados") { return nil }
        // mesmo guard dos lotes: o retry solto rodava em paralelo com
        // enrichAll e nao marcava isBusy (botao seguia clicavel).
        // Sem alerta aqui era no-op mudo — o chamador trata nil como
        // "alerta ja exibido" e nao mostraria nada.
        guard !enrichRunning, !enrichChildRunning, !backgroundEnrichAlive() else {
            alertTitle = "Completar dados"
            alertMessage = "Já existe uma busca de dados em andamento."
            return nil
        }
        // o MESMO flock do enriquecimento em lote: o --daily, --refine,
        // --corroborate e --repair --apply nao rodam junto com este livro
        // (a sonda por status nao ve os que so seguram o lock)
        guard let lockFd = EnrichJob.acquireLock() else {
            alertTitle = "Completar dados"
            alertMessage = "Outra busca de dados está rodando — tente de novo em instantes."
            return nil
        }
        enrichRunning = true
        defer { enrichRunning = false; close(lockFd) }
        return await withBusy("enrich") {
            do {
                // livro por inteiro: edição, sinopse por ISBN, autor,
                // página da editora, capa — e o que mudou, com a fonte
                guard let db else { return nil }
                // dentro do guarda, como os lotes: se piorar algo deste livro,
                // so o que este enriquecimento gravou volta
                let dir = db.path.map(LibraryDatabase.backupDir(for:))
                    ?? FileManager.default.temporaryDirectory
                let (out, damage) = try await db.guarded(snapshotDir: dir, scopeItems: [id]) {
                    try await db.enrichBook(id) ?? []
                }
                guard let changed = out else {
                    alertTitle = "Completar dados: desfeito"
                    alertMessage = "As fontes trariam dados piores (\(damage.summary)); nada foi alterado."
                    return nil
                }
                _ = await db.prefetchCovers()
                await load()
                if !changed.isEmpty {
                    alertTitle = "Completar dados"
                    alertMessage = "Preenchido: " + changed
                        .map { "\($0.field) (\($0.source))" }
                        .joined(separator: ", ")
                }
                return !changed.isEmpty
            } catch {
                alertTitle = "Falha ao completar dados"
                alertMessage = error.localizedDescription
                return nil
            }
        }
    }

    /// Enriquecimento vivo em OUTRO processo (agente das 09:00, filho de
    /// sessao anterior) que este app nao monitorava: os flags locais nao o
    /// veem. Passa a monitora-lo e barra rodar o mesmo trabalho em paralelo.
    private func backgroundEnrichAlive() -> Bool {
        guard let st = EnrichJob.read(), EnrichJob.alive(st.pid) else { return false }
        if !enrichChildRunning { startEnrichMonitor() }
        return true
    }

    /// Task do enriquecimento em lote — a status bar oferece Cancelar.
    var enrichTask: Task<Void, Never>?

    /// Um enriquecimento por vez — enrichRunning também barra o enrichAll
    /// da toolbar; o guard por enrichTask sozinho deixava batch e "re-
    /// tentar item" correrem em paralelo (dobra de chamadas na API).
    private func startEnrich(_ work: @escaping () async -> Void) {
        guard enrichTask == nil, !enrichRunning, !enrichChildRunning, !backgroundEnrichAlive()
        else { return }
        enrichRunning = true
        enrichTask = Task {
            defer { enrichTask = nil; enrichRunning = false }
            await work()
        }
    }

    var isbnAuditRunning = false

    /// Biblioteca → Conferir e completar ISBN dos arquivos: guarda os ISBNs
    /// de dentro de cada arquivo baixado (ebook e impresso) e depois compara
    /// com a edicao, em segundo plano (~40 s por passada para 2 mil
    /// arquivos). O resultado vai pro aviso e, linha a linha, pro Registro.
    func auditFileISBNs() {
        guard let db, !isbnAuditRunning, !refuseIfRestoring("Conferir ISBN") else { return }
        isbnAuditRunning = true
        Task {
            let (got, rows) = await Task.detached(priority: .utility) { () -> ((files: Int, added: Int, primaries: Int)?, [FileISBNCheck]) in
                var got: (files: Int, added: Int, primaries: Int)?
                do { got = try db.collectFileISBNs() } catch {
                    Log.write("isbn", "guardar ISBNs dos arquivos falhou: \(error)")
                }
                return (got, (try? db.auditFileISBNs()) ?? [])
            }.value
            for r in rows {
                Log.write("isbn", "\(r.status) item \(r.itemId): edição \(r.editionISBN13 ?? "-") × "
                          + "arquivo \(r.choice.isbn13 ?? "-") — \(r.path)")
            }
            let count = Dictionary(grouping: rows, by: { "\($0.status)" }).mapValues(\.count)
            func n(_ k: String) -> Int { count[k] ?? 0 }
            isbnAuditRunning = false
            alertTitle = "Conferência de ISBN"
            let added = got.map {
                "\($0.added) ISBNs novos guardados; \($0.primaries) edições ganharam ISBN principal.\n\n"
            } ?? "Falha ao guardar os ISBNs dos arquivos (ver Registro de atividade).\n\n"
            if (got?.added ?? 0) > 0 { await reloadItems(debounced: false) }
            alertMessage = added + (rows.isEmpty
                ? "Todos os arquivos conferem com o ISBN da edição."
                : "\(n("mismatch")) com ISBN diferente do da edição (em geral ebook × impresso), "
                  + "\(n("missingInEdition")) edições sem ISBN que o arquivo tem, "
                  + "\(n("conflict")) arquivos com mais de um livro possível e "
                  + "\(n("invalid")) com ISBN inválido. Detalhes em Registro de atividade (⌥⌘L).")
        }
    }

    /// Enriquece a fila inteira de pendentes (sem edição, esqueléticas
    /// ou sem sinopse).
    /// No processo separado, dentro do guarda (como a rodada diaria).
    func enrichPending() {
        Task {
            let ids = await read("livros pendentes") { try await self.db?.pendingItemIds() } ?? []
            enrich(items: ids)
        }
    }

    /// Re-enriquece os itens selecionados — processo separado e guarda.
    func enrichSelected(_ ids: Set<Int64>) {
        enrich(items: ids.sorted())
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
        do { return try await db?.editionCovers(editionId) ?? [] }
        catch { Log.write("ui", "ler capas da edição falhou: \(error)"); return [] }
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
        if refuseIfRestoring("Adicionar livro") { return }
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
        do { return try await db?.workSeries(workId) ?? [] }
        catch { Log.write("ui", "ler séries da obra falhou: \(error)"); return [] }
    }
}
