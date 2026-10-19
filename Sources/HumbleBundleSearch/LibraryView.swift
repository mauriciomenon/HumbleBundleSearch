import SwiftUI
import AppKit
import LibraryCore

private func extrasValue(_ extras: String?, _ key: String) -> String? {
    // cast [String: String] quebrava quando extras tinha chave não-string
    // (categories/toc/flags) — parseava nil e sumia payee/url do card
    guard let data = extras?.data(using: .utf8),
          let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    else { return nil }
    return dict[key] as? String
}

/// Data aceita nos sheets: ano, ano-mês ou completa (texto solto
/// quebrava ordenação por ano sem aviso).
private func pubDateIsValid(_ s: String) -> Bool {
    s.range(of: #"^\d{4}(-\d{2})?(-\d{2})?$"#,
            options: .regularExpression) != nil
}

/// Largura medida de cada coluna pra persistir entre sessões.
private struct ColWidthKey: PreferenceKey {
    static let defaultValue: [String: CGFloat] = [:]
    static func reduce(value: inout [String: CGFloat],
                       nextValue: () -> [String: CGFloat]) {
        value.merge(nextValue()) { _, new in new }
    }
}

/// Sonda invisível que aplica o divisor do NSSplitView pai na largura
/// desejada. O ideal do modifier so vale no mount e a restauracao nativa
/// do macOS pode sobrescrever ele — setPosition e o mesmo caminho de um
/// drag real, entao vence a restauracao. Aplica uma vez por instancia
/// (duas passadas: mount + janela assentada); depois nunca interfere —
/// quem manda e o usuario arrastando.
private struct SplitDividerProbe: NSViewRepresentable {
    var position: CGFloat
    // mudança de nonce = reaplicar (reset de proporção). Sem isso o
    // reset exigia remontar o split inteiro via .id — e a coluna
    // recriada nascia zumbi: pane com largura certa mas conteudo vazio
    var nonce: Int = 0

    final class C {
        var applied = false
        var pos: CGFloat = 0
        var nonce = 0
    }

    func makeCoordinator() -> C { C() }
    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.pos = position
        if context.coordinator.nonce != nonce {
            context.coordinator.nonce = nonce
            context.coordinator.applied = false
        }
        guard !context.coordinator.applied else { return }
        context.coordinator.applied = true
        let c = context.coordinator
        for delay in [0.3, 0.9] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak nsView] in
                guard let nsView else { return }
                Self.apply(nsView, c.pos)
            }
        }
    }

    private static func apply(_ nsView: NSView, _ pos: CGFloat) {
        // nao briga com um drag em curso nem forca a abertura de uma
        // sidebar que o usuario recolheu
        guard NSEvent.pressedMouseButtons == 0 else { return }
        var v = nsView.superview
        while let cur = v, !(cur is NSSplitView) { v = cur.superview }
        guard let split = v as? NSSplitView, pos > 0,
              let first = split.arrangedSubviews.first,
              !split.isSubviewCollapsed(first) else { return }
        if abs(first.frame.width - pos) > 4 {
            split.setPosition(pos, ofDividerAt: 0)
        }
    }
}

struct LibraryView: View {
    @Bindable var model: LibraryModel
    @Environment(\.openWindow) private var openWindow
    @State private var selectedItems: Set<Int64> = []
    @State private var deleteItemsConfirm: Set<Int64> = []
    @State private var selectedWorks: Set<Int64> = []
    @State private var mergeConfirm: Set<Int64> = []
    @State private var showImporter = false
    @State private var folderToImport: URL?
    @State private var showLogin = false
    @State private var showAddBook = false
    @FocusState private var toolbarSearchFocused: Bool
    @State private var findHits = 0
    @State private var deleteConfirm: PurchaseRow?
    // 0 = padrão atual; ±1/±2 = um passo de Dynamic Type por vez
    @Pref("uiFontSize") private var fontStep = 0
    @Pref("appTheme") private var appTheme = AppTheme.padrao.rawValue
    // fração persistida da janela/área (0 = ideal de fábrica). Fração
    // e não pixel: largura absoluta salva num monitor não cabe em
    // outro — a proporção escala com a janela
    @Pref("colSidebarFrac.v2") private var colSidebarFrac = 0.0
    @Pref("colMiddleFrac.v2") private var colMiddleFrac = 0.0
    // nonce de reset — os probes reaplicam a posicao quando muda,
    // sem remontar o split (remount via .id deixava a coluna zumbi)
    @State private var colResetID = 0
    // geração da persistência — um write agendado antes do reset não
    // pode completar depois dele e regravar a largura antiga
    @State private var colGen = 0
    // último frame medido — as tasks do debounce leem SEMPRE este,
    // senão um pending transiente (ex.: sidebar=280 no mount) podia
    // completar depois do real e gravar uma fração falsa
    @State private var pendingCols: [String: CGFloat] = [:]
    // debounce real: cada mudanca cancela a task anterior — sem isso um
    // write disparava a cada ~400ms no meio de um drag
    @State private var colWrite: Task<Void, Never>?
    // a persistencia so arma DEPOIS que o probe aplicou a fracao —
    // gravar antes (largura restaurada pelo macOS) tornava o valor
    // errado auto-sustentavel: frac errada -> probe aplica ela de novo
    @State private var colArmed = false
    // so arraste do usuario (botao do mouse apertado) grava a proporcao.
    // Voltar das Estatisticas recria o HSplitView e ele nascia no minimo
    // (30%): essa largura transitoria era gravada como "preferida" e a
    // coluna do meio encolhia a cada filtro aplicado de la
    @State private var colDragged = false
    // layout mexeu sozinho -> reaplica a fracao salva (ate 3 tentativas,
    // fracao inviavel pelos minimos nao vira loop)
    @State private var colReapply = 0
    @State private var colReapplyTries = 0
    // cada coluna pode sumir pelo seu icone na barra de cima: barra lateral
    // (icone do sistema), lista e detalhe (lembradas entre sessoes)
    @Pref("showListCol") private var showListCol = true
    /// Aba da barra lateral: "bundles" (padrao) ou "orders" (compras)
    @Pref("sidebarPurchaseTab") private var purchaseTab = "bundles"
    @Pref("showDetailCol") private var showDetailCol = true

    /// Coluna do meio: filtros + lista (ou ficha do bundle). Com as duas
    /// colunas, mede a largura e posiciona o divisor; sozinha, nao (o probe
    /// subiria ate o split da barra lateral e mexeria nele).
    @ViewBuilder
    private func listPane(_ areaW: CGFloat, split: Bool) -> some View {
        let pos = colMiddleFrac > 0 ? colMiddleFrac * areaW : areaW / 2
        let pane = VStack(spacing: 0) {
            // bundle mostra a ficha inteira, sem filtros
            if !model.selection.isPurchase {
                ActiveFiltersBar(model: model)
            }
            middleColumn
                .frame(maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        if split {
            pane
                .frame(minWidth: midMin(areaW), idealWidth: pos, maxWidth: .infinity)
                .background(GeometryReader { g in
                    Color.clear.preference(key: ColWidthKey.self,
                                           value: ["middle": g.size.width])
                })
                .background(SplitDividerProbe(position: pos,
                                              nonce: colResetID + colReapply))
        } else {
            pane
        }
    }

    private func detailPane(_ areaW: CGFloat) -> some View {
        VStack(spacing: 0) {
            backBar
            // placeholder sem altura propria centralizava
            // o VStack inteiro — a barra Voltar ia pro meio
            detailColumn
                .frame(maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .frame(minWidth: detMin(areaW))
    }

    /// Clique na capa da Home: abre a leitura (Voltar devolve a Home).
    /// Sem arquivo legivel, abre a ficha do livro.
    private func openFromHome(_ row: ItemRow) {
        pushBack()
        model.clearFilters()
        model.selection = .all
        selectedItems = [row.id]
        showDetailCol = true
        // format nil: o leitor escolhe o que ESTA no disco — o 1o formato do
        // catalogo (PDF) falhava quando so o EPUB tinha sido baixado
        if formatList(row.formats).contains(where: { ["pdf", "epub"].contains($0) }) {
            Task { await model.openReader(itemId: row.id, format: nil,
                                          title: row.displayTitle ?? row.remoteName) }
        }
    }

    /// Lista e detalhe nunca somem juntas (a janela ficaria vazia).
    private func toggleList() {
        showListCol.toggle()
        if !showListCol && !showDetailCol { showDetailCol = true }
    }

    private func toggleDetail() {
        showDetailCol.toggle()
        if !showListCol && !showDetailCol { showListCol = true }
    }

    var body: some View {
        // leitura obrigatoria: @Pref so re-renderiza quem LE o valor
        // no body. Assim a fonte escala SEM .id() — que destruia @State
        // (texto digitado nos sheets de edicao sumia ao trocar a fonte)
        let _ = fontStep
        // UM split só: antes stats/compare usavam outro NavigationSplitView
        // e a sidebar era recriada (scroll voltava ao topo, seleção pulava)
        GeometryReader { win in
        NavigationSplitView {
            sidebar(winW: win.size.width)
        } detail: {
            if model.selection == .stats {
                StatsView(model: model, onFilter: { applyStatFilter($0) },
                          onOpenItem: { id in
                              // livro da saude: abre com "Voltar" pras stats
                              pushBack()
                              model.clearFilters()
                              model.selection = .all
                              selectedItems = [id]
                          })
            } else if model.selection == .search {
                SearchView(model: model) { id in
                    // livro da pesquisa: abre com "Voltar" pra pesquisa
                    pushBack()
                    model.clearFilters()
                    model.selection = .all
                    selectedItems = [id]
                }
            } else if model.selection == .compare {
                CompareView(model: model) { wid in
                    pushBack()
                    model.clearFilters()
                    model.selection = .works
                    selectedWorks = [wid]
                }
            } else if model.selection == .books {
                // download embutido como Comparar/Pesquisa (antes, janela
                // propria); o download segue rodando ao trocar de secao
                BooksFolderView(model: model, folder: model.booksFolder)
            } else if model.selection == .home {
                // Home ocupa meio + direita: so capas e estrelas
                HomeView(model: model) { openFromHome($0) }
            } else {
                // HSplitView NÃO persiste largura como a coluna content:
                // do NavigationSplitView (que restaurava ~330px e ignorava
                // o ideal/min). Mínimos e ideal são FRAÇÕES da área do
                // split — pixel absoluto dava piso/teto errado em janelas
                // e monitores de tamanhos diferentes.
                GeometryReader { area in
                    if showListCol && showDetailCol {
                        HSplitView {
                            listPane(area.size.width, split: true)
                            detailPane(area.size.width)
                                .layoutPriority(1)
                        }
                    } else if showListCol {
                        listPane(area.size.width, split: false)
                    } else {
                        detailPane(area.size.width)
                    }
                }
            }
        }
        // arma a persistencia so depois do probe aplicar a fracao —
        // o reset incrementa colResetID: desarma aqui e rearma quando
        // o probe reaplicar os tercos (nonce nos probes, sem remount)
        .task(id: colResetID) {
            colArmed = false
            try? await Task.sleep(for: .milliseconds(1100))
            if !Task.isCancelled { colArmed = true }
        }
        .background(Color.clear.preference(
            key: ColWidthKey.self, value: ["window": win.size.width]))
        // UM campo de busca, sempre na toolbar. Antes cada lista tinha
        // seu .searchable: trocar Todos<->Obras removia um e inseria
        // outro com o mesmo identificador e o NSToolbar abortava o app
        // (crash 2026-10-09); em Stats/Comparar/bundle nem havia busca.
        .onChange(of: model.searchText) { _, q in
            // busca e global: digitar fora das listas leva pra Todos
            switch model.selection {
            case .all, .works: break
            default:
                guard !q.isEmpty else { break }
                pushBack()
                model.selection = .all
                selectedItems = []; selectedWorks = []
            }
        }
        .task {
            // HBS_SMOKE=1: percorre todas as telas na janela REAL (toolbar,
            // busca, split) e sai com 0 — crash = falha. Testes de unidade
            // nao cobrem a UI; o crash do NSToolbar passou por eles
            guard ProcessInfo.processInfo.environment["HBS_SMOKE"] == "1" else { return }
            await runSmoke()
        }
        .task(id: model.filterKey) {
            await model.reloadItems()
        }
        // outro livro selecionado: o leitor do anterior fecha (volta a ficha)
        .onChange(of: selectedItems) { _, sel in
            if let r = model.reading, !sel.contains(r.itemId) { model.closeReader() }
            model.readerError = nil
        }
        .onChange(of: model.selection) { model.closeReader() }
        // ⌘F: marca o termo em todo FindText da janela e soma as ocorrencias
        .environment(\.findQuery, model.findVisible ? model.findQuery : "")
        .onPreferenceChange(FindHitsKey.self) { findHits = $0 }
        // barra ocupa espaco proprio (como no Safari): nao cobre o texto
        .safeAreaInset(edge: .top, spacing: 0) {
            if model.findVisible {
                HStack { Spacer(); FindBar(model: model, hits: findHits) }
            }
        }
        // barra de menus: habilita Ler/Apagar/Mesclar e executa pedidos
        .onChange(of: selectedItems, initial: true) { model.selectedItemCount = selectedItems.count }
        .onChange(of: selectedWorks, initial: true) { model.selectedWorkCount = selectedWorks.count }
        .onChange(of: model.uiCommand) { _, cmd in
            guard let cmd else { return }
            switch cmd {
            case .addBook: showAddBook = true
            case .importFile: showImporter = true
            case .importFolder:
                let panel = NSOpenPanel()
                panel.canChooseDirectories = true
                panel.canChooseFiles = false
                panel.prompt = "Escolher"
                panel.message = "Pasta com os livros (PDF, EPUB, MOBI, AZW3, CBZ) comprados fora do Humble"
                if panel.runModal() == .OK { folderToImport = panel.url }
            case .exportCSV: exportCSV()
            case .resetColumns: resetColumns()
            case .back: goBack()
            case .readSelected:
                guard let id = effectiveItemSelection,
                      let row = model.items.first(where: { $0.id == id }),
                      let f = formatList(row.formats).first else { break }
                Task { await model.openReader(itemId: id, format: f,
                                              title: row.displayTitle ?? row.remoteName) }
            case .enrichSelected:
                let ids = model.items.filter { selectedItems.contains($0.id) && $0.needsEnrich }.map(\.id)
                if !ids.isEmpty { model.enrichSelected(Set(ids)) }
            case .deleteSelected:
                if !selectedItems.isEmpty, model.showsItemList { confirmDelete(selectedItems) }
            case .mergeSelected:
                if selectedWorks.count > 1, model.selection == .works { mergeConfirm = selectedWorks }
            case .focusSearch:
                toolbarSearchFocused = true
            case .advancedConditions: return // ActiveFiltersBar
            }
            model.uiCommand = nil
        }
        .task {
            // o agente diário grava no banco por fora — sem poll, o app
            // aberto exibia "sync parado"/pendências de ontem pra sempre
            while !Task.isCancelled {
                await model.refreshSyncStatus() // ja na abertura (aviso da chave do Google)
                try? await Task.sleep(for: .seconds(300))
            }
        }
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            // um lote so: um Task por arquivo fazia o alerta do ultimo
            // apagar a falha dos outros
            Task {
                var urls: [URL] = []
                for p in providers {
                    let u: URL? = await withCheckedContinuation { c in
                        _ = p.loadObject(ofClass: URL.self) { url, _ in c.resume(returning: url) }
                    }
                    if let u { urls.append(u) }
                }
                if !urls.isEmpty { await model.importFiles(urls) }
            }
            return !providers.isEmpty
        }
        .toolbar {
            // ao lado do icone da barra lateral (sistema): o da lista e o do
            // detalhe, mesmo jeito de mostrar/ocultar a coluna
            ToolbarItemGroup(placement: .navigation) {
                Button { toggleList() } label: {
                    Label(showListCol ? "Ocultar lista" : "Mostrar lista",
                          systemImage: "list.bullet.rectangle")
                }
                .help(showListCol ? "Ocultar a lista (coluna do meio)" : "Mostrar a lista (coluna do meio)")
                Button { toggleDetail() } label: {
                    Label(showDetailCol ? "Ocultar detalhe" : "Mostrar detalhe",
                          systemImage: "sidebar.right")
                }
                .help(showDetailCol ? "Ocultar o detalhe (coluna da direita)" : "Mostrar o detalhe (coluna da direita)")
            }
            // atalhos moraram aqui; agora estao na barra de menus (que
            // funciona sem mouse e sem a toolbar visivel) — repetir aqui
            // registraria o mesmo atalho duas vezes
            // blocos: exibicao | operacoes do dia a dia | avancado (o enrich
            // mexe em todos os dados) — no macOS 26+ cada bloco vira uma
            // capsula separada
            // ordem pedida pelo usuario (16/10): home, fonte, atualizar,
            // completar dados, importar, exportar, download
            ToolbarItem {
                Button { goHome() } label: {
                    Label("Home", systemImage: "house")
                }
                .help("Home: capas da biblioteca com as estrelas")
            }
            ToolbarItem {
                // era "Opções" com reticencias: ninguem sabia o que tinha
                Menu { DisplayMenuItems(model: model) } label: {
                    Label("Exibição", systemImage: "textformat.size")
                }
                .help("Exibição: ordem da lista, colunas, aparência (sistema/claro/escuro), cor do tema, tamanho do texto")
            }
            if #available(macOS 26, *) { ToolbarSpacer(.fixed) }
            ToolbarItemGroup {
                Button { Task { await model.syncHumble() } } label: {
                    Label("Sincronizar", systemImage: "arrow.triangle.2.circlepath")
                }
                .disabled(model.isBusy)
                .help("Sincronizar (⌘R): busca compras novas na sua conta do Humble")
                Button { model.enrich() } label: {
                    Label("Completar dados", systemImage: "wand.and.stars")
                }
                // enrichBusy inclui o processo separado — isBusy sozinho
                // deixava o botao clicavel com o filho ja rodando
                .disabled(model.enrichBusy)
                .help("Completar dados (⌘E): busca ISBN, autor, editora, capa e sinopse no Google Books, OpenLibrary e outras fontes")
                Button { showAddBook = true } label: {
                    Label("Adicionar", systemImage: "plus")
                }
                .help("Adicionar livro (⇧⌘N): cadastra um livro à mão, de qualquer loja ou físico")
                Button { showImporter = true } label: {
                    Label("Importar…", systemImage: "tray.and.arrow.down")
                }
                .help("Importar (⌘I): lê um humble-export.json ou um CSV exportado pelo app")
                Button { exportCSV() } label: {
                    Label("Exportar CSV", systemImage: "tray.and.arrow.up")
                }
                .help("Exportar CSV (⇧⌘E): salva a biblioteca inteira numa planilha (dá para importar de volta)")
                Button { openBooks() } label: {
                    Label("Baixar livros", systemImage: "arrow.down.circle")
                }
                .help("Baixar livros (⇧⌘D): baixa e organiza os arquivos dos livros numa pasta")
            }
            if #available(macOS 26, *) { ToolbarSpacer(.fixed) }
            // campo proprio no lugar do .searchable: o nativo nao deixa
            // mudar largura nem a cor da borda (cinza atenuado). Mesmo
            // visual, 50% mais largo, contorno em cor cheia. Um item fixo
            // so: dois .searchable trocando derrubavam o NSToolbar (09/10)
            ToolbarItem { toolbarSearch }
            ToolbarItem(placement: .status) {
                // enrich em processo separado nao sobe isBusy — entra
                // aqui pelo enrichChildRunning (banner + Cancelar=kill)
                if model.isBusy || model.enrichChildRunning {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        // progresso do enrich (fase/item) ou o nome da
                        // operação — spinner mudo não dizia nada
                        let label = model.enrichProgress ?? model.busyLabel
                        if let label {
                            Text(label).font(uiStyle(.caption))
                                .foregroundStyle(.secondary)
                        }
                        if model.enrichTask != nil || model.enrichChildRunning {
                            Button("Cancelar") { model.cancelEnrich() }
                                .buttonStyle(.plain).font(uiStyle(.caption))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .sheet(isPresented: $showAddBook) {
            AddBookSheet(model: model)
        }
        .sheet(isPresented: Binding(get: { folderToImport != nil }, set: { if !$0 { folderToImport = nil } })) {
            if let folderToImport { FolderImportSheet(model: model, folder: folderToImport) }
        }
        .sheet(isPresented: $showLogin) {
            HumbleLoginView { ok in
                showLogin = false
                if ok { model.sessionExpired = false }
            }
        }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.json, .commaSeparatedText]) { result in
            if case .success(let url) = result {
                Task { await model.importFile(url) }
            }
        }
        .alert(model.alertTitle, isPresented: Binding(
            get: { model.alertMessage != nil },
            set: { if !$0 { model.alertMessage = nil } })
        ) {
            Button("OK") { model.alertMessage = nil }
        } message: {
            Text(model.alertMessage ?? "")
        }
        // fontes escaladas via uiScale() sao lidas em body-eval — o
        // @Pref(fontStep) ja re-renderiza a arvore INTEIRA sem
        // remontar. .id(fontStep) aqui destruia @State (texto digitado
        // nos sheets de edicao sumia ao trocar a fonte)
        .onPreferenceChange(ColWidthKey.self) { widths in
            // grava só quando o layout estabiliza — durante drag/resize
            // transitório cada frame gravaria uma largura "persistida" falsa.
            // O guard de geração impede que um write velho (agendado antes
            // de um reset, por ex.) sobrescreva o estado novo.
            pendingCols = widths
            if NSEvent.pressedMouseButtons != 0 { colDragged = true }
            colWrite?.cancel()
            let gen = colGen
            colWrite = Task { @MainActor in
                do { try await Task.sleep(for: .milliseconds(400)) }
                catch { return }
                guard gen == colGen, colArmed else { return }
                let pending = pendingCols
                guard colDragged else {
                    // mudanca sem arraste: devolve a coluna do meio a
                    // fracao salva em vez de gravar a largura nova
                    // 0 = de fabrica: metade da area (igual ao ideal do split)
                    let f = colMiddleFrac > 0 ? colMiddleFrac : 0.5
                    if let w = pending["middle"], w > 0,
                       let t = pending["window"], let s = pending["sidebar"],
                       t - s > 10 {
                        if abs(w - f * (t - s)) > 8 {
                            if colReapplyTries < 3 {
                                colReapplyTries += 1
                                colReapply += 1
                            }
                        } else { colReapplyTries = 0 }
                    }
                    return
                }
                colDragged = false
                colReapplyTries = 0
                if let w = pending["middle"], w > 0,
                   let t = pending["window"], let s = pending["sidebar"],
                   t - s > 10 {
                    // área do HSplitView = janela - sidebar (- divisor)
                    let f = min(0.85, max(0.10, w / (t - s)))
                    if abs(f - colMiddleFrac) > 0.005 { colMiddleFrac = f }
                }
                if let w = pending["sidebar"], w > 0,
                   let t = pending["window"], t > 0 {
                    let f = min(0.60, max(0.10, w / t))
                    if abs(f - colSidebarFrac) > 0.005 { colSidebarFrac = f }
                }
            }
        }
        }
    }
    /// Roteiro do smoke: cada secao, um bundle, busca, detalhe de livro e
    /// de obra, salto + Voltar. Cada passo espera a tela assentar.
    private func runSmoke() async {
        func step(_ name: String, _ change: () -> Void) async {
            print("smoke: \(name)")
            change()
            try? await Task.sleep(for: .milliseconds(1200))
        }
        try? await Task.sleep(for: .seconds(2)) // load() terminar
        await step("todos") { model.selection = .all }
        await step("obras") { model.selection = .works }
        await step("estatisticas") { model.selection = .stats }
        await step("comparar") { model.selection = .compare }
        await step("pesquisa") { model.selection = .search }
        if let p = model.purchases.first {
            await step("bundle") { model.selection = .purchase(p.id) }
        }
        await step("obras de novo") { model.selection = .works }
        await step("busca") { model.searchText = "linux" }
        await step("busca limpa") { model.searchText = "" }
        await step("todos de novo") { model.selection = .all }
        if let id = model.items.first?.id {
            await step("detalhe livro") { selectedItems = [id] }
        }
        if let w = model.works.first {
            await step("salto pra obra") {
                pushBack(); model.selection = .works; selectedWorks = [w.id]
            }
            await step("voltar") { goBack() }
        }
        await step("filtro") { model.formatFilter = model.formats.first }
        await step("filtro limpo") { model.clearFilters() }
        print("smoke: ok")
        exit(0)
    }

    /// Apagar so o que esta na lista visivel: selecao antiga sobrevive a
    /// filtros (barra das Estatisticas, Voltar) e o dialogo "Apagar 3
    /// itens?" apagaria livros que nem aparecem na tela.
    private func confirmDelete(_ ids: Set<Int64>) {
        let visible = ids.intersection(model.items.map(\.id))
        if !visible.isEmpty { deleteItemsConfirm = visible }
    }

    private func pushBack() {
        model.pushBack(items: selectedItems, works: selectedWorks)
    }

    private var toolbarSearch: some View {
        HStack(spacing: 4) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField(model.selection == .works
                          ? "Buscar obras: título ou autor"
                          : "Buscar na biblioteca: título, autor, editora, ISBN",
                      text: $model.searchText)
                .textFieldStyle(.plain)
                .focused($toolbarSearchFocused)
            if !model.searchText.isEmpty {
                Button { model.searchText = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Limpar busca")
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 4)
        .frame(width: 330) // nativo ~220
        .background(Capsule().fill(Color(nsColor: .controlBackgroundColor)).themeShadow())
        .overlay(Capsule().stroke(Palette.accent, lineWidth: 1))
    }

    private func exportCSV() {
        let p = NSSavePanel()
        p.nameFieldStringValue = "biblioteca.csv"
        p.allowedContentTypes = [.commaSeparatedText]
        guard p.runModal() == .OK, let url = p.url else { return }
        Task {
            guard let csv = await model.exportCSV() else { return }
            do {
                try csv.write(to: url, atomically: true, encoding: .utf8)
            } catch {
                model.alertTitle = "Falha na exportação"
                model.alertMessage = error.localizedDescription
            }
        }
    }

    private func resetColumns() {
        colGen += 1 // invalida writes agendados
        colArmed = false
        colSidebarFrac = 0; colMiddleFrac = 0
        // o autosave do NSSplitView e regravado durante a sessao — sem
        // apagar, o proximo launch restaura o pixel antigo e ignora os tercos
        for k in UserDefaults.standard.dictionaryRepresentation().keys
        where k.hasSuffix(", SidebarNavigationSplitView") {
            UserDefaults.standard.removeObject(forKey: k)
        }
        colResetID += 1
    }

    private func goHome() {
        guard model.selection != .home else { return }
        model.selection = .home
        selectedItems = []; selectedWorks = []
    }

    /// Linha da secao de bundles/compras: rotulo de loja ou item, cada um
    /// com id proprio (rotulo e 1o item no mesmo elemento viravam uma linha).
    enum SideRow: Identifiable {
        case store(String?, Int)
        case purchase(PurchaseRow)
        case order(OrderRow)
        var id: String {
            switch self {
            case .store(let s, let i): "s:\(i):\(s ?? "")"
            case .purchase(let p): "p:\(p.id)"
            case .order(let o): "o:\(o.id)"
            }
        }
    }

    /// Linhas da aba atual, com o rotulo de cada loja antes do 1o item dela
    /// quando agrupado por loja.
    private var sideRows: [SideRow] {
        let byStore = model.purchaseSort == .store
        var out: [SideRow] = []
        var last: String?? = .none
        func label(_ s: String?) {
            guard byStore, last != .some(s) else { return }
            last = .some(s)
            out.append(.store(s, out.count))
        }
        if purchaseTab == "orders" {
            for o in model.orders { label(o.store); out.append(.order(o)) }
        } else {
            for p in model.purchases { label(p.store); out.append(.purchase(p)) }
        }
        return out
    }

    /// Baixar livros: secao da area principal (antes, janela propria).
    private func openBooks() {
        model.showBooks(items: selectedItems, works: selectedWorks)
    }

    private func goBack() {
        guard let s = model.popBack() else { return }
        selectedItems = s.items
        selectedWorks = s.works
    }

    /// Barra "‹ Voltar para X" no topo da coluna da direita — so aparece
    /// depois de um salto (Ver obra, outra copia, stats, Comparar).
    /// Fica no conteudo, nao na toolbar: item de toolbar condicional
    /// e justamente o que derrubava o NSToolbar.
    @ViewBuilder
    private var backBar: some View {
        if let last = model.backStack.last {
            HStack {
                Button { goBack() } label: {
                    Label("Voltar para \(model.sectionName(last.selection))",
                          systemImage: "chevron.backward")
                }
                // ⌘[ mora no menu Exibir → Voltar (vale mesmo sem esta barra)
                .help("Volta para onde você estava (⌘[)")
                Spacer()
            }
            .padding(.horizontal, 12).padding(.vertical, 6)
            Divider()
        }
    }

    /// Clique numa barra das estatísticas → aplica o filtro e volta pra lista.
    private func applyStatFilter(_ f: StatFilter) {
        // sem limpar antes, busca/filtros antigos somavam com o novo —
        // a lista não batia com a contagem da barra clicada
        pushBack()
        model.clearFilters()
        switch f {
        case .year(let y): model.yearFilter = y
        case .pubYear(let y): model.pubYearFilter = y
        case .format(let fmt): model.formatFilter = fmt
        case .author(let a): model.authorFilter = a
        case .publisher(let label):
            // stats e picker falam o nome canônico — o filtro resolve
            // todas as variantes cruas, incluindo "(sem editora)"
            model.publisherFilter = label
        case .store(let s): model.storeFilter = s
        }
        model.selection = .all
    }

    @ViewBuilder
    /// Pisos proporcionais à área disponível, presos numa faixa útil —
    /// fração pura daria mínimo gigante em monitor 4K e apertado demais
    /// em janela pequena.
    private func sideMin(_ w: CGFloat) -> CGFloat { min(280, max(170, w * 0.15)) }
    private func midMin(_ w: CGFloat) -> CGFloat { min(420, max(200, w * 0.30)) }
    private func detMin(_ w: CGFloat) -> CGFloat { min(380, max(180, w * 0.24)) }

    /// Icone no accent, texto na cor do sistema: texto no accent ficava
    /// ilegivel sobre o realce azul da linha selecionada.
    /// "humble" → "HUMBLE BUNDLE", "fanatical" → "FANATICAL", outras: o nome.
    /// Abas BUNDLES | COMPRAS + ordenar, com a regua no accent do tema.
    /// Fica numa linha da lista (nao no header da Section): no header o
    /// macOS mostra a setinha de recolher no hover, o header encolhe e o
    /// botao de ordenar pulava de lugar. .collapsible(false) resolveria,
    /// mas causava reentrada na NSTableView da sidebar (smoke travou, 14/10).
    private var purchaseTabsRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            Rectangle()
                .fill(Palette.accent.opacity(0.35))
                .frame(height: 2)
                .frame(maxWidth: .infinity)
            HStack {
                // abas: BUNDLES (padrao, como antes) | COMPRAS
                Button { purchaseTab = "bundles" } label: {
                    Label("Bundles", systemImage: "shippingbox.fill")
                        .font(rounded(.caption, weight: .bold))
                        .textCase(.uppercase)
                        .foregroundStyle(purchaseTab == "orders" ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.secondary))
                }
                .buttonStyle(.plain)
                .help("Bundles: coleções de livros (uma compra da Fanatical pode ter vários)")
                // espaco de reserva entre as duas abas
                Spacer().frame(width: 18)
                Button { purchaseTab = "orders" } label: {
                    Label("Compras", systemImage: "cart.fill")
                        .font(rounded(.caption, weight: .bold))
                        .textCase(.uppercase)
                        .foregroundStyle(purchaseTab == "orders" ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tertiary))
                }
                .buttonStyle(.plain)
                .help("Compras: cada pedido na loja, com todos os bundles que vieram nele")
                Spacer(minLength: 8)
                // ordenar vale para as duas abas: canto direito (pedido do
                // usuario); parado porque esta linha nao e header
                Menu {
                    Picker("Agrupar e ordenar", selection: $model.purchaseSort) {
                        Text("Por loja").tag(LibraryDatabase.PurchaseSort.store)
                        Text("Todos por data").tag(LibraryDatabase.PurchaseSort.recent)
                        Text("Todos por nome").tag(LibraryDatabase.PurchaseSort.title)
                    }
                    .pickerStyle(.inline)
                    Picker("Ordem", selection: $model.purchaseReversed) {
                        Text(model.purchaseSort == .title ? "A → Z" : "Mais recente primeiro").tag(false)
                        Text(model.purchaseSort == .title ? "Z → A" : "Mais antigo primeiro").tag(true)
                    }
                    .pickerStyle(.inline)
                    if model.purchaseSort == .store {
                        Picker("Lojas", selection: $model.purchaseStoresReversed) {
                            Text("Lojas A → Z").tag(false)
                            Text("Lojas Z → A").tag(true)
                        }
                        .pickerStyle(.inline)
                    }
                } label: {
                    Image(systemName: "arrow.up.arrow.down.circle")
                        .foregroundStyle(.secondary)
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden)
                .fixedSize()
                .help("Agrupar e ordenar os bundles e as compras")
            }
        }
        .padding(.top, 8)
    }

    private func storeLabel(_ store: String?) -> String {
        guard let store, !store.isEmpty else { return "SEM LOJA" }
        return storeDisplayName(store).uppercased()
    }

    private func sideLabel(_ title: String, _ icon: String) -> some View {
        Label {
            Text(title)
        } icon: {
            Image(systemName: icon).foregroundStyle(Palette.accent)
        }
    }

    private func sidebar(winW: CGFloat) -> some View {
        // Troca de seção/bundle limpa seleções do meio — senão um item
        // selecionado antes continua ganhando do detalhe do bundle.
        // Navegação programática seta selection ANTES do selectedItems,
        // então a ordem aqui não atrapalha.
        List(selection: Binding(
            get: { model.selection },
            set: { sel in
                let new = sel ?? .all
                // reclick no mesmo valor limpava items sem disparar o
                // .task(id: filterKey) — a lista ficava vazia
                guard new != model.selection else { return }
                model.selection = new
                selectedItems = []
                selectedWorks = []
                model.items = [] // sem flash da lista anterior na troca
            })) {
            Section {
                // monocromático no accent do tema — rótulo azul/índigo/
                // rosa competia com a identidade laranja da biblioteca
                sideLabel("Home", "house.fill")
                    .help("Capas da biblioteca com as estrelas; clique na capa abre a leitura")
                    .tag(SidebarSel.home)
                    .contextMenu { HomeSettingsMenuItem(model: model) }
                sideLabel("Todos os livros", "books.vertical.fill")
                    .help("Cada compra conta: o mesmo livro comprado em dois bundles aparece duas vezes")
                    .badge(model.stats?.totalItems ?? model.items.count)
                    .tag(SidebarSel.all)
                sideLabel("Livros (Obras)", "square.on.square")
                    .help("Livros comprados mais de uma vez aparecem uma única vez")
                    .badge(model.stats?.worksListed ?? model.works.count)
                    .tag(SidebarSel.works)
                sideLabel("Pesquisa", "magnifyingglass")
                    .tag(SidebarSel.search)
                sideLabel("Estatísticas", "chart.bar.fill")
                    .tag(SidebarSel.stats)
                sideLabel("Comparar bundle", "checkmark.rectangle.stack.fill")
                    .tag(SidebarSel.compare)
                sideLabel("Baixar livros", "arrow.down.circle.fill")
                    .help("Baixar e organizar os arquivos dos livros (⌘⇧D)")
                    .tag(SidebarSel.books)
                // cupom, jogo, assinatura, previa, revista: aqui com download,
                // fora de toda contagem (badge cinza, nao o do tema)
                sideLabel("Extras", "gift")
                    .foregroundStyle(.secondary)
                    .help("Itens que vieram nas compras mas não são livros catalogáveis: cupons, jogos, assinaturas, prévias de lançamento e revistas. Ficam aqui para baixar e não entram em nenhuma contagem.")
                    .badge(model.stats?.totalExtras ?? 0)
                    .tag(SidebarSel.extras)
            } header: {
                Text("Biblioteca")
                    .font(rounded(.caption, weight: .bold))
                    .foregroundStyle(.secondary)
                    .textCase(.uppercase)
            }
            Section {
                // abas + ordenar numa LINHA da lista, nao no header: no header
                // o macOS poe o "Ocultar" no hover, o header encolhe e o botao
                // de ordenar pulava para a esquerda (reclamado varias vezes).
                // Linha sem .tag nao e selecionavel.
                purchaseTabsRow
                // cada linha com identidade PROPRIA: o rotulo da loja e o 1o
                // bundle saiam do mesmo item do ForEach (mesmo id) e a lista
                // os tratava como uma linha so — a 1a compra de cada loja
                // ficava com espacamento/realce diferente das outras
                ForEach(sideRows) { r in
                    switch r {
                    case .store(let s, _):
                        Text(storeLabel(s))
                            .font(rounded(.caption2, weight: .bold))
                            .foregroundStyle(.secondary)
                            .padding(.top, 6)
                    case .order(let o):
                        OrderRowView(order: o)
                            .tag(SidebarSel.order(o.id))
                    case .purchase(let p):
                        PurchaseRowView(purchase: p)
                            .tag(SidebarSel.purchase(p.id))
                            .contextMenu {
                                Button(role: .destructive) {
                                    deleteConfirm = p
                                } label: {
                                    Label("Apagar compra", systemImage: "trash")
                                }
                            }
                    }
                }
            }
        }
        // max proporcional (infinito e ignorado pelo modifier — o
        // NSSplitView cai num teto interno e a largura congela)
        // padrao: sidebar 20% da janela, meio e detalhe dividem o resto
        // em partes iguais (40/40). Chaves ".v2": as fracoes antigas foram
        // gravadas pelo bug da largura transitoria (15/10) e sao descartadas
        .navigationSplitViewColumnWidth(min: sideMin(winW),
            ideal: colSidebarFrac > 0 ? colSidebarFrac * winW : winW * 0.2,
            max: winW * 0.6)
        .background(GeometryReader { g in
            Color.clear.preference(key: ColWidthKey.self,
                                   value: ["sidebar": g.size.width])
        })
        .background(SplitDividerProbe(position:
            min(winW * 0.6, max(sideMin(winW),
                colSidebarFrac > 0 ? colSidebarFrac * winW : winW * 0.2)),
            nonce: colResetID))
        .safeAreaInset(edge: .bottom) {
            // rodape: status numa linha so, mesma fonte; acoes automaticas
            // embaixo. Detalhe tecnico (Google sem chave etc.) fica nos Ajustes.
            VStack(alignment: .leading, spacing: 8) {
                Divider().opacity(0.6)
                SidebarStatusLine(model: model, onLogin: { showLogin = true })
                AutomationFooter()
            }
            .font(uiStyle(.caption))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12).padding(.bottom, 8)
        }
        .confirmationDialog("Apagar \"\(deleteConfirm?.title ?? "")\"?",
                            isPresented: Binding(
                                get: { deleteConfirm != nil },
                                set: { if !$0 { deleteConfirm = nil } }),
                            titleVisibility: .visible) {
            Button("Apagar compra", role: .destructive) {
                if let p = deleteConfirm {
                    Task { await model.deletePurchase(p.id) }
                }
            }
            Button("Cancelar", role: .cancel) { deleteConfirm = nil }
        } message: {
            Text("Remove a compra, seus itens e arquivos da biblioteca. "
                 + "Edições compartilhadas com outras compras são preservadas.")
        }
        .confirmationDialog("Mesclar \(mergeConfirm.count) obras?",
                            isPresented: Binding(
                                get: { !mergeConfirm.isEmpty },
                                set: { if !$0 { mergeConfirm = [] } }),
                            titleVisibility: .visible) {
            Button("Mesclar") {
                let ids = mergeConfirm
                Task { await model.mergeWorks(ids) }
            }
            Button("Cancelar", role: .cancel) { mergeConfirm = [] }
        } message: {
            Text("As outras obras são absorvidas pela obra de título "
                 + "alfabeticamente primeiro. Edições, autores e séries migram. "
                 + "Não tem desfazer.")
        }
        .confirmationDialog(deleteItemsConfirm.count > 1
                            ? "Apagar \(deleteItemsConfirm.count) itens?"
                            : "Apagar este item?",
                            isPresented: Binding(
                                get: { !deleteItemsConfirm.isEmpty },
                                set: { if !$0 { deleteItemsConfirm = [] } }),
                            titleVisibility: .visible) {
            Button(deleteItemsConfirm.count > 1
                   ? "Apagar \(deleteItemsConfirm.count) itens" : "Apagar item",
                   role: .destructive) {
                let ids = deleteItemsConfirm
                selectedItems.subtract(ids)
                Task { await model.deleteItems(Array(ids)) }
            }
            Button("Cancelar", role: .cancel) { deleteItemsConfirm = [] }
        } message: {
            Text(deleteItemsConfirm.count > 1
                 ? "Remove \(deleteItemsConfirm.count) itens e seus arquivos. "
                   + "Edições só somem se nenhuma outra cópia as usar."
                 : "Remove o item e seus arquivos da biblioteca. "
                   + "A edição só some se nenhuma outra cópia a usar.")
        }
    }

    @ViewBuilder
    private var middleColumn: some View {
        if model.selection == .works {
            List(model.works, selection: $selectedWorks) { w in
                WorkRowView(work: w)
                    .tag(w.id)
                    .contextMenu {
                        if selectedWorks.count > 1 && selectedWorks.contains(w.id) {
                            Button {
                                mergeConfirm = selectedWorks
                            } label: {
                                Label("Mesclar \(selectedWorks.count) obras",
                                      systemImage: "arrow.triangle.merge")
                            }
                        }
                    }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay {
                if model.works.isEmpty && !model.searchText.isEmpty {
                    ContentUnavailableView.search(text: model.searchText)
                } else if model.works.isEmpty {
                    ContentUnavailableView("Nenhuma obra aqui", systemImage: "square.on.square",
                                           description: Text("Os filtros ativos podem estar escondendo obras."))
                }
            }
        } else if case .purchase(let pid) = model.selection,
                  let p = model.purchases.first(where: { $0.id == pid }) {
            // bundle selecionado → o meio mostra a ficha do bundle (capas,
            // meta, formatos, livros); clicar num livro abre na direita
            ScrollView {
                PurchaseDetailContent(
                    purchase: p, items: model.items,
                    busy: model.isBusy,
                    onSelectItem: { selectedItems = [$0] },
                    onDeleteItem: { deleteItemsConfirm = [$0] },
                    onEnrichItem: { model.enrichSelected([$0]) })
                .padding()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .focusable() // sem isso o ScrollView nunca recebe o Delete
            .onKeyPress(.delete) {
                // Delete na ficha do bundle age no livro selecionado na
                // direita — mesma tecla da lista normal
                guard let id = effectiveItemSelection else { return .ignored }
                deleteItemsConfirm = [id]
                return .handled
            }
        } else {
            List(model.items, selection: $selectedItems) { row in
                ItemRowView(row: row) { f in
                    selectedItems = [row.id]
                    Task { await model.openReader(itemId: row.id, format: f,
                                                  title: row.displayTitle ?? row.remoteName) }
                }
                    .tag(row.id)
                    .contextMenu {
                        let effective = selectedItems.contains(row.id)
                            ? selectedItems : [row.id]
                        let retryable = model.items
                            .filter { effective.contains($0.id) && $0.needsEnrich }
                            .map(\.id)
                        if !retryable.isEmpty {
                            Button {
                                model.enrichSelected(Set(retryable))
                            } label: {
                                Label(retryable.count > 1
                                      ? "Tentar completar dados \(retryable.count) itens"
                                      : "Tentar completar dados",
                                      systemImage: "arrow.triangle.2.circlepath")
                            }
                            // sem isso o menu disparava lote concorrente
                            // com enrichAll da toolbar
                            .disabled(model.isBusy)
                        }
                        Button(role: .destructive) {
                            confirmDelete(effective)
                        } label: {
                            Label(effective.count > 1
                                  ? "Apagar \(effective.count) itens" : "Apagar item",
                                  systemImage: "trash")
                        }
                    }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onKeyPress(.delete) {
                guard !selectedItems.isEmpty else { return .ignored }
                confirmDelete(selectedItems)
                return .handled
            }
            .overlay {
                if model.items.isEmpty && !model.searchText.isEmpty {
                    ContentUnavailableView.search(text: model.searchText)
                } else if model.items.isEmpty {
                    ContentUnavailableView(model.selection == .extras ? "Nenhum item aqui" : "Nenhum livro aqui",
                                           systemImage: "book.closed")
                }
            }
        }
    }

    /// Item efetivo no detalhe: o clicado, ou — com bundle selecionado —
    /// o primeiro livro da lista (o meio já mostra a ficha do bundle).
    /// Se a seleção aponta pra um item fora da lista atual (stale),
    /// cai no primeiro em vez de duplicar a ficha do bundle na direita.
    private var effectiveItemSelection: Int64? {
        if let id = selectedItems.sorted().first,
           model.items.contains(where: { $0.id == id }) { return id }
        if case .purchase = model.selection { return model.items.first?.id }
        if let id = selectedItems.sorted().first { return id }
        return nil
    }

    @ViewBuilder
    private var detailColumn: some View {
        if let r = model.reading {
            ReaderPane(target: r, others: model.readingOthers,
                       onSwitch: { model.reading = $0 },
                       onClose: { model.closeReader() }, db: model.db)
        } else {
            VStack(spacing: 0) {
                if let e = model.readerError {
                    HStack {
                        Label(e, systemImage: "exclamationmark.triangle").foregroundStyle(Palette.accent)
                        Spacer()
                        Button { model.readerError = nil } label: { Image(systemName: "xmark") }
                            .buttonStyle(.borderless)
                    }
                    .font(uiStyle(.callout)).padding(10)
                    Divider()
                }
                detailContent
            }
            .environment(\.themeDecor, false)
        }
    }

    @ViewBuilder
    private var detailContent: some View {
        if model.selection == .works {
            if let wid = selectedWorks.sorted().first,
               let w = model.works.first(where: { $0.id == wid }) {
                WorkDetailView(work: w, model: model) { itemId in
                    pushBack()
                    model.clearFilters()
                    model.selection = .all
                    selectedItems = [itemId]
                }
                .id(w.id) // @State de edicao nao pode vazar pra outra obra
            } else {
                ContentUnavailableView("Selecione uma obra",
                                       systemImage: "square.on.square")
            }
        } else if let id = effectiveItemSelection,
                  let row = model.items.first(where: { $0.id == id }) {
            ItemDetailView(row: row, model: model,
                           onShowWork: { wid in
                               pushBack()
                               model.clearFilters()
                               model.selection = .works
                               selectedWorks = [wid]
                           },
                           onSelectItem: {
                               // a cópia pode ser de OUTRO bundle — sem
                               // voltar pra .all a lista filtrada esconde
                               // o alvo e o detalhe vira placeholder
                               pushBack()
                               model.clearFilters()
                               model.selection = .all
                               selectedItems = [$0]
                           })
            .id(row.id) // @State do detalhe não pode vazar de um item pro outro
        } else if case .purchase = model.selection {
            // bundle sem itens (ou carregando): placeholder — duplicar a
            // ficha do bundle aqui repete o que o meio já mostra
            ContentUnavailableView(
                "Sem itens para mostrar",
                systemImage: "shippingbox",
                description: Text("O bundle selecionado não tem livros carregados."))
        } else if (model.stats?.totalItems ?? 0) == 0 {
            ContentUnavailableView {
                Label("Biblioteca vazia", systemImage: "books.vertical")
            } description: {
                Text("Importe um humble-export.json (script em export-humble.js)\n"
                     + "ou entre no Humble em Ajustes → Contas e clique em Sincronizar.")
            } actions: {
                Button("Importar arquivo…") { showImporter = true }
                    .buttonStyle(.borderedProminent)
            }
        } else {
            // Extras: cupom/jogo/previa — "item", nao "livro"
            ContentUnavailableView(
                model.selection == .extras ? "Selecione um item" : "Selecione um livro",
                systemImage: "book.closed")
        }
    }
}

/// Detalhe de uma compra/bundle — mostra quando um bundle está
/// selecionado na sidebar e nenhum livro específico foi clicado.
struct PurchaseDetailView: View {
    let purchase: PurchaseRow
    let items: [ItemRow]
    var onSelectItem: ((Int64) -> Void)? = nil

    var body: some View {
        ScrollView {
            PurchaseDetailContent(purchase: purchase, items: items,
                                  onSelectItem: onSelectItem).padding()
        }
    }
}

/// Conteúdo do detalhe de compra (sem ScrollView — renderizável headless).
struct PurchaseDetailContent: View {
    let purchase: PurchaseRow
    let items: [ItemRow]
    var busy = false // desabilita "Tentar completar dados" do context menu
    var onSelectItem: ((Int64) -> Void)? = nil
    var onDeleteItem: ((Int64) -> Void)? = nil
    var onEnrichItem: ((Int64) -> Void)? = nil

    private var paid: String? {
        guard let cents = purchase.totalCents else { return nil }
        return (Double(cents) / 100)
            .formatted(.currency(code: purchase.currency ?? "USD"))
    }

    private var formatCounts: [(String, Int)] {
        var c: [String: Int] = [:]
        for it in items {
            for f in it.formats?.split(separator: ",") ?? [] {
                c[String(f), default: 0] += 1
            }
        }
        return c.sorted { $0.value > $1.value }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            // capas do bundle — scroll horizontal: 8 × 62pt estourava a
            // largura útil (~448pt) quando o meio está no mínimo
            let covered = items.filter { $0.cover != nil }
            if !covered.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(covered.prefix(12)) { it in
                            Button {
                                onSelectItem?(it.id)
                            } label: {
                                CoverBadge(
                                    cover: it.cover.flatMap(URL.init(string:)),
                                    format: "book", size: 52)
                            }
                            .buttonStyle(.plain)
                            .help(it.displayTitle ?? it.remoteName)
                        }
                    }
                }
                .frame(height: 80)
            }
            Text(purchase.title).font(rounded(.title2, weight: .bold))
            SectionCard(title: "Compra", icon: "bag") {
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())],
                          spacing: 12) {
                    if let s = purchase.store {
                        MetaField(label: "Loja", value: storeDisplayName(s))
                    }
                    if let d = purchase.purchasedAt {
                        MetaField(label: "Comprado em", value: String(d.prefix(10)))
                    }
                    if let paid {
                        MetaField(label: "Pago", value: paid)
                    }
                    MetaField(label: "Itens", value: "\(purchase.itemCount)")
                }
            }
            SectionCard(title: "Formatos de arquivo", icon: "doc.on.doc") {
                FlowLayout(spacing: 6) {
                    ForEach(formatCounts, id: \.0) { f, n in
                        FormatChip(format: f)
                        Text("×\(n)").font(uiStyle(.caption)).monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }
            }
            SectionCard(title: "Livros (\(items.count))", icon: "books.vertical") {
                ForEach(items) { it in
                    Button {
                        onSelectItem?(it.id)
                    } label: {
                        HStack(spacing: 10) {
                            CoverBadge(cover: it.cover.flatMap(URL.init(string:)),
                                       format: it.formats?.split(separator: ",")
                                           .first.map(String.init) ?? "book",
                                       size: 36)
                            VStack(alignment: .leading, spacing: 2) {
                                FindText(it.displayTitle ?? it.remoteName)
                                    .font(uiStyle(.callout)).lineLimit(1)
                                if let a = it.authors {
                                    FindText(a).font(uiStyle(.caption))
                                        .foregroundStyle(.secondary).lineLimit(1)
                                }
                            }
                            Spacer(minLength: 8)
                            ForEach(it.formats?.split(separator: ",")
                                .map { String($0) } ?? [], id: \.self) {
                                FormatChip(format: $0)
                            }
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .padding(.vertical, 2)
                    // mesmas ações do context menu da lista — a ficha do
                    // bundle não pode perder enriquecer/apagar
                    .contextMenu {
                        if it.needsEnrich {
                            Button {
                                onEnrichItem?(it.id)
                            } label: {
                                Label("Tentar completar dados",
                                      systemImage: "arrow.triangle.2.circlepath")
                            }
                            .disabled(busy) // idem guard do enrichRunning
                        }
                        Button(role: .destructive) {
                            onDeleteItem?(it.id)
                        } label: {
                            Label("Apagar item", systemImage: "trash")
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Nome da loja igual em toda tela (tag da sidebar, rodape do livro,
/// janela de download): antes so a Fanatical tinha tag.
func storeDisplayName(_ store: String) -> String {
    switch store.lowercased() {
    case "humble": "Humble Bundle"
    case "fanatical": "Fanatical"
    case "applebooks": "Apple Books"
    case "googleplay": "Google Play Livros"
    case "casa do codigo": "Casa do Código"
    case "o'reilly": "O'Reilly" // capitalized dava "O'reilly"
    default: store.capitalized
    }
}

/// Loja dos livros da pasta escolhida em Arquivo → Importar pasta de
/// livros, com a contagem antes de importar.
struct FolderImportSheet: View {
    let model: LibraryModel
    let folder: URL
    @Environment(\.dismiss) private var dismiss
    @State private var choice = FolderImport.storeSuggestions[0]
    @State private var other = ""
    @State private var count: (books: Int, files: Int)?
    private static let otherTag = "Outra…"

    private var store: String {
        (choice == Self.otherTag ? other : choice).trimmingCharacters(in: .whitespaces)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Importar pasta de livros").font(.headline)
            Text(folder.path).font(.caption).foregroundStyle(.secondary)
                .lineLimit(1).truncationMode(.middle)
            Picker("Loja", selection: $choice) {
                ForEach(FolderImport.storeSuggestions + [Self.otherTag], id: \.self) { Text($0) }
            }
            if choice == Self.otherTag {
                TextField("Nome da loja", text: $other)
            }
            Text(count.map { "\($0.books) livros em \($0.files) arquivos (PDF, EPUB, MOBI, AZW3, CBZ)" }
                 ?? "Contando arquivos…")
            Text("Arquivos que a biblioteca já conhece não são duplicados; livro com o ISBN de outro já cadastrado vira mais uma cópia dele.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancelar") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Importar") {
                    let s = store
                    dismiss()
                    Task { await model.importFolder(folder, store: s) }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(store.isEmpty || count?.books ?? 0 == 0)
            }
        }
        .padding(20).frame(width: 440)
        .task {
            let f = folder, skip = [model.booksFolder.settings.root]
            let groups = await Task.detached(priority: .utility) { FolderImport.scan(f, skipping: skip) }.value
            count = (groups.count, groups.reduce(0) { $0 + $1.count })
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
                if let store = purchase.store {
                    Text(storeDisplayName(store)).font(rounded(.caption2, weight: .bold))
                        .foregroundStyle(Palette.accent)
                    Text("·")
                }
                Text(String(purchase.purchasedAt?.prefix(10) ?? ""))
                Text("·")
                Text(purchase.itemCount == 1 ? "1 item" : "\(purchase.itemCount) itens").monospacedDigit()
            }
            .font(uiStyle(.caption)).foregroundStyle(.secondary)
        }
    }
}

/// Linha da aba COMPRAS: pedido com quantos bundles e itens vieram nele.
struct OrderRowView: View {
    let order: OrderRow
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(order.title).lineLimit(2)
                .font(rounded(.callout, weight: .medium))
            HStack(spacing: 4) {
                if let store = order.store {
                    Text(storeDisplayName(store)).font(rounded(.caption2, weight: .bold))
                        .foregroundStyle(Palette.accent)
                    Text("·")
                }
                Text(String(order.purchasedAt?.prefix(10) ?? ""))
                if order.purchaseIds.count > 1 {
                    Text("·")
                    Text("\(order.purchaseIds.count) bundles").monospacedDigit()
                }
                Text("·")
                Text(order.itemCount == 1 ? "1 item" : "\(order.itemCount) itens").monospacedDigit()
            }
            .font(uiStyle(.caption)).foregroundStyle(.secondary)
        }
        .help(order.bundleTitles.joined(separator: "\n"))
    }
}

/// Ponto laranja no canto da capa = metadados pendentes (esquelético/sem edição).
extension View {
    @ViewBuilder
    func pendingDot(_ show: Bool) -> some View {
        overlay(alignment: .bottomTrailing) {
            if show {
                Circle()
                    .fill(Palette.accent) // segue o tema (era laranja fixo)
                    .frame(width: 8, height: 8)
                    .overlay(Circle().stroke(Color(nsColor: .windowBackgroundColor),
                                             lineWidth: 1.5))
                    .offset(x: 2, y: 2)
            }
        }
    }
}

/// Linha de obra (dedup) na coluna do meio.
/// Linha de livro — a MESMA nas listas "Todos os livros" e "Livros
/// (Obras)": capa, título, autores, rodapé e chips de formato com a mesma
/// altura. Antes cada lista tinha a sua (chip × menor, autores separados
/// por ", " numa e "; " na outra, linha de autor que sumia) e a coluna
/// parecia mudar de tamanho ao trocar de aba.
struct BookRowLayout: View {
    let cover: String?
    let coverFormat: String
    let pending: Bool
    let title: String
    let subtitle: String?
    let footer: String
    let formats: [String]
    var copies = 1
    /// Clique no chip do formato: abre o arquivo no leitor da direita.
    var onOpenFormat: ((String) -> Void)? = nil

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            CoverBadge(cover: cover.flatMap(URL.init(string:)), format: coverFormat)
                .pendingDot(pending)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(rounded(.callout, weight: .semibold)).lineLimit(2)
                // a linha existe sempre (mesma altura com ou sem autor)
                Text(subtitle ?? "sem autor")
                    .font(uiStyle(.caption))
                    .foregroundStyle(subtitle == nil ? .tertiary : .secondary)
                    .lineLimit(1)
                HStack(spacing: 6) {
                    Text(footer)
                        .font(uiStyle(.caption))
                        .foregroundStyle(.secondary).lineLimit(1)
                        .layoutPriority(-1)
                    Spacer(minLength: 4)
                    ForEach(formats, id: \.self) { f in
                        FormatChip(format: f, action: onOpenFormat.map { open in { open(f) } })
                    }
                    if copies > 1 {
                        FormatChip(format: "×\(copies)")
                            .help("Comprado \(copies) vezes")
                    }
                }
            }
        }
        .padding(.vertical, 3)
    }
}

/// Formatos "pdf,epub" → ordem fixa (a mesma nas duas listas).
func formatList(_ s: String?) -> [String] {
    let order = ["pdf", "epub", "mobi"]
    // "pdf 2" e o 2o PDF do livro, nao um formato: aparece como PDF
    return Set((s ?? "").split(separator: ",").map { LibraryDatabase.baseFormat(String($0)) })
        .sorted { (order.firstIndex(of: $0) ?? 9, $0) < (order.firstIndex(of: $1) ?? 9, $1) }
}

struct WorkRowView: View {
    let work: WorkRow
    var body: some View {
        BookRowLayout(cover: work.cover, coverFormat: "work", pending: work.pending,
                      title: work.title,
                      subtitle: work.authors ?? work.publisher.map(canonicalPublisher) ?? work.series,
                      footer: work.bundles?.replacingOccurrences(of: ",", with: " · ") ?? "",
                      formats: formatList(work.formats), copies: work.copies)
    }
}

/// Linha de livro na coluna do meio: capa + título + autores + bundle/formatos.
struct ItemRowView: View {
    let row: ItemRow
    var onOpenFormat: ((String) -> Void)? = nil

    /// "Bundle · Loja · 2024" — contexto de aquisição na 3a linha.
    private var footer: String {
        let bundle = row.store.map { "\(row.bundle) · \(storeDisplayName($0))" } ?? row.bundle
        return [bundle, row.purchasedAt.map { String($0.prefix(4)) }]
            .compactMap { $0 }.joined(separator: " · ")
    }

    var body: some View {
        let formats = formatList(row.formats)
        BookRowLayout(cover: row.cover, coverFormat: formats.first ?? "book",
                      pending: row.needsEnrich,
                      title: row.displayTitle ?? row.remoteName,
                      subtitle: row.authors ?? row.publisher.map(canonicalPublisher),
                      footer: footer, formats: formats, onOpenFormat: onOpenFormat)
    }
}

/// Uma linha da "Origem dos dados": campo, valor atual (ou "sem dados"), a
/// origem em texto legível com a data, e o que outras fontes disseram.
struct ProvenanceRow: View {
    let p: FieldProvenance

    private var valueText: some View {
        Text(p.value ?? "sem dados")
            .foregroundStyle(p.value == nil ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.primary))
            .textSelection(.enabled)
    }

    @ViewBuilder
    private var originText: some View {
        if let src = p.source {
            Text(LibraryDatabase.sourceLabel(src) + (p.atLabel.map { " · \($0)" } ?? ""))
                .foregroundStyle(src == "desconhecida" ? AnyShapeStyle(Palette.accent) : AnyShapeStyle(.secondary))
                .lineLimit(1)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(p.field).foregroundStyle(.secondary).frame(width: 84, alignment: .leading)
                // origem na mesma linha, a direita, se valor + folga + origem
                // cabem inteiros; senao (sinopse, titulo longo) desce
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: 0) {
                        valueText.lineLimit(1).fixedSize()
                        Spacer(minLength: 24)
                        originText.fixedSize()
                    }
                    VStack(alignment: .leading, spacing: 1) {
                        valueText.lineLimit(3)
                        originText
                    }
                }
            }
            if !p.others.isEmpty {
                Text("Outras fontes: " + p.others.map { "\($0.source) \($0.value)" }.joined(separator: " · "))
                    .foregroundStyle(.tertiary).lineLimit(2)
                    .padding(.leading, 94)
                    .padding(.top, 1)
            }
        }
        .font(uiStyle(.caption))
    }
}

/// Conteúdo do detalhe (sem ScrollView — permite snapshot headless via ImageRenderer).
struct ItemDetailContent: View {
    let row: ItemRow
    let downloads: [Download]
    let edition: EditionInfo?
    var siblings: [CopyRow] = []
    var onShowWork: ((Int64) -> Void)? = nil
    var onSelectItem: ((Int64) -> Void)? = nil
    /// Chip de formato clicavel: abre o arquivo no leitor da direita.
    var onOpenFormat: ((String) -> Void)? = nil
    var onEditEdition: (() -> Void)? = nil
    /// Clique nas estrelas (nil = so mostra, ex.: snapshot).
    var onRate: ((Int?) -> Void)? = nil
    var onRetry: (() -> Void)? = nil
    /// True enquanto um enrich em lote roda — evita retentativa manual
    /// concorrente com a passada global.
    var retryDisabled = false
    /// Escolhe pasta e vincula só os downloads DESTE livro (md5).
    var onLinkItem: (() -> Void)? = nil
    /// Vincula varrendo as pastas com livros configuradas (Ajustes → Geral).
    var onLinkAll: (() -> Void)? = nil
    /// Baixa um arquivo (formato) que ainda nao esta no disco.
    var onDownloadFile: ((String) -> Void)? = nil
    /// Vai para a secao Baixar livros (menu "…" da ficha).
    var onShowBooks: (() -> Void)? = nil
    /// False até o primeiro fetch terminar — senão "Metadados pendentes"
    /// pisca no hero durante o carregamento de um livro completo.
    var loaded = true
    /// Secao Extras: sem metadados/estrelas/Ver obra; titulo "Dados do item".
    var isExtra = false
    /// Valor atual de cada campo + de onde veio + o que as outras fontes disseram.
    var provenance: [FieldProvenance] = []

    private var primaryFormat: String {
        row.formats?.split(separator: ",").first.map(String.init) ?? "book"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
                // hero
                HStack(alignment: .top, spacing: 16) {
                    CoverBadge(cover: edition?.coverURL, format: primaryFormat, size: 140)
                    VStack(alignment: .leading, spacing: 6) {
                        FindText(row.displayTitle ?? row.remoteName)
                            .font(rounded(.title2, weight: .bold))
                        if let s = edition?.subtitle {
                            FindText(s).font(uiStyle(.subheadline)).foregroundStyle(.secondary)
                        }
                        // a linha do autor existe sempre (sem dado: "sem autor")
                        FindText(edition?.authors ?? "sem autor")
                            .font(rounded(.callout, weight: .medium))
                            .foregroundStyle(edition?.authors == nil
                                             ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.primary.opacity(0.75)))
                        FlowLayout(spacing: 6) {
                            ForEach(row.formats?.split(separator: ",")
                                .map { String($0) } ?? [], id: \.self) { f in
                                FormatChip(format: f, action: onOpenFormat.map { open in { open(f) } })
                            }
                            if !isExtra, let wid = edition?.workId, let onShowWork {
                                Button {
                                    onShowWork(wid)
                                } label: {
                                    Label("Ver obra", systemImage: "square.on.square")
                                        .font(uiStyle(.caption, weight: .semibold))
                                }
                                .buttonStyle(.plain).foregroundStyle(Palette.accent)
                                .help("Abre a obra deduplicada — mostra todas as cópias")
                            }
                        }
                        // status simples sob os chips — o porquê detalhado
                        // vai pro log geral, não pro card. descPending
                        // cobre edições completas sem sinopse (a fila de
                        // pendência já as contava, o status não mostrava)
                        // Extras: cupom/jogo nao entram na fila de metadados
                        if !isExtra && loaded && (edition == nil || edition?.isSkeleton == true
                            || edition?.descPending == true) {
                            HStack(spacing: 6) {
                                Label("Metadados pendentes",
                                      systemImage: "clock.arrow.circlepath")
                                    .font(uiStyle(.caption)).foregroundStyle(.secondary)
                                if let onRetry {
                                    Button { onRetry() } label: {
                                        Image(systemName: "arrow.clockwise")
                                            .font(uiStyle(.caption, weight: .semibold))
                                    }
                                    .buttonStyle(.plain)
                                    .foregroundStyle(Palette.accent)
                                    .help("Buscar metadados agora (Google Books + OpenLibrary)")
                                    .disabled(retryDisabled)
                                }
                            }
                        }
                        // estrelas no pe da secao, rente a borda de baixo da
                        // capa, comecando na mesma coluna do chip PDF de cima
                        Spacer(minLength: 0)
                        if !isExtra {
                            StarRating(rating: row.rating, size: 16, onRate: onRate)
                        }
                    }
                    .frame(minHeight: 140 * 1.35, alignment: .top)
                }

                // metadados em grade — "Editar metadados" (com trocar capa
                // dentro) mora no menu "…" do cabeçalho do card
                SectionCard(title: isExtra ? "Dados do item" : "Dados do Livro",
                            icon: "info.circle") {
                    // menu sempre visível (fonte/config vivem aqui) — só
                    // "Editar metadados" depende de haver edição
                    Menu {
                        Button { onEditEdition?() } label: {
                            Label("Editar metadados…",
                                  systemImage: "pencil")
                        }
                        .disabled(edition == nil || onEditEdition == nil)
                        Divider()
                        FontSizeMenuItems()
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .foregroundStyle(.secondary)
                    }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden)
                    .fixedSize()
                } content: {
                    // todos os campos sempre aparecem; sem dado mostram "—"
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())],
                              spacing: 12) {
                        let e = edition
                        MetaField(label: "Autores", value: e?.authors)
                        MetaField(label: "Subtítulo", value: e?.subtitle)
                        // sem editora na edição, a da loja (payee) ocupa o lugar
                        MetaField(label: "Editora",
                                  value: e?.publisher.map(canonicalPublisher)
                                    ?? extrasValue(row.extras, "payee"))
                        MetaField(label: "Publicação", value: e?.pubDate)
                        MetaField(label: "ISBN-13", value: e?.isbn13)
                        MetaField(label: "ISBN-10", value: e?.isbn10)
                        MetaField(label: "Páginas", value: e?.pages.map(String.init))
                        MetaField(label: "Idioma", value: e?.language)
                        // lista de cidades → pais da sede (PublicationPlace)
                        MetaField(label: "Local", value: PublicationPlace.display(
                            place: e?.place,
                            publisher: e?.publisher ?? extrasValue(row.extras, "payee")))
                    }
                    // ebook/impresso alem do par principal, numa linha so
                    if let more = edition?.otherIsbns, !more.isEmpty {
                        MetaField(label: "Outros ISBN", value: more)
                    }
                    if edition == nil {
                        Text("Sem metadados — use Completar dados")
                            .font(uiStyle(.caption)).foregroundStyle(.secondary)
                    }
                }

                if !siblings.isEmpty {
                    SectionCard(title: "Outras cópias", icon: "square.on.square") {
                        ForEach(siblings) { c in
                            // ações alinhadas ao topo da linha — mesma régua
                            // do "⋯" dos cabeçalhos de card
                            HStack(alignment: .top) {
                                VStack(alignment: .leading, spacing: 2) {
                                    FindText(c.remoteName).font(uiStyle(.callout, weight: .medium))
                                    FindText("\(c.bundle) — \(c.purchasedAt?.prefix(10) ?? "")")
                                        .font(uiStyle(.caption)).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if let onSelectItem {
                                    Button {
                                        onSelectItem(c.id)
                                    } label: {
                                        Image(systemName: "arrow.right.circle")
                                    }
                                    .controlSize(.small)
                                    .buttonStyle(.borderless)
                                    .help("Abre esta cópia")
                                }
                            }
                            if c.id != siblings.last?.id { Divider() }
                        }
                    }
                }

                SectionCard(title: "Compra", icon: "bag") {
                    // Bundle fora da grade: títulos longos usavam só
                    // metade do card e quebravam com espaço sobrando
                    MetaField(label: "Bundle", value: row.bundle)
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())],
                              spacing: 12) {
                        if let d = row.purchasedAt {
                            MetaField(label: "Comprado em", value: String(d.prefix(10)))
                        }
                    }
                    if let link = extrasValue(row.extras, "url"),
                       let url = URL(string: link),
                       url.scheme == "https" || url.scheme == "http",
                       let host = url.host?.replacingOccurrences(of: "www.", with: "") {
                        Button {
                            NSWorkspace.shared.open(url)
                        } label: {
                            Label("Ver em \(host)", systemImage: "arrow.up.right.square")
                                .font(uiStyle(.callout))
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(Palette.accent)
                        .padding(.top, 4)
                    }
                }

                if let desc = edition?.description, !desc.isEmpty {
                    SectionCard(title: "Sobre", icon: "text.alignleft") {
                        FindText(HTMLEntities.decode(desc)).font(uiStyle(.callout)).foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                }

                if !downloads.isEmpty {
                    SectionCard(title: "Arquivos", icon: "arrow.down.doc") {
                        // menu sempre visível — as ações de vínculo ficam
                        // cinzas quando tudo já está no disco
                        Menu {
                            if let onLinkItem {
                                Button { onLinkItem() } label: {
                                    Label("Vincular pasta para este livro…",
                                          systemImage: "folder.badge.plus")
                                }
                            }
                            if let onLinkAll {
                                Button { onLinkAll() } label: {
                                    Label("Vincular em pastas configuradas…",
                                          systemImage: "folder.badge.gearshape")
                                }
                            }
                            if let onShowBooks { DownloadShortcut(open: onShowBooks) }
                            Divider()
                            FontSizeMenuItems()
                        } label: {
                            Image(systemName: "ellipsis.circle")
                                .foregroundStyle(.secondary)
                        }
                        .menuStyle(.borderlessButton).menuIndicator(.hidden)
                        .fixedSize()
                        .help("Vincula arquivos locais por md5")
                    } content: {
                        // Grid: chips de largura diferente (pdf/epub/supplement)
                        // desalinhavam icone, Revelar e Abrir de uma linha pra outra
                        FilesGrid(downloads: downloads, onOpenFormat: onOpenFormat,
                                  onDownloadFile: onDownloadFile)
                    }
                }

                if let toc = edition?.toc, !toc.isEmpty {
                    SectionCard(title: "Sumário", icon: "list.bullet") {
                        ForEach(toc.prefix(15), id: \.self) {
                            FindText($0).font(uiStyle(.caption))
                        }
                        if toc.count > 15 {
                            Text("… e mais \(toc.count - 15)")
                                .font(uiStyle(.caption)).foregroundStyle(.secondary)
                        }
                    }
                }

                // fora do padrao da ficha: tipo, serie, assuntos — so o que existe
                let kind = edition?.kind.map { $0 == "print" ? "Físico" : "Digital" }
                let series = edition?.series.flatMap { $0.isEmpty ? nil : $0 }
                let cats = edition?.categories ?? []
                if kind != nil || series != nil || !cats.isEmpty {
                    SectionCard(title: "Dados Complementares", icon: "square.stack.3d.up") {
                        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())],
                                  spacing: 12) {
                            if let kind { MetaField(label: "Tipo", value: kind) }
                            if let series { MetaField(label: "Série", value: series) }
                        }
                        if !cats.isEmpty {
                            FlowLayout(spacing: 6) {
                                ForEach(cats, id: \.self) { cat in
                                    Text(cat)
                                        .font(uiStyle(.caption2, weight: .medium))
                                        .padding(.horizontal, 7).padding(.vertical, 3)
                                        .background(Palette.accent.opacity(0.15), in: .capsule)
                                        .foregroundStyle(Palette.accent)
                                }
                            }
                        }
                    }
                }

                // por ultimo: de onde veio cada dado. Uma linha (a fonte do
                // registro) visivel; o detalhe por campo fica recolhido
                if !provenance.isEmpty || edition?.sourceURL != nil {
                    SectionCard(title: "Origem dos dados", icon: "point.3.connected.trianglepath.dotted") {
                        VStack(alignment: .leading, spacing: 8) {
                            if let src = edition?.sourceURL {
                                Button {
                                    NSWorkspace.shared.open(src)
                                } label: {
                                    Label("Fonte: \(edition?.sourceName ?? "externa")",
                                          systemImage: "arrow.up.right.square")
                                        .font(uiStyle(.callout))
                                }
                                .buttonStyle(.plain).foregroundStyle(Palette.accent)
                                .help("Abre o registro que originou estes metadados")
                            } else if let first = provenance.first {
                                ProvenanceRow(p: first)
                            }
                            let rest = edition?.sourceURL != nil ? provenance : Array(provenance.dropFirst())
                            if !rest.isEmpty {
                                DisclosureGroup("Origem dos campos") {
                                    VStack(alignment: .leading, spacing: 8) {
                                        ForEach(rest) { p in ProvenanceRow(p: p) }
                                    }
                                    .padding(.top, 6)
                                }
                                .font(uiStyle(.callout))
                            }
                        }
                    }
                }

            }
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct ItemDetailView: View {
    @Environment(\.openWindow) private var openWindow
    let row: ItemRow
    var model: LibraryModel
    var onShowWork: ((Int64) -> Void)? = nil
    var onSelectItem: ((Int64) -> Void)? = nil
    @State private var downloads: [Download] = []
    @State private var edition: EditionInfo?
    @State private var siblings: [CopyRow] = []
    @State private var provenance: [FieldProvenance] = []
    @State private var loaded = false
    @State private var editEdition = false
    @State private var coverVersions: [EditionCover] = []

    /// Escolhe pasta e vincula os arquivos deste livro (onlyItem) — o
    /// refresh do card Arquivos vem depois da varredura terminar.
    private func pickAndLink(onlyItem: Bool) {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.prompt = "Vincular"
        guard p.runModal() == .OK, let url = p.url else { return }
        Task {
            await model.linkLocalFolder(url, onlyItem: onlyItem ? row.id : nil)
            downloads = await model.read("arquivos do livro") { try await model.db?.downloads(itemId: row.id) } ?? []
        }
    }

    var body: some View {
        ScrollView {
            ItemDetailContent(row: row, downloads: downloads, edition: edition,
                              siblings: siblings,
                              onShowWork: onShowWork, onSelectItem: onSelectItem,
                              onOpenFormat: { f in
                                  Task { await model.openReader(itemId: row.id, format: f,
                                                                title: row.displayTitle ?? row.remoteName) }
                              },
                              onEditEdition: { editEdition = true },
                              onRate: { r in Task { await model.setRating(itemId: row.id, r) } },
                              onRetry: {
                                  Task {
                                      // nil = erro real (o alerta de
                                      // falha já foi exibido — não
                                      // sobrescrever com "Sem resultado")
                                      guard let ok = await model
                                          .enrichItem(row.id) else { return }
                                      edition = await model.read("edição do livro") { try await model.db?.editionInfo(itemId: row.id) }
                                      if !ok {
                                          Log.write("enrich",
                                              "item \(row.id) '\(row.remoteName)': "
                                              + "sem match em GB/OL — fica pendente")
                                          model.alertTitle = "Completar dados"
                                          model.alertMessage =
                                              "Sem resultado ainda — as fontes "
                                              + "externas não indexaram este título."
                                      }
                                  }
                              },
                              retryDisabled: model.enrichBusy,
                              onLinkItem: { pickAndLink(onlyItem: true) },
                              onLinkAll: {
                                  Task {
                                      await model.linkConfiguredFolders()
                                      downloads = await model.read("arquivos do livro") { try await model.db?.downloads(itemId: row.id) } ?? []
                                  }
                              },
                              onDownloadFile: { format in
                                  model.booksFolder.startOne(model.db, item: row.id, format: format)
                                  model.showBooks(items: [row.id]) // progresso e resultado ficam la
                              },
                              onShowBooks: { model.showBooks(items: [row.id]) },
                              loaded: loaded,
                              isExtra: model.selection == .extras,
                              provenance: provenance)
                .padding()
        }
        .sheet(isPresented: $editEdition) {
            // edição sem id (teórico) não recebe `?? 0` — escrever na
            // edição 0 é pior que falhar
            if let e = edition, let eid = e.id {
                EditEditionSheet(edition: e,
                    onChangeCover: { data in
                        await model.setCover(eid, imageData: data)
                        let vs = await model.coverVersions(eid)
                        coverVersions = vs
                        edition = await model.read("edição do livro") { try await model.db?.editionInfo(itemId: row.id) }
                        return vs
                    },
                    coverVersions: coverVersions,
                    onSelectCover: { url in
                        await model.selectCover(eid, url: url)
                        let vs = await model.coverVersions(eid)
                        edition = await model.read("edição do livro") { try await model.db?.editionInfo(itemId: row.id) }
                        return vs
                    },
                    // botao "Do arquivo…" so aparece com arquivo vinculado
                    onExtractCover: downloads.contains(where: {
                        $0.localPath != nil }) ? {
                            _ = await model.extractCover(eid)
                            let vs = await model.coverVersions(eid)
                            edition = await model.read("edição do livro") { try await model.db?.editionInfo(itemId: row.id) }
                            return vs
                        } : nil) { pub, date, i13, i10, pg, pl, lang, kd in
                    Task {
                        await model.updateEdition(
                            eid, publisher: pub, pubDate: date,
                            isbn13: i13, isbn10: i10, pages: pg,
                            place: pl, language: lang, kind: kd)
                        edition = await model.read("edição do livro") { try await model.db?.editionInfo(itemId: row.id) }
                    }
                }
            }
        }
        // id inclui dataVersion: enrich em lote/sync mudam o banco sem
        // trocar row.id — sem a versão o detalhe ficava desatualizado
        .task(id: "\(row.id)-\(model.dataVersion)") {
            loaded = false
            let db = model.db
            let dl = await model.read("arquivos do livro") { try await db?.downloads(itemId: row.id) } ?? []
            guard !Task.isCancelled else { return }
            downloads = dl
            let ed = await model.read("edição do livro") { try await db?.editionInfo(itemId: row.id) }
            guard !Task.isCancelled else { return }
            edition = ed
            if let eid = edition?.id {
                coverVersions = await model.read("capas") { try await db?.editionCovers(eid) } ?? []
                guard !Task.isCancelled else { return }
            } else {
                coverVersions = []
            }
            if let wid = edition?.workId {
                let sibs = (await model.read("outras cópias") { try await db?.copiesOfWork(wid) } ?? [])
                    .filter { $0.id != row.id }
                guard !Task.isCancelled else { return }
                siblings = sibs
            } else {
                siblings = []
            }
            let prov = await model.read("origem dos dados") { try await db?.provenance(itemId: row.id) } ?? []
            guard !Task.isCancelled else { return }
            provenance = prov
            loaded = true
        }
    }
}

/// Sheet de edição manual dos metadados da edição.
struct EditEditionSheet: View {
    let edition: EditionInfo
    /// Troca de capa mora aqui dentro — era um botão solto no card.
    /// Devolve a lista atualizada pra o sheet marcar a nova como atual.
    var onChangeCover: ((Data) async -> [EditionCover])? = nil
    /// Versões registradas da capa (google/OL/editora/arquivo/manual) —
    /// callbacks devolvem a lista atualizada pra refletir a seleção.
    var coverVersions: [EditionCover] = []
    var onSelectCover: ((String) async -> [EditionCover])? = nil
    var onExtractCover: (() async -> [EditionCover])? = nil
    var onSave: (String, String, String, String, Int?, String, String, String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var pickCover = false
    @State private var versions: [EditionCover] = []

    @State private var publisher = ""
    @State private var pubDate = ""
    @State private var isbn13 = ""
    @State private var isbn10 = ""
    @State private var pages = ""
    @State private var place = ""
    @State private var language = ""
    @State private var kind = "digital"

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Editar edição")
                .font(rounded(.title3, weight: .bold))
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                GridRow {
                    Text("Editora").foregroundStyle(.secondary)
                    TextField("", text: $publisher).textFieldStyle(.roundedBorder)
                }
                GridRow {
                    Text("Publicação").foregroundStyle(.secondary)
                    TextField("2024 ou 2024-03", text: $pubDate)
                        .textFieldStyle(.roundedBorder)
                }
                GridRow {
                    Text("ISBN-13").foregroundStyle(.secondary)
                    TextField("", text: $isbn13).textFieldStyle(.roundedBorder)
                }
                GridRow {
                    Text("ISBN-10").foregroundStyle(.secondary)
                    TextField("", text: $isbn10).textFieldStyle(.roundedBorder)
                }
                GridRow {
                    Text("Páginas").foregroundStyle(.secondary)
                    TextField("", text: $pages).textFieldStyle(.roundedBorder)
                        .frame(width: 90)
                }
                GridRow {
                    Text("Local").foregroundStyle(.secondary)
                    TextField("Nova York…", text: $place)
                        .textFieldStyle(.roundedBorder)
                }
                GridRow {
                    Text("Idioma").foregroundStyle(.secondary)
                    TextField("eng, por…", text: $language)
                        .textFieldStyle(.roundedBorder).frame(width: 90)
                }
                GridRow {
                    Text("Tipo").foregroundStyle(.secondary)
                    Picker("", selection: $kind) {
                        Text("Digital").tag("digital")
                        Text("Físico").tag("print")
                    }
                    .pickerStyle(.segmented)
                }
            }
            Text("Campos vazios viram em branco — exceto ISBN, que mantém "
                 + "o valor atual. Vale pra corrigir metadados errados "
                 + "vindos da fonte externa.")
                .font(uiStyle(.caption)).foregroundStyle(.secondary)
            // mesma regra do updateEdition: o campo só aceita o
            // comprimento dele — ISBN-10 válido no campo do 13 também
            // é ignorado, então o aviso cobre os dois casos
            if !isbn13.isEmpty,
               LibraryDatabase.normalizeISBN(isbn13)?.count != 13 {
                Label("ISBN-13 inválido — será ignorado ao salvar",
                      systemImage: "exclamationmark.triangle")
                    .font(uiStyle(.caption)).foregroundStyle(Palette.accent)
            }
            if !isbn10.isEmpty,
               LibraryDatabase.normalizeISBN(isbn10)?.count != 10 {
                Label("ISBN-10 inválido — será ignorado ao salvar",
                      systemImage: "exclamationmark.triangle")
                    .font(uiStyle(.caption)).foregroundStyle(Palette.accent)
            }
            // data aceita: ano, ano-mês ou completa — texto solto quebrava
            // ordenação/filtragem por ano sem aviso
            if !pubDate.isEmpty, !pubDateIsValid(pubDate) {
                Label("Data inválida — use 2024, 2024-03 ou 2024-03-15",
                      systemImage: "exclamationmark.triangle")
                    .font(uiStyle(.caption)).foregroundStyle(Palette.accent)
            }
            if onChangeCover != nil {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 10) {
                        CoverBadge(cover: edition.coverURL,
                                   format: "book", size: 44)
                        Button("Trocar capa…") { pickCover = true }
                            .controlSize(.small)
                        if let onExtractCover {
                            Button("Do arquivo…") {
                                Task {
                                    versions = await onExtractCover()
                                }
                            }
                            .controlSize(.small)
                            .help("Extrai a capa embutida no EPUB/PDF "
                                  + "vinculado")
                        }
                        Spacer()
                    }
                    // todas as fontes ficam — escolher outra nao apaga
                    // a anterior; voltar e um clique
                    if !versions.isEmpty {
                        Text("Versões da capa")
                            .font(uiStyle(.caption)).foregroundStyle(.secondary)
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(alignment: .top, spacing: 10) {
                                ForEach(versions) { v in
                                    Button {
                                        guard !v.selected else { return }
                                        Task {
                                            if let vs = await onSelectCover?(v.url) {
                                                versions = vs
                                            }
                                        }
                                    } label: {
                                        VStack(spacing: 3) {
                                            CoverBadge(cover: URL(string: v.url),
                                                       format: "book", size: 40)
                                                .overlay(
                                                    RoundedRectangle(cornerRadius: 9)
                                                        .stroke(v.selected
                                                                ? Palette.accent
                                                                : .clear,
                                                                lineWidth: 2))
                                            Text(v.sourceLabel)
                                                .font(uiStyle(.caption2))
                                                .foregroundStyle(.secondary)
                                            if v.selected {
                                                Text("atual")
                                                    .font(uiStyle(.caption2))
                                                    .foregroundStyle(Palette.accent)
                                            }
                                        }
                                    }
                                    .buttonStyle(.plain)
                                    .help(v.cached ? v.url
                                          : v.url + " (não baixada)")
                                }
                            }
                        }
                    }
                }
            }
            HStack {
                Spacer()
                Button("Cancelar") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Salvar") {
                    onSave(publisher, pubDate, isbn13, isbn10,
                           Int(pages), place, language, kind)
                    dismiss()
                }
                .disabled((!pages.isEmpty && Int(pages) == nil)
                          || (!pubDate.isEmpty && !pubDateIsValid(pubDate)))
                .buttonStyle(.borderedProminent).tint(Palette.accent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding()
        .frame(width: 400)
        .fileImporter(isPresented: $pickCover, allowedContentTypes: [.image]) {
            if case .success(let url) = $0,
               let data = try? Data(contentsOf: url) {
                Task {
                    if let vs = await onChangeCover?(data) {
                        versions = vs
                    }
                }
            }
        }
        .onAppear {
            publisher = edition.publisher ?? ""
            pubDate = edition.pubDate ?? ""
            isbn13 = edition.isbn13 ?? ""
            isbn10 = edition.isbn10 ?? ""
            pages = edition.pages.map(String.init) ?? ""
            place = edition.place ?? ""
            language = edition.language ?? ""
            kind = edition.kind == "print" ? "print" : "digital"
            versions = coverVersions
        }
    }
}

/// Sheet de adicionar livro manualmente — loja "manual", até físico.
struct AddBookSheet: View {
    var model: LibraryModel
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var authors = ""
    @State private var publisher = ""
    @State private var isbn13 = ""
    @State private var pubDate = ""
    @State private var kind = "digital"
    @State private var format = ""

    private static let formats = ["", "pdf", "epub", "mobi", "azw3", "cbz", "cbr",
                                  "audiobook", "zip"]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Adicionar livro")
                .font(rounded(.title3, weight: .bold))
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                GridRow {
                    Text("Título").foregroundStyle(.secondary)
                    TextField("obrigatório", text: $title)
                        .textFieldStyle(.roundedBorder)
                }
                GridRow {
                    Text("Autores").foregroundStyle(.secondary)
                    TextField("separados por ;", text: $authors)
                        .textFieldStyle(.roundedBorder)
                }
                GridRow {
                    Text("Editora").foregroundStyle(.secondary)
                    TextField("", text: $publisher)
                        .textFieldStyle(.roundedBorder)
                }
                GridRow {
                    // aceita 10 ou 13 — o apply() roteia pelo tamanho
                    Text("ISBN").foregroundStyle(.secondary)
                    TextField("", text: $isbn13)
                        .textFieldStyle(.roundedBorder)
                }
                GridRow {
                    Text("Publicação").foregroundStyle(.secondary)
                    TextField("2024 ou 2024-03", text: $pubDate)
                        .textFieldStyle(.roundedBorder)
                }
                GridRow {
                    Text("Tipo").foregroundStyle(.secondary)
                    Picker("", selection: $kind) {
                        Text("Digital").tag("digital")
                        Text("Físico").tag("print")
                    }
                    .pickerStyle(.segmented)
                }
                if kind == "digital" {
                    GridRow {
                        Text("Formato").foregroundStyle(.secondary)
                        Picker("", selection: $format) {
                            Text("nenhum").tag("")
                            ForEach(Self.formats.dropFirst(), id: \.self) {
                                Text($0.uppercased()).tag($0)
                            }
                        }
                        .labelsHidden()
                    }
                }
            }
            Text("Entra como compra na loja \"manual\" — aparece na sidebar, "
                 + "exporta em CSV e pode ser apagado como qualquer compra.")
                .font(uiStyle(.caption)).foregroundStyle(.secondary)
            if !isbn13.isEmpty, LibraryDatabase.normalizeISBN(isbn13) == nil {
                Label("ISBN inválido — será ignorado ao salvar",
                      systemImage: "exclamationmark.triangle")
                    .font(uiStyle(.caption)).foregroundStyle(Palette.accent)
            }
            // mesma regra do EditEditionSheet — texto solto grava cru e
            // some do filtro/ordenação por ano sem aviso
            if !pubDate.isEmpty, !pubDateIsValid(pubDate) {
                Label("Data inválida — use 2024, 2024-03 ou 2024-03-15",
                      systemImage: "exclamationmark.triangle")
                    .font(uiStyle(.caption)).foregroundStyle(Palette.accent)
            }
            HStack {
                Spacer()
                Button("Cancelar") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Adicionar") {
                    Task {
                        await model.addManualBook(
                            title: title,
                            authors: authors.split(separator: ";")
                                .map { $0.trimmingCharacters(in: .whitespaces) }
                                .filter { !$0.isEmpty },
                            publisher: publisher.isEmpty ? nil : publisher,
                            isbn13: isbn13.isEmpty ? nil : isbn13,
                            pubDate: pubDate.isEmpty ? nil : pubDate,
                            kind: kind,
                            format: format.isEmpty ? nil : format)
                        dismiss()
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(Palette.accent)
                .keyboardShortcut(.defaultAction)
                .disabled(title.trimmingCharacters(in: .whitespaces).isEmpty
                          || (!pubDate.isEmpty && !pubDateIsValid(pubDate)))
            }
        }
        .padding()
        .frame(width: 400)
    }
}

/// Chips que quebram de linha quando estouram a largura (ex.: categorias).
struct FlowLayout: Layout {
    var spacing: CGFloat = 6
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews,
                      cache: inout ()) -> CGSize {
        var w: CGFloat = 0, h: CGFloat = 0, rowH: CGFloat = 0
        let maxW = proposal.width ?? .infinity
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if w > 0, w + s.width > maxW { w = 0; h += rowH + spacing; rowH = 0 }
            w += s.width + spacing
            rowH = max(rowH, s.height)
        }
        return CGSize(width: proposal.width ?? w, height: h + rowH)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize,
                       subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowH: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x > bounds.minX, x + s.width > bounds.maxX {
                x = bounds.minX; y += rowH + spacing; rowH = 0
            }
            v.place(at: CGPoint(x: x, y: y), proposal: .init(s))
            x += s.width + spacing
            rowH = max(rowH, s.height)
        }
    }
}
