import SwiftUI
import LibraryCore

/// Itens de exibicao — os mesmos no botao "Exibição" da toolbar e no menu
/// Exibir: ordem, aparencia, cor do tema, tamanho do texto, colunas.
struct DisplayMenuItems: View {
    @Bindable var model: LibraryModel
    @Pref("appearance") private var appearance = 0
    @Pref("appTheme") private var appTheme = AppTheme.padrao.rawValue
    @Pref("showListCol") private var showListCol = true
    @Pref("showDetailCol") private var showDetailCol = true
    /// Atalho so na barra de menus: o mesmo menu na toolbar registraria a
    /// tecla duas vezes.
    var shortcuts = false

    var body: some View {
        Picker("Ordenar por", selection: $model.sortMode) {
            Text("Título").tag(LibraryDatabase.ItemSort.title)
            Text("Autor").tag(LibraryDatabase.ItemSort.author)
            Text("Editora").tag(LibraryDatabase.ItemSort.publisher)
            Text("Ano de publicação").tag(LibraryDatabase.ItemSort.pubYear)
            Text("Compra recente").tag(LibraryDatabase.ItemSort.recent)
            Text("Cópias").tag(LibraryDatabase.ItemSort.copies)
            Text("Avaliação").tag(LibraryDatabase.ItemSort.rating)
        }
        Divider()
        // cada coluna some e volta; lista e detalhe nunca somem juntas
        Button("Mostrar ou ocultar barra lateral") { model.uiCommand = .toggleSidebar }
            .keyboardShortcut(shortcuts ? KeyboardShortcut("1", modifiers: [.command, .option]) : nil)
        Button(showListCol ? "Ocultar lista" : "Mostrar lista") { model.uiCommand = .toggleList }
            .keyboardShortcut(shortcuts ? KeyboardShortcut("2", modifiers: [.command, .option]) : nil)
        Button(showDetailCol ? "Ocultar detalhe" : "Mostrar detalhe") { model.uiCommand = .toggleDetail }
            .keyboardShortcut(shortcuts ? KeyboardShortcut("3", modifiers: [.command, .option]) : nil)
        Divider()
        // so existia em Ajustes: agora junto da cor do tema
        Picker("Aparência", selection: $appearance) {
            Text("Seguir o sistema").tag(0)
            Text("Clara").tag(1)
            Text("Escura").tag(2)
        }
        Picker("Cor do tema", selection: $appTheme) {
            ForEach(AppTheme.allCases) { t in Text(t.name).tag(t.rawValue) }
        }
        Menu("Tamanho do texto") { FontSizeMenuItems() }
        Divider()
        Button("Restaurar proporção de colunas") { model.uiCommand = .resetColumns }
    }
}

/// Barra de menus: tudo que a janela faz tambem sai pelo teclado. Poucas
/// categorias — Arquivo, Editar, Exibir e Ajuda do sistema, mais uma
/// "Biblioteca" para o que mexe nos dados (sincronizar, completar,
/// filtros, livro selecionado).
struct AppCommands: Commands {
    let model: LibraryModel
    let openWindow: OpenWindowAction

    var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            Button("Sobre o HumbleBundleSearch") { openWindow(id: "about") }
        }
        CommandGroup(after: .newItem) {
            Button("Adicionar livro…") { model.uiCommand = .addBook }
                .keyboardShortcut("n", modifiers: [.command, .shift])
            Button("Importar…") { model.uiCommand = .importFile }
                .keyboardShortcut("i", modifiers: .command)
            Menu("Importar biblioteca de") {
                ForEach(EbookPlatform.localApps, id: \.self) { p in
                    Button(p.displayName) { Task { await model.importPlatform(p) } }
                }
                Button("Google Play Livros (sincronizar conta)") { Task { await model.syncGooglePlay() } }
                Divider()
                ForEach(EbookPlatform.localApps, id: \.self) { p in
                    Button("\(p.displayName): escolher arquivo…") {
                        if let u = pickPlatformFile(p) { Task { await model.importPlatform(p, from: u) } }
                    }
                }
                Button("Google Play Livros: exportação do Takeout…") {
                    if let u = pickTakeout() { Task { await model.importGooglePlayTakeout(u) } }
                }
            }
            Button("Importar pasta de livros…") { model.uiCommand = .importFolder }
                .disabled(model.isBusy)
            Button("Exportar CSV…") { model.uiCommand = .exportCSV }
                .keyboardShortcut("e", modifiers: [.command, .shift])
            Divider()
            Button("Baixar livros…") { openWindow(id: "books") }
                .keyboardShortcut("d", modifiers: [.command, .shift])
        }
        CommandGroup(after: .textEditing) {
            // ⌘F = procurar na pagina, como no navegador (pedido do usuario,
            // 15/10); a busca da biblioteca continua igual, no ⇧⌘F
            // com o leitor aberto o ⌘F procura dentro do livro
            Button("Procurar na página") {
                if model.reading != nil { ReaderCommand.find.send() } else { model.openFind() }
            }
            .keyboardShortcut("f", modifiers: .command)
            Section("Leitor") {
                Button("Próxima ocorrência") { ReaderCommand.next.send() }
                    .keyboardShortcut("g", modifiers: .command)
                Button("Ocorrência anterior") { ReaderCommand.previous.send() }
                    .keyboardShortcut("g", modifiers: [.command, .shift])
                Button("Adicionar ou remover marcador") { ReaderCommand.bookmark.send() }
                    .keyboardShortcut("d", modifiers: .command)
                Button("Marcar seleção em amarelo") { ReaderCommand.highlight.send() }
            }
            .disabled(model.reading == nil)
            Button("Buscar na biblioteca") { model.uiCommand = .focusSearch }
                .keyboardShortcut("f", modifiers: [.command, .shift])
        }
        CommandGroup(before: .toolbar) {
            sections
            Button("Voltar") { model.uiCommand = .back }
                .keyboardShortcut("[", modifiers: .command)
                .disabled(model.backStack.isEmpty)
            Divider()
            DisplayMenuItems(model: model, shortcuts: true)
            Divider()
        }
        CommandMenu("Biblioteca") {
            Button("Sincronizar com o Humble") { Task { await model.syncHumble() } }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(model.isBusy)
            Button("Sincronizar com a Fanatical") { Task { await model.syncFanatical() } }
                .keyboardShortcut("r", modifiers: [.command, .option])
                .disabled(model.isBusy)
            Button("Completar dados") { model.enrich() }
                .keyboardShortcut("e", modifiers: .command)
                .disabled(model.enrichBusy)
            Button("Completar dados dos pendentes (\(model.pendingCount))") { model.enrichPending() }
                .disabled(model.isBusy || model.pendingCount == 0)
            Button("Conferir e completar ISBN dos arquivos…") { model.auditFileISBNs() }
                .disabled(model.isbnAuditRunning)
                .help("Lê os ISBNs de dentro de cada arquivo baixado, guarda os do ebook e do impresso e compara com o da edição")
            Divider()
            Section("Livro selecionado") {
                Button("Ler") { model.uiCommand = .readSelected }
                    .keyboardShortcut("o", modifiers: .command)
                    .disabled(model.selectedItemCount == 0 || !model.showsItemList)
                Button("Tentar completar dados do selecionado") { model.uiCommand = .enrichSelected }
                    .keyboardShortcut("e", modifiers: [.command, .option])
                    .disabled(model.selectedItemCount == 0 || !model.showsItemList || model.isBusy)
                Button("Mesclar obras selecionadas…") { model.uiCommand = .mergeSelected }
                    .disabled(model.selectedWorkCount < 2 || model.selection != .works)
                Button("Apagar selecionado…") { model.uiCommand = .deleteSelected }
                    .keyboardShortcut(.delete, modifiers: .command)
                    .disabled(model.selectedItemCount == 0 || !model.showsItemList)
            }
            Divider()
            Section("Filtros") {
                @Bindable var m = model
                Toggle("Só pendentes de metadados", isOn: $m.pendingOnly)
                Toggle("Só obras duplicadas", isOn: $m.dupOnly)
                Toggle("Busca fuzzy", isOn: $m.fuzzyMode)
                Button("Condições avançadas…") {
                    if model.selection != .all { model.selection = .all }
                    model.uiCommand = .advancedConditions
                }
                .keyboardShortcut("f", modifiers: [.command, .option])
                Button("Limpar filtros") {
                    let q = model.searchText // como o "Limpar" da faixa: a busca fica
                    model.clearFilters()
                    model.searchText = q
                }
            }
        }
        CommandGroup(replacing: .help) {
            Button("Ajuda do HumbleBundleSearch") { openWindow(id: "help") }
                .keyboardShortcut("?", modifiers: .command)
            Divider()
            Button("Registro de atividade") { openWindow(id: "log") }
                .keyboardShortcut("l", modifiers: [.command, .option])
        }
    }

    /// ⌘1…⌘5: as secoes fixas da barra lateral.
    @ViewBuilder private var sections: some View {
        let fixed: [(SidebarSel, KeyEquivalent)] = [
            (.home, "0"), (.all, "1"), (.works, "2"), (.stats, "3"), (.compare, "4"), (.search, "5")]
        ForEach(fixed, id: \.0) { sel, key in
            Button(model.sectionName(sel)) {
                if sel == .home { model.uiCommand = .goHome } else { model.selection = sel }
            }
                .keyboardShortcut(key, modifiers: .command)
        }
        Divider()
    }
}
