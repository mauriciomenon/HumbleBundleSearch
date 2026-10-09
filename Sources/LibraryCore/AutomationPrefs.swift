import Foundation

/// Tudo que o app faz SEM um clique explicito passa por aqui — e cada
/// item aparece em Ajustes > "Automação e privacidade" e no rodape da
/// sidebar. Comportamento automatico escondido e indistinguivel de
/// backdoor, por bem-intencionado que seja: ligado por padrao para nao
/// quebrar o que ja funciona, mas sempre visivel e desligavel.
/// UserDefaults do bundle: o agente launchd roda o mesmo binario e le
/// as mesmas chaves.
public enum AutomationPrefs {
    /// Ler o cookie de sessao do Humble no arquivo de cookies do Safari
    /// (sync e vinculo de arquivos). Desligado: so a sessao colada em Ajustes.
    public static var readSafariSession: Bool {
        get { flag("auto.readSafariSession") }
        set { UserDefaults.standard.set(newValue, forKey: "auto.readSafariSession") }
    }

    /// Baixar da internet a capa que falta quando ela aparece na tela.
    /// Desligado: so capas ja guardadas; o Enriquecer continua baixando.
    public static var fetchCoversOnDisplay: Bool {
        get { flag("auto.fetchCoversOnDisplay") }
        set { UserDefaults.standard.set(newValue, forKey: "auto.fetchCoversOnDisplay") }
    }

    /// Enriquecimento iniciado no app continua se o app for fechado.
    /// Desligado: fechar o app encerra o processo de enriquecimento.
    public static var enrichSurvivesQuit: Bool {
        get { flag("auto.enrichSurvivesQuit") }
        set { UserDefaults.standard.set(newValue, forKey: "auto.enrichSurvivesQuit") }
    }

    /// Padrao `true` (comportamento historico) quando a chave nunca foi
    /// gravada — `bool(forKey:)` devolveria false e mudaria tudo calado.
    static func flag(_ key: String) -> Bool {
        UserDefaults.standard.object(forKey: key) as? Bool ?? true
    }
}
