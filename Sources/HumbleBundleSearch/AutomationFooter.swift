import SwiftUI
import LibraryCore

/// Rodape da sidebar: o que o app faz sozinho, sempre a vista na janela
/// principal. Escondido em Ajustes nao bastava — automacao invisivel e
/// indistinguivel de backdoor. Cada linha abre Ajustes para desligar.
struct AutomationFooter: View {
    @Pref("auto.readSafariSession") private var readSafari = true
    @Pref("auto.fetchCoversOnDisplay") private var coversOnDisplay = true
    @Pref("auto.enrichSurvivesQuit") private var enrichSurvives = true
    private var agentOn: Bool { AgentStatus.shared.on }

    private var active: [(icon: String, text: String)] {
        var a: [(String, String)] = []
        if agentOn { a.append(("clock.arrow.circlepath", "Sync + enriquecer diário 09:00")) }
        if readSafari { a.append(("safari", "Lê a sessão do Humble no Safari")) }
        if coversOnDisplay { a.append(("photo", "Baixa capas ao exibir")) }
        if enrichSurvives { a.append(("bolt.horizontal", "Enriquecer segue com app fechado")) }
        return a
    }

    var body: some View {
        SettingsLink {
            VStack(alignment: .leading, spacing: 2) {
                Text("Automático")
                    .font(uiStyle(.caption2, weight: .bold))
                    .foregroundStyle(.secondary)
                    .textCase(.uppercase)
                if active.isEmpty {
                    Text("nada ligado").font(uiStyle(.caption2))
                        .foregroundStyle(.tertiary)
                }
                ForEach(active, id: \.text) { a in
                    Label(a.text, systemImage: a.icon)
                        .font(uiStyle(.caption2))
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("O que o app faz sozinho — clique para ligar/desligar em Ajustes")
        .onReceive(NotificationCenter.default.publisher(
            for: NSApplication.didBecomeActiveNotification)) { _ in
            AgentStatus.shared.refresh()
        }
    }
}
