import SwiftUI
import LibraryCore

/// Linha de status da sidebar, uma fonte so: "140 livros com dados
/// incompletos · Atualizado 13/10". Clique nos pendentes filtra a lista.
/// Problema de conta/sync entra na mesma linha, sem paragrafo explicativo
/// (a explicacao tecnica fica nos Ajustes).
struct SidebarStatusLine: View {
    @Bindable var model: LibraryModel
    let onLogin: () -> Void

    private static func short(_ iso: String) -> String {
        let p = iso.prefix(10).split(separator: "-")
        return p.count == 3 ? "\(p[2])/\(p[1])" : String(iso.prefix(10))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                if model.pendingCount > 0 {
                    Button {
                        model.selection = .all
                        model.pendingOnly = true
                    } label: {
                        Text(model.pendingCount == 1
                             ? "1 livro com dados a buscar"
                             : "\(model.pendingCount) livros com dados a buscar")
                            .font(uiStyle(.caption))
                            .foregroundStyle(Palette.accent)
                    }
                    .buttonStyle(.plain)
                    .help("Livros que ainda não passaram pela busca de dados (sinopse, autor, editora, capa) — clique para listar só eles")
                    if !model.lastSync.isEmpty { Text("·").font(uiStyle(.caption)).foregroundStyle(.secondary) }
                }
                if !model.lastSync.isEmpty {
                    // botao de texto (nao Menu): o Menu nativo ignora a fonte
                    // e desenhava no tamanho do sistema, maior que o resto
                    Button { showRuns = true } label: {
                        Text("Atualizado \(Self.short(model.lastSync))")
                            .font(uiStyle(.caption))
                            .foregroundStyle(model.syncStale ? AnyShapeStyle(Palette.accent) : AnyShapeStyle(.secondary))
                    }
                    .buttonStyle(.plain)
                    .help(model.syncStale ? "A sincronização diária não roda há dias" : "Histórico de sincronizações")
                    .popover(isPresented: $showRuns) {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(model.syncRuns) { r in
                                Text("\(r.source) — \(String(r.finishedAt?.prefix(16) ?? "")) · \(r.purchasesSeen) compras")
                                    .font(uiStyle(.caption))
                            }
                        }
                        .padding(10)
                    }
                }
            }
            if model.backupUsage.overLimit {
                // SettingsLink nao escolhe a aba: mesmo caminho do botao direito da Home
                Button {
                    model.settingsTab = "copias"
                    openSettings()
                } label: {
                    Text("Cópias acima do limite (\(Self.size(model.backupUsage.total)) de \(Self.size(model.backupUsage.limit)))")
                        .font(uiStyle(.caption))
                        .foregroundStyle(.red)
                }
                .buttonStyle(.plain)
                .help("Abrir Ajustes → Cópias para apagar cópias ou aumentar o limite")
            }
            if model.sessionExpired {
                HStack(spacing: 4) {
                    Text("Sessão do Humble expirada ·").foregroundStyle(Palette.accent)
                    Button(action: onLogin) {
                        Text("Entrar…").font(uiStyle(.caption)).underline().foregroundStyle(Palette.accent)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .font(uiStyle(.caption))
    }

    @State private var showRuns = false
    @Environment(\.openSettings) private var openSettings

    private static func size(_ n: Int64) -> String { ByteCountFormatter.string(fromByteCount: n, countStyle: .file) }
}

/// O que o app faz sozinho, sempre a vista (automacao escondida e
/// indistinguivel de backdoor). So ACOES — opcoes (ler sessao do Safari,
/// capas) ficam nos Ajustes. Acao numa linha; frequencia e horario embaixo.
struct AutomationFooter: View {
    private var agentOn: Bool { AgentStatus.shared.on }

    var body: some View {
        SettingsLink {
            VStack(alignment: .leading, spacing: 3) {
                Text("Ações automáticas").font(uiStyle(.caption, weight: .semibold)).foregroundStyle(.secondary)
                Label("Sincronizar compras e completar dados faltantes", systemImage: "clock.arrow.circlepath")
                    .font(uiStyle(.caption))
                    .foregroundStyle(agentOn ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                Text(agentOn ? "Diário · 1× · 09:00" : "Desligado")
                    .font(uiStyle(.caption))
                    .foregroundStyle(.secondary)
                    .padding(.leading, 22)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Clique para ligar, desligar ou ver detalhes em Ajustes → Automação")
        .onReceive(NotificationCenter.default.publisher(
            for: NSApplication.didBecomeActiveNotification)) { _ in
            AgentStatus.shared.refresh()
        }
    }
}
