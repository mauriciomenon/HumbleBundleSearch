import SwiftUI
import AppKit
import LibraryCore

struct SettingsView: View {
    @Pref("appearance") var appearance = 0
    @Pref("appTheme") var appTheme = AppTheme.padrao.rawValue
    var onLinkAll: (() async -> Void)?
    /// Avisa o model que uma sessão nova foi salva — o banner
    /// "Sem sessão" some na hora em vez de esperar o próximo sync.
    var onSessionSaved: (() -> Void)?
    /// Copias diarias da biblioteca e a acao de restaurar uma delas.
    var backups: (() -> [URL])?
    var onRestore: ((URL) async -> Void)?
    @State private var backupList: [URL] = []
    @State private var restoreConfirm: URL?
    @State private var folders: [String] = []
    @State private var cookie = ""
    @State private var saved = false
    @State private var agentOn = AgentStatus.shared.on
    // mesmas chaves de AutomationPrefs (LibraryCore) — padrao true =
    // comportamento historico enquanto o usuario nao mexe
    @Pref("auto.readSafariSession") private var readSafari = true
    @Pref("auto.fetchCoversOnDisplay") private var coversOnDisplay = true
    @Pref("auto.enrichSurvivesQuit") private var enrichSurvives = true
    @State private var agentError: String?
    @State private var gbKey = ""
    @State private var gbKeySaved = false

    var body: some View {
        Form {
            Picker("Aparência", selection: $appearance) {
                Text("Sistema").tag(0)
                Text("Claro").tag(1)
                Text("Escuro").tag(2)
            }
            Picker("Tema", selection: $appTheme) {
                ForEach(AppTheme.allCases) { t in
                    HStack {
                        Circle().fill(t.accent).frame(width: 10, height: 10)
                        Text(t.name)
                    }.tag(t.rawValue)
                }
            }
            Section("Humble Bundle") {
                if SessionStore.load() != nil {
                    Label("Sessão ativa salva no app — sync funciona sem Safari",
                          systemImage: "checkmark.circle.fill")
                        .font(uiStyle(.caption)).foregroundStyle(Palette.accent)
                } else if SafariCookies.humbleSession() != nil {
                    Label("Sessão detectada no Safari — será salva no primeiro sync",
                          systemImage: "checkmark.circle")
                        .font(uiStyle(.caption)).foregroundStyle(Palette.accent)
                }
                SecureField("cookie _simpleauth_sess (só se não usa Safari)",
                            text: $cookie)
                    .textFieldStyle(.roundedBorder)
                HStack {
                    Button("Salvar sessão") {
                        // "salvo" so se as DUAS gravacoes confirmaram —
                        // o arquivo e o que o agente launchd le de fato.
                        // && curto-circuito pulava o arquivo quando o
                        // Keychain falhava (sessao ia pro limbo)
                        let k = Keychain.set(cookie, account: "humble_session")
                        let f = (try? SessionStore.save(cookie)) != nil
                        saved = k && f
                        if saved { onSessionSaved?() }
                    }
                    .disabled(cookie.isEmpty)
                    if saved { Text("salvo").foregroundStyle(.secondary) }
                    Spacer()
                    // sessão vive no arquivo E no Keychain — apagar um só
                    // e o resolveCookie ressuscita do outro
                    if SessionStore.load() != nil
                        || Keychain.get(account: "humble_session") != nil {
                        Button("Apagar sessão", role: .destructive) {
                            SessionStore.clear()
                            Keychain.delete(account: "humble_session")
                        }
                    }
                }
                Text("Depois de capturada, a sessão fica num arquivo do app "
                     + "(0600) — sync diário não depende do Safari. "
                     + "Se expirar, é recapturada do Safari só se “Ler a sessão "
                     + "do Humble no Safari” estiver ligado (Automação, abaixo).")
                    .font(uiStyle(.caption)).foregroundStyle(.secondary)
            }
            Section("Google Books") {
                SecureField("Chave de API (necessária para sinopses)", text: $gbKey)
                    .textFieldStyle(.roundedBorder)
                HStack {
                    Button("Salvar chave") {
                        // mostra o que de fato aconteceu — Keychain pode
                        // falhar (permissão, cadeado trancado) e fingir salvo
                        gbKeySaved = Keychain.set(gbKey,
                                                  account: "google_books_key")
                    }
                    .disabled(gbKey.isEmpty)
                    if gbKeySaved { Text("salvo").foregroundStyle(.secondary) }
                    Spacer()
                    if Keychain.get(account: "google_books_key") != nil {
                        Button("Apagar chave", role: .destructive) {
                            Keychain.delete(account: "google_books_key")
                            gbKey = ""
                            gbKeySaved = false
                        }
                    }
                }
                Text("O Google zerou a quota de chamadas sem chave — sem ela "
                     + "o enriquecimento depende só do OpenLibrary. Crie uma "
                     + "grátis no Google Cloud (API Books, ~1000 req/dia). "
                     + "No agente diário funciona pela variável "
                     + "GOOGLE_BOOKS_API_KEY.")
                    .font(uiStyle(.caption)).foregroundStyle(.secondary)
            }
            // TUDO que roda sem clique explicito fica listado aqui, com
            // chave de liga/desliga — nada automatico escondido
            Section("Automação e privacidade") {
                Toggle("Sync + enriquecimento diários (09:00, app fechado)",
                       isOn: $agentOn)
                    .onChange(of: agentOn) { _, on in
                        do {
                            if on { try SyncAgent.install() }
                            else { try SyncAgent.uninstall() }
                            agentError = nil
                        } catch {
                            agentError = error.localizedDescription
                        }
                        AgentStatus.shared.refresh()
                        // so corrige se divergiu: setar igual nao dispara onChange
                        if agentOn != AgentStatus.shared.on { agentOn = AgentStatus.shared.on }
                    }
                if let agentError {
                    Text(agentError).font(uiStyle(.caption)).foregroundStyle(.red)
                }
                Text("Agente do macOS (launchd) abre o app em segundo plano "
                     + "todo dia: baixa compras novas do Humble e busca "
                     + "metadados só dos livros pendentes. Instalado em "
                     + "\(SyncAgent.plistURL.path).")
                    .font(uiStyle(.caption)).foregroundStyle(.secondary)
                Toggle("Ler a sessão do Humble no Safari", isOn: $readSafari)
                Text("Lê o cookie de login do Humble no arquivo de cookies do "
                     + "Safari (só esse cookie) para sincronizar sem você colar "
                     + "nada. Desligado: só a sessão colada acima.")
                    .font(uiStyle(.caption)).foregroundStyle(.secondary)
                Toggle("Baixar capas que faltam ao exibir a lista",
                       isOn: $coversOnDisplay)
                Text("Se uma capa ainda não foi guardada, a lista a busca na "
                     + "internet quando ela aparece na tela. Desligado: só "
                     + "o Enriquecer baixa capas.")
                    .font(uiStyle(.caption)).foregroundStyle(.secondary)
                Toggle("Continuar o enriquecimento com o app fechado",
                       isOn: $enrichSurvives)
                Text("O Enriquecer roda num processo separado. Ligado: fechar "
                     + "o app não interrompe. Desligado: fechar o app encerra.")
                    .font(uiStyle(.caption)).foregroundStyle(.secondary)
                HStack {
                    Button("Mostrar logs no Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting(
                            [SyncAgent.logURL, Log.url])
                    }
                    Button("Mostrar dados no Finder") {
                        if let u = try? LibraryDatabase.defaultURL() {
                            NSWorkspace.shared.activateFileViewerSelecting([u])
                        }
                    }
                }
            }
            Section("Cópias de segurança") {
                if backupList.isEmpty {
                    Text("Nenhuma cópia ainda — a primeira é feita ao abrir o app.")
                        .font(uiStyle(.caption)).foregroundStyle(.secondary)
                }
                ForEach(backupList, id: \.self) { url in
                    HStack {
                        Image(systemName: "clock.arrow.circlepath")
                        Text(url.deletingPathExtension().lastPathComponent
                            .replacingOccurrences(of: "library-", with: ""))
                        Spacer()
                        Button("Restaurar…") { restoreConfirm = url }
                    }
                }
                Text("Uma cópia por dia (as 7 mais recentes), feita ao abrir o "
                     + "app e antes de cada enriquecimento. Todo enriquecimento "
                     + "também é conferido ao final: se perder ou trocar dado "
                     + "bom, é desfeito sozinho.")
                    .font(uiStyle(.caption)).foregroundStyle(.secondary)
            }
            .confirmationDialog("Restaurar a biblioteca desta cópia?",
                                isPresented: Binding(
                                    get: { restoreConfirm != nil },
                                    set: { if !$0 { restoreConfirm = nil } }),
                                titleVisibility: .visible) {
                Button("Restaurar", role: .destructive) {
                    if let url = restoreConfirm {
                        Task {
                            await onRestore?(url)
                            backupList = backups?() ?? []
                        }
                    }
                }
            } message: {
                Text("Tudo volta como estava nesse dia. O estado atual é "
                     + "guardado antes em antes-de-restaurar.sqlite.")
            }
            Section("Pastas de busca de arquivos") {
                if folders.isEmpty {
                    Text("Nenhuma pasta — arquivos remotos ficam sem "
                         + "vínculo local.").font(uiStyle(.caption))
                        .foregroundStyle(.secondary)
                }
                ForEach(folders, id: \.self) { path in
                    HStack {
                        Image(systemName: "folder")
                        Text(path).font(uiStyle(.callout)).lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        Button { removeFolder(path) } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.plain).foregroundStyle(.secondary)
                    }
                }
                HStack {
                    Button("Adicionar pasta…") { pickFolder() }
                        .disabled(folders.count >= SearchFolders.limit)
                    Button("Vincular agora") {
                        Task { await onLinkAll?() }
                    }
                    .disabled(folders.isEmpty || onLinkAll == nil)
                }
                Text("Até \(SearchFolders.limit) pastas — o app cruza arquivos "
                     + "já baixados com os md5 do Humble (tamanho + hash) e "
                     + "marca 'no disco' no detalhe. O menu '…' do card "
                     + "Arquivos permite vincular só um livro.")
                    .font(uiStyle(.caption)).foregroundStyle(.secondary)
            }
        }
        .padding()
        // .grouped: linha inteira por controle e texto quebra — o estilo
        // em colunas cortava rotulos e explicacoes com "…"
        .formStyle(.grouped)
        .frame(width: 600, height: 720)
        .onAppear {
            cookie = Keychain.get(account: "humble_session") ?? ""
            gbKey = Keychain.get(account: "google_books_key") ?? ""
            backupList = backups?() ?? []
            folders = SearchFolders.all
        }
    }

    private func pickFolder() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.allowsMultipleSelection = false
        if p.runModal() == .OK, let url = p.url {
            _ = SearchFolders.add(url.path)
            folders = SearchFolders.all
        }
    }

    private func removeFolder(_ path: String) {
        SearchFolders.remove(path)
        folders = SearchFolders.all
    }
}
