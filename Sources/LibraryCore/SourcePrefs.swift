import Foundation

/// Fontes de metadados que a pessoa liga/desliga em Ajustes > Metadados.
/// Um grupo por fonte (nao uma chave por site): o portao de rede
/// (RateGate) recusa os hosts de um grupo desligado, entao app, CLI e o
/// agente diario respeitam a mesma escolha — guardada em app_prefs.
/// O Humble nao e grupo: e de onde vem a biblioteca (titulo, editora,
/// capa); desligar nao faz sentido.
public enum MetadataSourceGroup: String, CaseIterable, Identifiable, Sendable {
    case google, openlibrary, apple, brasilapi, publishers, amazon

    public var id: String { rawValue }
    public static let prefKey = "sources.disabled"

    public var title: String {
        switch self {
        case .google: "Google Books"
        case .openlibrary: "Open Library (e capas)"
        case .apple: "Apple Books"
        case .brasilapi: "BrasilAPI / CBL (ISBN brasileiro)"
        case .publishers: "Páginas das editoras"
        case .amazon: "Amazon"
        }
    }

    /// O que a fonte traz e o quanto confiar.
    public var detail: String {
        switch self {
        case .google: "Sinopse, autores, editora, capa. Precisa da chave abaixo."
        case .openlibrary: "Autores, ano, sumário, capas. Aberto e gratuito; cobre pouco ebook novo."
        case .apple: "Livros sem ISBN, por título. Não informa editora; só aceita título idêntico."
        case .brasilapi: "Catálogo da CBL; só consultado para ISBN 978-65 / 978-85."
        case .publishers: "O'Reilly, Packt, No Starch, Manning… Bom dado, mas os sites barram acesso automático com frequência."
        case .amazon: "Menos confiável: só confirma dados de outras fontes, devagar (15 s por livro) e com risco de captcha."
        }
    }

    /// Hosts do grupo — "publishers" e decidido em quem busca a pagina
    /// (qualquer site de editora), nao por host.
    var hosts: [String] {
        switch self {
        case .google: ["www.googleapis.com"]
        case .openlibrary: ["openlibrary.org", "covers.openlibrary.org"]
        case .apple: ["itunes.apple.com"]
        case .brasilapi: ["brasilapi.com.br"]
        case .publishers: []
        case .amazon: ["www.amazon.com", "www.amazon.com.br"]
        }
    }

    static func group(forHost host: String) -> MetadataSourceGroup? {
        allCases.first { $0.hosts.contains(host) }
    }

    /// Ligada por padrao (comportamento de antes).
    public var isEnabled: Bool {
        !(PrefStore.shared.get(Self.prefKey, as: [String].self) ?? []).contains(rawValue)
    }

    public func setEnabled(_ on: Bool) {
        var off = Set(PrefStore.shared.get(Self.prefKey, as: [String].self) ?? [])
        if on { off.remove(rawValue) } else { off.insert(rawValue) }
        PrefStore.shared.set(Self.prefKey, off.sorted())
    }
}

/// Fonte desligada em Ajustes: nao e falha nem "livro nao encontrado" —
/// a cadeia simplesmente pula a fonte.
public struct SourceDisabled: Error, CustomStringConvertible {
    public let group: MetadataSourceGroup
    public var description: String { "\(group.title) desligada em Ajustes" }
}
