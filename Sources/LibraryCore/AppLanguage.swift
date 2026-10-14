import Foundation

/// Idioma do app. Padrao: segue o macOS. A escolha em Ajustes grava
/// `AppleLanguages` SO no dominio do app (o mecanismo padrao do macOS
/// para idioma por app) e vale ao reabrir. Hoje muda os menus do sistema;
/// os textos proprios do app seguem em portugues ate a traducao existir.
public enum AppLanguage: String, CaseIterable, Identifiable, Sendable {
    case system = "", ptBR = "pt-BR", enUS = "en-US", esAR = "es-AR"

    public var id: String { rawValue }
    public static let key = "AppleLanguages"

    public var title: String {
        switch self {
        case .system: "Seguir o sistema"
        case .ptBR: "Português (Brasil)"
        case .enUS: "English (US)"
        case .esAR: "Español (Argentina)"
        }
    }

    /// Escolha gravada no dominio do app (`persistentDomain(forName:)`);
    /// o valor global do macOS nao conta como escolha.
    public static func selected(inAppDomain dom: [String: Any]?) -> AppLanguage {
        guard let first = (dom?[key] as? [String])?.first else { return .system }
        return allCases.first { $0 != .system && $0.rawValue == first } ?? .system
    }

    public static func apply(_ lang: AppLanguage, to defaults: UserDefaults) {
        if lang == .system { defaults.removeObject(forKey: key) }
        else { defaults.set([lang.rawValue], forKey: key) }
    }
}
