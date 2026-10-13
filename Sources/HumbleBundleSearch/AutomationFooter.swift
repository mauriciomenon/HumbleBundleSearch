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
                        Text("\(model.pendingCount) livros com dados incompletos")
                            .foregroundStyle(Palette.accent)
                    }
                    .buttonStyle(.plain)
                    .help("Livros sem sinopse, autor, editora ou capa — clique para listar só eles")
                    if !model.lastSync.isEmpty { Text("·").foregroundStyle(.secondary) }
                }
                if !model.lastSync.isEmpty {
                    Menu {
                        ForEach(model.syncRuns) { r in
                            Text("\(r.source) — \(String(r.finishedAt?.prefix(16) ?? "")) · \(r.purchasesSeen) compras")
                        }
                    } label: {
                        Text("Atualizado \(Self.short(model.lastSync))")
                            .foregroundStyle(model.syncStale ? AnyShapeStyle(Palette.accent) : AnyShapeStyle(.secondary))
                    }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .help(model.syncStale ? "A sincronização diária não roda há dias" : "Histórico de sincronizações")
                }
            }
            if model.sessionExpired {
                HStack(spacing: 4) {
                    Text("Sessão do Humble expirada ·").foregroundStyle(Palette.accent)
                    Button("Entrar…", action: onLogin).buttonStyle(.link)
                }
            }
        }
    }
}

/// O que o app faz sozinho, sempre a vista (automacao escondida e
/// indistinguivel de backdoor). So ACOES — opcoes (ler sessao do Safari,
/// capas) ficam nos Ajustes. Acao numa linha; frequencia e horario embaixo.
struct AutomationFooter: View {
    private var agentOn: Bool { AgentStatus.shared.on }

    var body: some View {
        SettingsLink {
            VStack(alignment: .leading, spacing: 3) {
                Text("Ações automáticas").fontWeight(.semibold).foregroundStyle(.secondary)
                Label("Sincronizar compras e completar dados faltantes", systemImage: "clock.arrow.circlepath")
                    .foregroundStyle(agentOn ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                Text(agentOn ? "Diário · 1× · 09:00" : "Desligado")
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
