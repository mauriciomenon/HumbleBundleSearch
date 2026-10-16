import Foundation

/// Tudo que o app faz SEM um clique explicito passa por aqui — e cada
/// item aparece em Ajustes > "Automação e privacidade" e no rodape da
/// sidebar. Comportamento automatico escondido e indistinguivel de
/// backdoor, por bem-intencionado que seja: ligado por padrao para nao
/// quebrar o que ja funciona, mas sempre visivel e desligavel.
/// Guardado em app_prefs (PrefStore): o agente launchd abre o mesmo banco.
public enum AutomationPrefs {
    public static let readSafariKey = "auto.readSafariSession"
    public static let coversKey = "auto.fetchCoversOnDisplay"
    public static let survivesKey = "auto.enrichSurvivesQuit"

    /// Ler o cookie de sessao do Humble no arquivo de cookies do Safari
    /// (sync e vinculo de arquivos). DESLIGADO por padrao e desencorajado:
    /// copia uma sessao protegida pelo macOS (TCC) para um arquivo que
    /// qualquer programa do usuario le. So ligado a mao em Ajustes.
    public static var readSafariSession: Bool { flag(readSafariKey, default: false) }

    /// Baixar da internet a capa que falta quando ela aparece na tela.
    /// Desligado: so capas ja guardadas; o Enriquecer continua baixando.
    public static var fetchCoversOnDisplay: Bool { flag(coversKey) }

    /// Enriquecimento iniciado no app continua se o app for fechado.
    /// Desligado: fechar o app encerra o processo de enriquecimento.
    public static var enrichSurvivesQuit: Bool { flag(survivesKey) }

    /// Padrao `true` (comportamento historico) quando nunca foi gravada,
    /// salvo quando o item pede outro.
    static func flag(_ key: String, default d: Bool = true) -> Bool {
        PrefStore.shared.get(key, as: Bool.self) ?? d
    }
}
