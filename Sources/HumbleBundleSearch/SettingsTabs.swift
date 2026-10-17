import AppKit
import LibraryCore
import SwiftUI

/// Conta do Humble: entrar pelo site (janela de login do app), ver se a
/// sessao vale DE VERDADE (API da conta responde) e sair.
struct HumbleAccountSettings: View {
    let model: LibraryModel
    enum State { case checking, connected, expired, none }
    @SwiftUI.State private var state = State.checking
    @SwiftUI.State private var login = false
    @SwiftUI.State private var confirmLogout = false
    @Pref("auto.readSafariSession") private var readSafari = false
    @SwiftUI.State private var fanaticalOn = Fanatical.token != nil
    @SwiftUI.State private var fanaticalLogin = false
    @SwiftUI.State private var confirmFanaticalLogout = false

    private var saved: String? { SessionStore.load() ?? Keychain.get(account: "humble_session") }

    var body: some View {
        Form {
            Section("Humble Bundle") {
                switch state {
                case .checking:
                    Label("Conferindo a sessão…", systemImage: "hourglass")
                case .connected:
                    Label("Conectado: o app lê suas compras e baixa os livros.",
                          systemImage: "checkmark.circle.fill").foregroundStyle(Palette.accent)
                case .expired:
                    Label("A sessão salva expirou. Entre de novo.",
                          systemImage: "exclamationmark.triangle.fill").foregroundStyle(Palette.accent)
                case .none:
                    Label("Não conectado.", systemImage: "person.crop.circle.badge.questionmark")
                }
                HStack {
                    Button(state == .connected ? "Entrar com outra conta…" : "Entrar no Humble…") { login = true }
                        .buttonStyle(.borderedProminent)
                    Spacer()
                    if saved != nil {
                        Button("Sair…", role: .destructive) { confirmLogout = true }
                            .confirmationDialog("Sair da conta do Humble?",
                                                isPresented: $confirmLogout) {
                                Button("Sair", role: .destructive) {
                                    SessionStore.clear()
                                    Keychain.delete(account: "humble_session")
                                    // sem isto o agente das 09:00 relia o cookie
                                    // do Safari e entrava de novo sozinho
                                    readSafari = false
                                    state = .none
                                }
                            } message: {
                                Text("A sincronização (manual e diária) para até você entrar de novo.")
                            }
                    }
                }
                Hint("Abre a página de login do próprio Humble numa janela do app. Você entra como sempre (senha, Google, Apple, código por e-mail) e o app guarda só a sessão: no Keychain e num arquivo do app, para a sincronização diária rodar sozinha com o Mac bloqueado. O arquivo só tem permissão para o seu usuário, mas programas rodando na sua conta conseguem lê-lo. Nada é salvo no navegador.")
            }
            Section("Avançado") {
                Toggle("Se a sessão expirar, reaproveitar o login do Safari (não recomendado)", isOn: $readSafari)
                Label("Não recomendado: tira a sessão do Humble de dentro do Safari, onde o macOS a protege, e a usa sem você entrar de novo. Prefira entrar de novo pelo botão acima quando a sessão expirar.",
                      systemImage: "exclamationmark.triangle.fill")
                    .font(uiStyle(.caption))
                    .foregroundStyle(.orange)
                Hint("Lê só o cookie de sessão do Humble no arquivo de cookies do Safari, para o sync diário seguir sem pedir login. Desligado (padrão): quando expirar, o app pede para entrar de novo.")
            }
            Section("Fanatical") {
                if fanaticalOn {
                    Label("Conectado: pedidos, livros e download da Fanatical.",
                          systemImage: "checkmark.circle.fill").foregroundStyle(Palette.accent)
                } else {
                    Label("Não conectado.", systemImage: "person.crop.circle.badge.questionmark")
                }
                HStack {
                    Button(fanaticalOn ? "Entrar com outra conta…" : "Entrar na Fanatical…") { fanaticalLogin = true }
                    if fanaticalOn {
                        Button("Sincronizar agora") { Task { await model.syncFanatical() } }
                            .disabled(model.isBusy)
                    }
                    Spacer()
                    if fanaticalOn {
                        Button("Sair…", role: .destructive) { confirmFanaticalLogout = true }
                            .confirmationDialog("Sair da conta da Fanatical?",
                                                isPresented: $confirmFanaticalLogout) {
                                Button("Sair", role: .destructive) {
                                    Keychain.delete(account: Fanatical.tokenAccount)
                                    fanaticalOn = false
                                }
                            } message: {
                                Text("Os livros já importados continuam na biblioteca; baixar novos arquivos pede entrar de novo.")
                            }
                    }
                }
                Hint("Abre o login do próprio site da Fanatical numa janela do app, com armazenamento descartável. O app guarda só o token de sessão, no Keychain. Livros entram na biblioteca; jogos e bônus vão para Extras.")
            }
            Section("Kobo, Kindle e Apple Books") {
                ForEach(EbookPlatform.localApps, id: \.self) { p in
                    PlatformImportRow(model: model, platform: p)
                }
                Hint("Lê a biblioteca que o app de cada loja guarda neste Mac (ou num Kobo conectado), sem alterar nada nele. Livros com DRM entram na biblioteca sem arquivo para baixar; arquivos sem DRM já no Mac ficam ligados. Importar de novo só atualiza.")
            }
            Section("Google Play Livros") {
                GooglePlayRow(model: model)
            }
        }
        .formStyle(.grouped)
        .task { await refresh() }
        .sheet(isPresented: $fanaticalLogin) {
            FanaticalLoginView { ok in
                fanaticalLogin = false
                if ok {
                    fanaticalOn = true
                    Task { await model.syncFanatical() } // importa ja, como o usuario espera
                }
            }
        }
        .sheet(isPresented: $login) {
            HumbleLoginView { ok in
                login = false
                if ok { model.sessionExpired = false; Task { await refresh() } }
            }
        }
    }

    private func refresh() async {
        guard let s = saved else { state = .none; return }
        state = .checking
        state = await HumbleSession.isLoggedIn(s) ? .connected : .expired
    }
}

/// Uma plataforma: o que achou no caminho conhecido e os botoes de importar.
struct PlatformImportRow: View {
    let model: LibraryModel
    let platform: EbookPlatform
    @State private var status = "Procurando…"
    @State private var found = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(status).font(.callout).foregroundStyle(.secondary)
            HStack {
                Button("Importar biblioteca do \(platform.displayName)") {
                    Task { await model.importPlatform(platform) }
                }
                .disabled(!found || model.isBusy)
                Button("Escolher arquivo…") {
                    if let u = pickPlatformFile(platform) { Task { await model.importPlatform(platform, from: u) } }
                }
                .disabled(model.isBusy)
            }
        }
        .task { refresh() }
    }

    private func refresh() {
        do {
            if let u = try platform.defaultFile() {
                found = true
                status = "\(platform.displayName): encontrado em \(u.path)"
            } else {
                status = "\(platform.displayName): app não encontrado neste Mac."
            }
        } catch {
            status = "\(platform.displayName): sem permissão — dê Acesso Total ao Disco em Ajustes do Sistema → Privacidade e Segurança, ou escolha uma cópia do arquivo."
        }
    }
}

/// Google Play Livros: cliente OAuth do proprio usuario + Takeout.
struct GooglePlayRow: View {
    let model: LibraryModel
    @State private var clientId = ""
    @State private var secret = ""
    @State private var connected = false
    @State private var confirmDisconnect = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            // titulo vem do Section("Google Play Livros") acima
            Text(connected ? "Conta Google conectada." : "Conta Google não conectada.")
                .font(.callout).foregroundStyle(.secondary)
            TextField("Client ID", text: $clientId).textFieldStyle(.roundedBorder)
            SecureField("Segredo do cliente", text: $secret).textFieldStyle(.roundedBorder)
            HStack {
                Button("Conectar conta Google…") {
                    Task {
                        await model.connectGooglePlay(clientId: clientId.trimmingCharacters(in: .whitespaces),
                                                      clientSecret: secret.trimmingCharacters(in: .whitespaces))
                        await refresh()
                    }
                }
                .disabled(clientId.isEmpty || model.isBusy)
                Button("Sincronizar") { Task { await model.syncGooglePlay() } }
                    .disabled(!connected || model.isBusy)
                Button("Abrir Google Cloud") { NSWorkspace.shared.open(GoogleOAuth.consoleURL) }
                Spacer()
                if connected {
                    // durante um login pendente, desconectar era desfeito quando
                    // o consentimento terminava (o token voltava e sincronizava)
                    Button("Desconectar…", role: .destructive) { confirmDisconnect = true }
                        .disabled(model.isBusy)
                        .confirmationDialog("Desconectar a conta Google?", isPresented: $confirmDisconnect) {
                            Button("Desconectar", role: .destructive) {
                                Keychain.delete(account: GoogleOAuth.refreshTokenAccount)
                                connected = false
                            }
                        } message: {
                            Text("Os livros já importados continuam na biblioteca.")
                        }
                }
            }
            Button("Importar exportação do Takeout…") {
                if let u = pickTakeout() { Task { await model.importGooglePlayTakeout(u) } }
            }
            .disabled(model.isBusy)
            Hint("No Google Cloud: crie um projeto, ative a Books API, configure a tela de consentimento (público externo, adicione seu e-mail como usuário de teste) e crie um ID do cliente OAuth do tipo “App para computador”. Cole aqui o Client ID e o segredo. Conectar abre o navegador; o app guarda só o token no Keychain.")
            Hint("Sem API: em takeout.google.com exporte “Play Livros” e escolha a pasta extraída ou o .zip. Livros com DRM entram só na lista; os arquivos que você enviou ao Play Livros ficam ligados.")
        }
        .task { await refresh() }
    }

    /// Keychain fora da thread principal (pedido de acesso congelaria a janela).
    private func refresh() async {
        let (id, sec, on) = await Task.detached(priority: .utility) {
            (Keychain.get(account: GoogleOAuth.clientIdAccount) ?? "",
             Keychain.get(account: GoogleOAuth.clientSecretAccount) ?? "",
             Keychain.get(account: GoogleOAuth.refreshTokenAccount) != nil)
        }.value
        if clientId.isEmpty { clientId = id }
        if secret.isEmpty { secret = sec }
        connected = on
    }
}

/// Pasta extraida ou .zip do Google Takeout.
@MainActor func pickTakeout() -> URL? {
    let panel = NSOpenPanel()
    panel.message = "Escolha a pasta extraída do Google Takeout (Play Livros) ou o arquivo .zip"
    panel.canChooseDirectories = true
    panel.allowedContentTypes = [.zip, .folder]
    panel.allowsMultipleSelection = false
    return panel.runModal() == .OK ? panel.url : nil
}

/// Banco/cache da plataforma escolhido a mao (copia, outro Mac, Kobo montado).
@MainActor func pickPlatformFile(_ p: EbookPlatform) -> URL? {
    let panel = NSOpenPanel()
    panel.message = "Escolha a biblioteca do \(p.displayName) (.sqlite\(p == .kindle ? " ou .xml" : ""))"
    panel.canChooseDirectories = false
    panel.allowsMultipleSelection = false
    panel.showsHiddenFiles = true // .kobo no aparelho e oculta
    return panel.runModal() == .OK ? panel.url : nil
}

/// Metadados: chave do Google em 3 passos com teste real.
struct MetadataSettings: View {
    @State private var key = Keychain.get(account: "google_books_key") ?? ""
    @State private var result: String?
    @State private var testing = false
    @State private var confirmDelete = false
    @State private var hasKey = Keychain.get(account: "google_books_key") != nil
    @Pref(AmazonBooks.titleSearchKey) private var amazonTitle = true

    var body: some View {
        Form {
            Section("Fontes consultadas") {
                ForEach(MetadataSourceGroup.allCases) { g in
                    Toggle(isOn: Binding(get: { g.isEnabled }, set: { g.setEnabled($0) })) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(g.title)
                            Hint(g.detail)
                        }
                    }
                }
                Hint("O Humble não entra aqui: é de onde vem a sua biblioteca (título, editora, capa). Desligar uma fonte vale também para o agente das 09:00.")
            }
            Section("Google Books (sinopses e dados de edição)") {
                HStack {
                    Button("1. Ativar a Books API") { NSWorkspace.shared.open(GoogleBooksKey.enableURL) }
                    Button("2. Criar a chave") { NSWorkspace.shared.open(GoogleBooksKey.credentialsURL) }
                }
                Hint("No Google Cloud: em 1, clique “Ativar”; em 2, “Criar credenciais” → “Chave de API” e copie. É grátis (cerca de 1000 buscas por dia).")
                Hint("Por que é necessária: a Books API v1 não atende mais chamadas sem chave (a cota anônima é recusada), então sem chave o app não consulta o Google — e é dele que vem a maior parte das sinopses e dados de edição que faltam. A chave fica no Keychain; o agente diário também lê a variável GOOGLE_BOOKS_API_KEY.")
                SecureField("3. Cole a chave aqui", text: $key).textFieldStyle(.roundedBorder)
                HStack {
                    Button(testing ? "Testando…" : "Testar e salvar") { Task { await test() } }
                        .disabled(key.trimmingCharacters(in: .whitespaces).isEmpty || testing)
                    // longe do Testar e com confirmacao: lado a lado, um
                    // clique errado apagava a chave sem perguntar
                    Spacer()
                    if hasKey {
                        Button("Apagar chave…", role: .destructive) { confirmDelete = true }
                            .confirmationDialog("Apagar a chave do Google?",
                                                isPresented: $confirmDelete) {
                                Button("Apagar", role: .destructive) {
                                    Keychain.delete(account: "google_books_key")
                                    key = ""; hasKey = false; result = nil
                                }
                            } message: {
                                Text("Sem a chave o app não consulta o Google Books (sinopses e dados de edição). Para voltar, cole a chave de novo.")
                            }
                    }
                }
                if let result { Text(result).font(uiStyle(.callout)) }
            }
            Section("De onde vêm os dados") {
                Hint("1º o próprio arquivo do livro, quando está no disco (EPUB: dados da editora, sinopse e capa; PDF: ISBN e dados do documento). Depois Google Books, OpenLibrary, Apple Books, Amazon e a página da editora. Cada campo mostra a fonte e a data em “Origem dos dados”.")
                Toggle("Buscar na Amazon pelo título", isOn: $amazonTitle)
                Hint("Última fonte da busca por título: acha edições Kindle (guarda o ASIN) e livros que as outras não conhecem. Desligado: a Amazon só é consultada para conferir ISBNs.")
            }
        }
        .formStyle(.grouped)
    }

    private func test() async {
        testing = true
        defer { testing = false }
        let k = key.trimmingCharacters(in: .whitespacesAndNewlines)
        let r = await GoogleBooksKey.check(k)
        // so guarda chave que o Google aceitou (cota esgotada = chave boa)
        if r == .ok || r == .quota {
            hasKey = Keychain.set(k, account: "google_books_key")
            // chave respondeu agora: o bloqueio de 24 h veio da cota anonima
            if r == .ok && hasKey { await RateGate.shared.unblock("www.googleapis.com") }
            result = GoogleBooksKey.message(r) + (hasKey ? " Chave salva." : " Mas não foi possível salvar no Keychain.")
        } else {
            result = GoogleBooksKey.message(r)
        }
    }
}

/// Downloads: os mesmos controles da janela "Baixar livros".
struct DownloadSettingsTab: View {
    @Bindable var folder: BooksFolderModel
    @Pref("books.organizeEnabled") private var organizeEnabled = false

    var body: some View {
        Form {
            Section("Pasta dos livros") {
                HStack {
                    Text(folder.settings.root).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button("Escolher…") {
                        let p = NSOpenPanel()
                        p.canChooseDirectories = true; p.canChooseFiles = false; p.canCreateDirectories = true
                        if p.runModal() == .OK, let u = p.url { folder.settings.root = u.path }
                    }
                    Button("Padrão") { folder.settings.root = DownloadSettings.defaultRoot }
                        .disabled(folder.settings.root == DownloadSettings.defaultRoot)
                }
            }
            Section("O que baixar") {
                DownloadFormatControls(folder: folder)
            }
            Section("Organizar a pasta") {
                Toggle("Renomear pelos metadados e separar por editora", isOn: $organizeEnabled)
                Hint("Desligado: os arquivos ficam com o nome do Humble, direto na pasta.")
            }
        }
        .formStyle(.grouped)
        .disabled(folder.running)
    }
}

/// Leitor: os mesmos valores da barra do leitor (mudar aqui vale la).
struct ReaderSettings: View {
    @Pref("reader.fontSize") private var fontSize = 100
    @Pref("reader.flow") private var flow = "paginated"
    @Pref("reader.columns") private var columns = 1
    @Pref("reader.theme") private var theme = "sistema"
    @Pref("reader.lineHeight") private var lineHeight = 1.5
    @Pref("reader.pdfMode") private var pdfMode = "continuous"

    var body: some View {
        Form {
            Section("EPUB, MOBI e AZW3") {
                Stepper("Tamanho da letra: \(fontSize)%", value: $fontSize, in: 60...250, step: 10)
                Picker("Leitura", selection: $flow) {
                    Text("Páginas").tag("paginated"); Text("Rolagem").tag("scrolled")
                }
                Picker("Colunas", selection: $columns) { Text("1").tag(1); Text("2").tag(2) }
                    .disabled(flow == "scrolled")
                Picker("Entrelinha", selection: $lineHeight) {
                    Text("Justa").tag(1.25); Text("Normal").tag(1.5); Text("Folgada").tag(1.8)
                }
                Picker("Tema", selection: $theme) {
                    Text("Sistema").tag("sistema"); Text("Claro").tag("claro")
                    Text("Sépia").tag("sepia"); Text("Escuro").tag("escuro")
                }
            }
            Section("PDF") {
                Picker("Visualização", selection: $pdfMode) {
                    Text("Contínua").tag("continuous"); Text("Uma página").tag("single")
                    Text("Duas páginas").tag("two")
                }
            }
        }
        .formStyle(.grouped)
    }
}
