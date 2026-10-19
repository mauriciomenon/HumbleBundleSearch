import SwiftUI
import AppKit
import LibraryCore

/// Ajustes em abas, cobrindo o que o app faz: aparencia, conta do Humble,
/// metadados, downloads/organizacao, leitor, automacao e copias. As abas
/// de download e leitor editam os MESMOS valores das janelas (nada de
/// copia de configuracao que diverge).
struct SettingsView: View {
    @Bindable var model: LibraryModel

    var body: some View {
        // aba controlada pelo model: o botao direito na Home abre na "home"
        TabView(selection: $model.settingsTab) {
            GeneralSettings(model: model)
                .tabItem { Label("Geral", systemImage: "gearshape") }.tag("geral")
            HomeSettings(model: model)
                .tabItem { Label("Home", systemImage: "house") }.tag("home")
            HumbleAccountSettings(model: model)
                .tabItem { Label("Contas", systemImage: "person.crop.circle") }.tag("contas")
            MetadataSettings()
                .tabItem { Label("Metadados", systemImage: "text.book.closed") }.tag("metadados")
            DownloadSettingsTab(folder: model.booksFolder)
                .tabItem { Label("Downloads", systemImage: "arrow.down.circle") }.tag("downloads")
            ReaderSettings()
                .tabItem { Label("Leitor", systemImage: "book") }.tag("leitor")
            AutomationSettings()
                .tabItem { Label("Automação", systemImage: "clock.arrow.2.circlepath") }.tag("automacao")
            BackupSettings(model: model)
                .tabItem { Label("Backups", systemImage: "externaldrive.badge.timemachine") }.tag("copias")
        }
        .frame(width: 680, height: 620)
    }
}

/// Ordem das capas da Home. Vale na hora: a Home atras dos Ajustes ja
/// reordena enquanto voce escolhe.
private struct HomeSettings: View {
    @Bindable var model: LibraryModel
    /// O mesmo valor dos botoes − + ↺ da Home: mexer aqui ou la da no mesmo.
    @Pref("homeZoom") private var zoom = 1.0

    var body: some View {
        Form {
            Section("Ordem") {
                Picker("Ordenar as capas por", selection: $model.homeSort) {
                    Text("Título").tag(LibraryDatabase.ItemSort.title)
                    Text("Autor").tag(LibraryDatabase.ItemSort.author)
                    Text("Editora").tag(LibraryDatabase.ItemSort.publisher)
                    Text("Ano de publicação").tag(LibraryDatabase.ItemSort.pubYear)
                    Text("Compra recente").tag(LibraryDatabase.ItemSort.recent)
                    Text("Cópias").tag(LibraryDatabase.ItemSort.copies)
                    Text("Avaliação").tag(LibraryDatabase.ItemSort.rating)
                }
                Toggle("Ordem invertida", isOn: $model.homeReversed)
                Hint("Só a Home. A ordem da lista fica em Geral → Lista e busca.")
            }
            Section("Organização") {
                Picker("Agrupar as capas por", selection: $model.homeGroup) {
                    ForEach(HomeGroup.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Hint("Separa a Home em blocos com título (ex.: uma loja por bloco).")
            }
            Section("Filtros da Home") {
                Picker("Avaliação", selection: $model.homeMinRating) {
                    Text("Todas").tag(Int?.none)
                    ForEach([5, 4, 3, 2, 1], id: \.self) { n in
                        Text(String(repeating: "★", count: n) + (n < 5 ? " ou mais" : "")).tag(Int?(n))
                    }
                    Text("Sem avaliação").tag(Int?(0))
                }
                Picker("Loja", selection: $model.homeStore) {
                    Text("Todas").tag(String?.none)
                    ForEach(model.stores, id: \.self) { Text(storeDisplayName($0)).tag(String?($0)) }
                }
                Toggle("Só livros que abrem no leitor (PDF ou EPUB)", isOn: $model.homeReadableOnly)
                Toggle("Mostrar cada cópia", isOn: $model.homeAllCopies)
                Hint("Desligado, o mesmo livro comprado em bundles diferentes aparece uma vez só.")
            }
            Section("Tamanho das capas") {
                HStack {
                    Slider(value: $zoom, in: 0.5...2, step: 0.1) {
                        Text("Tamanho")
                    } minimumValueLabel: {
                        Image(systemName: "minus")
                    } maximumValueLabel: {
                        Image(systemName: "plus")
                    }
                    Text("\(Int((zoom * 100).rounded()))%").monospacedDigit()
                        .frame(width: 48, alignment: .trailing)
                }
                Hint("O mesmo dos botões − e + da Home. 100% = 6 colunas e 4 linhas na janela cheia.")
            }
            Section {
                HStack {
                    Spacer()
                    Button("Restaurar padrão da Home") { model.resetHome() }
                }
            }
        }
        .formStyle(.grouped)
    }
}

/// Explicacao curta abaixo de um controle.
struct Hint: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View { Text(text).font(uiStyle(.caption)).foregroundStyle(.secondary) }
}

private struct GeneralSettings: View {
    @Bindable var model: LibraryModel
    @Pref("appearance") var appearance = 0
    @Pref("appTheme") var appTheme = AppTheme.padrao.rawValue
    @Pref("uiFontSize") var fontStep = 0
    @Pref("search.history") private var history: [String] = []
    @State private var language = AppLanguage.selected(
        inAppDomain: Bundle.main.bundleIdentifier.flatMap {
            UserDefaults.standard.persistentDomain(forName: $0) })
    @State private var languageChanged = false

    /// Abre uma instancia nova e fecha esta: o idioma so e lido na abertura.
    private func relaunch() {
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: cfg) { _, error in
            DispatchQueue.main.async {
                if let error { Log.write("app", "reabrir falhou: \(error)") }
                else { NSApp.terminate(nil) }
            }
        }
    }
    @State private var folders: [String] = []

    var body: some View {
        Form {
            Section("Aparência") {
                Picker("Modo", selection: $appearance) {
                    Text("Sistema").tag(0); Text("Claro").tag(1); Text("Escuro").tag(2)
                }
                Picker("Cor do tema", selection: $appTheme) {
                    ForEach(AppTheme.allCases) { t in
                        HStack { Circle().fill(t.accent).frame(width: 10, height: 10); Text(t.name) }
                            .tag(t.rawValue)
                    }
                }
                Picker("Tamanho do texto", selection: $fontStep) {
                    Text("Bem menor").tag(-2); Text("Menor").tag(-1); Text("Padrão").tag(0)
                    Text("Maior").tag(1); Text("Bem maior").tag(2)
                }
            }
            Section("Idioma") {
                Picker("Idioma do app", selection: $language) {
                    ForEach(AppLanguage.allCases) { Text($0.title).tag($0) }
                }
                .onChange(of: language) { _, l in
                    AppLanguage.apply(l, to: .standard)
                    languageChanged = true
                }
                HStack {
                    Hint("Vale ao reabrir o app. Por enquanto muda os menus do sistema; os textos do app ainda estão só em português.")
                    if languageChanged {
                        Spacer()
                        Button("Reabrir agora", action: relaunch)
                    }
                }
            }
            // opcoes que so existiam espalhadas (menu Exibição, barra de
            // busca, Pesquisa): mesmos valores, nada duplicado
            Section("Lista e busca") {
                Picker("Ordenar por", selection: $model.sortMode) {
                    Text("Título").tag(LibraryDatabase.ItemSort.title)
                    Text("Autor").tag(LibraryDatabase.ItemSort.author)
                    Text("Editora").tag(LibraryDatabase.ItemSort.publisher)
                    Text("Ano de publicação").tag(LibraryDatabase.ItemSort.pubYear)
                    Text("Compra recente").tag(LibraryDatabase.ItemSort.recent)
                    Text("Cópias").tag(LibraryDatabase.ItemSort.copies)
                    Text("Avaliação").tag(LibraryDatabase.ItemSort.rating)
                }
                HStack {
                    Text("Proporção das colunas")
                    Spacer()
                    Button("Restaurar") { model.uiCommand = .resetColumns }
                }
                HStack {
                    Text("Histórico de busca (\(history.count))")
                    Spacer()
                    Button("Limpar", role: .destructive) { history = [] }
                        .disabled(history.isEmpty)
                }
                Hint("As buscas recentes aparecem no relógio da barra de busca e com ↑/↓.")
                let names = model.savedSearches.keys.sorted {
                    $0.localizedStandardCompare($1) == .orderedAscending
                }
                if names.isEmpty {
                    Text("Nenhuma pesquisa salva").foregroundStyle(.secondary)
                } else {
                    ForEach(names, id: \.self) { n in
                        HStack {
                            Image(systemName: "bookmark")
                            Text(n)
                            Spacer()
                            Button { model.savedSearches[n] = nil } label: {
                                Image(systemName: "minus.circle")
                            }
                            .buttonStyle(.borderless).help("Apagar esta pesquisa salva")
                        }
                    }
                }
                Hint("Pesquisas salvas são criadas na seção Pesquisa.")
            }
            Section("Pastas com livros") {
                // a pasta de download e onde o app guarda os livros: sempre
                // conhecida, mostrada aqui (muda em Downloads)
                HStack {
                    Image(systemName: "folder.fill").foregroundStyle(Palette.accent)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(model.booksFolder.settings.root).lineLimit(1).truncationMode(.middle)
                        Hint("Pasta de download: os livros baixados ficam aqui (muda na aba Downloads).")
                    }
                    Spacer()
                    Button("Mostrar") {
                        NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: model.booksFolder.settings.root)
                    }
                }
                ForEach(folders, id: \.self) { path in
                    HStack {
                        Image(systemName: "folder")
                        Text(path).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Button { SearchFolders.remove(path); folders = SearchFolders.all } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.borderless).help("Tirar da lista (não apaga nada)")
                    }
                }
                HStack {
                    Button("Adicionar pasta…", action: pickFolder)
                    Button("Reconhecer arquivos agora") { Task { await model.linkConfiguredFolders() } }
                        .disabled(folders.isEmpty)
                }
                Hint("Outras pastas onde você já tem livros (torrents, downloads antigos), quantas quiser. O app reconhece cada arquivo pelo conteúdo, mesmo com outro nome, e não baixa de novo.")
            }
        }
        .formStyle(.grouped)
        .onAppear { folders = SearchFolders.all }
    }

    private func pickFolder() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true; p.canChooseFiles = false
        if p.runModal() == .OK, let url = p.url { _ = SearchFolders.add(url.path); folders = SearchFolders.all }
    }
}

private struct AutomationSettings: View {
    @State private var agentOn = AgentStatus.shared.on
    @State private var agentError: String?
    @Pref("auto.fetchCoversOnDisplay") private var coversOnDisplay = true
    @Pref("auto.enrichSurvivesQuit") private var enrichSurvives = true

    var body: some View {
        // TUDO que roda sem clique explicito fica aqui, com liga/desliga
        Form {
            Section("Rodar sozinho") {
                Toggle("Sincronizar compras e completar dados faltantes todo dia às 09:00 (app fechado)", isOn: $agentOn)
                    .onChange(of: agentOn) { _, on in
                        do {
                            if on { try SyncAgent.install() } else { try SyncAgent.uninstall() }
                            agentError = nil
                        } catch { agentError = error.localizedDescription }
                        AgentStatus.shared.refresh()
                        if agentOn != AgentStatus.shared.on { agentOn = AgentStatus.shared.on }
                    }
                if let agentError { Text(agentError).font(uiStyle(.caption)).foregroundStyle(.red) }
                Hint("Baixa compras novas do Humble e busca metadados só dos livros pendentes.")
                Toggle("Continuar completando dados depois de fechar o app", isOn: $enrichSurvives)
                Toggle("Buscar na internet a capa de livro que ainda não tem nenhuma guardada", isOn: $coversOnDisplay)
                Hint("As capas ficam guardadas na própria biblioteca e a lista as mostra sem usar a internet. Esta opção só age quando um livro aparece sem capa guardada: busca uma vez e guarda. Desligada, só “Completar dados” busca capas.")
            }
            Section("Registros") {
                HStack {
                    Button("Registro de atividade no Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([Log.url])
                    }
                    Button("Dados do app no Finder") {
                        if let u = try? LibraryDatabase.defaultURL() {
                            NSWorkspace.shared.activateFileViewerSelecting([u])
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }
}

/// Data/hora fixa em pt-BR ("16/10/2026 21:05"), independente do idioma do sistema.
fileprivate func ptBRDateTime(_ date: Date) -> String {
    date.formatted(Date.FormatStyle(date: .numeric, time: .shortened).locale(Locale(identifier: "pt_BR")))
}

private struct BackupSettings: View {
    let model: LibraryModel
    @State private var list: [BackupFile] = []
    @State private var restore: BackupFile?
    @State private var delete: BackupFile?
    @Pref(BackupPrefs.fullEveryDaysKey) private var fullEveryDays = 7
    @Pref(BackupPrefs.keepFullKey) private var keepFull = 2
    @Pref(BackupPrefs.keepDailyKey) private var keepDaily = 14
    @Pref(BackupPrefs.keepSafetyKey) private var keepSafety = 3
    @Pref(BackupPrefs.maxGBKey) private var maxGB = 3
    @Pref(BackupPrefs.minFullKey) private var minFull = 1

    private func size(_ n: Int64) -> String { ByteCountFormatter.string(fromByteCount: n, countStyle: .file) }

    var body: some View {
        let usage = model.backupUsage
        Form {
            if usage.overLimit {
                Section {
                    Label("Os backups ocupam \(size(usage.total)), acima do limite de \(size(usage.limit)). Os mais antigos saem quando o próximo backup for gravado (em até \(fullEveryDays) dias); para liberar espaço agora, apague backups aqui.",
                          systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                }
            }
            Section("Quantas cópias guardar") {
                Stepper("Cópia completa (com capas) a cada \(fullEveryDays) dias",
                        value: $fullEveryDays, in: 1...60)
                Stepper("Guardar \(keepFull) cópias completas", value: $keepFull, in: 1...10)
                Stepper("Guardar \(keepDaily) cópias diárias (sem capas)", value: $keepDaily, in: 1...90)
                Stepper("Guardar \(keepSafety) cópias de segurança de cada tipo",
                        value: $keepSafety, in: 2...10)
                Hint("A diária guarda só o catálogo (livros, compras, notas) e só é feita se algo mudou; a completa inclui as capas. Restaurar uma diária mantém as capas atuais. Cópias a mais saem na próxima cópia diária.")
                Stepper("Tamanho máximo das cópias: \(maxGB) GB", value: $maxGB, in: 1...50)
                Stepper(minFull == 1 ? "Manter pelo menos 1 cópia completa"
                                     : "Manter pelo menos \(minFull) cópias completas",
                        value: $minFull, in: 1...max(1, keepFull))
                Hint("Passou do limite, as cópias mais antigas saem quando a próxima cópia for gravada: a diária só é gravada se o catálogo mudou, e a completa vem em até \(fullEveryDays) dias. Saem primeiro as de segurança, depois as diárias, depois as completas além do mínimo. A completa mais recente nunca sai; se ainda assim não couber, o app avisa.")
            }
            Section {
                if list.isEmpty { Hint("Nenhuma cópia ainda. A primeira é feita ao abrir o app.") }
                ForEach(list) { b in
                    HStack {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(b.kind)
                            Text(ptBRDateTime(b.date) + " · " + size(b.bytes))
                                .font(uiStyle(.caption)).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Restaurar…") { restore = b }
                            .disabled(model.isBusy || model.enrichBusy || model.isbnAuditRunning || model.restoring)
                        Button(role: .destructive) { delete = b } label: { Image(systemName: "trash") }
                            .help("Apagar esta cópia")
                    }
                }
            } header: {
                Text("Backups da biblioteca · \(list.count) · \(size(list.reduce(0) { $0 + $1.bytes }))")
            } footer: {
                Hint("Completa a cada \(fullEveryDays) dias (as \(keepFull) mais recentes); diária leve sem capas se o catálogo mudou (as \(keepDaily) mais recentes e a primeira de cada um dos últimos 6 meses); cópias de segurança antes de atualizar o banco, busca de dados ou restauração (as \(keepSafety) mais recentes de cada tipo). Acima de \(maxGB) GB, as mais antigas saem antes desses números. Toda busca de dados é conferida no fim e desfeita se perder dado bom.")
            }
        }
        .formStyle(.grouped)
        .onAppear { list = model.backups() }
        .onChange(of: maxGB) { model.refreshBackupUsage() }
        .onChange(of: keepFull) { if minFull > keepFull { minFull = keepFull } }
        .confirmationDialog("Restaurar a biblioteca desta cópia?", isPresented: Binding(
            get: { restore != nil }, set: { if !$0 { restore = nil } }), titleVisibility: .visible) {
            Button("Restaurar", role: .destructive) {
                if let b = restore { Task { await model.restoreBackup(b.url); list = model.backups() } }
            }
        } message: {
            Text("Tudo volta como estava nessa cópia. O estado atual é guardado antes como “Antes de restaurar”.")
        }
        .confirmationDialog("Apagar esta cópia?", isPresented: Binding(
            get: { delete != nil }, set: { if !$0 { delete = nil } }), titleVisibility: .visible) {
            Button("Apagar", role: .destructive) {
                if let b = delete { model.deleteBackup(b); list = model.backups() }
            }
        } message: {
            Text("\(delete?.kind ?? "") de \(delete.map { ptBRDateTime($0.date) } ?? ""). Não dá para desfazer.")
        }
    }
}
