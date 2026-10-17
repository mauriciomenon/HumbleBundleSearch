import Foundation

extension LibraryDatabase {
    /// Nome de exibicao de um formato de arquivo, igual em toda tela
    /// (chip da lista, Estatisticas): "pdf 2" vira PDF e os rotulos crus do
    /// Humble ("supplement", "installer", "download") viram portugues.
    /// O valor cru continua sendo a chave do filtro; isto e so o texto.
    public static func formatDisplayName(_ format: String) -> String {
        let base = baseFormat(format).lowercased()
        switch base {
        case "supplement": return "Suplemento"
        case "installer": return "Instalador"
        case "download": return "Arquivo"
        default: return base.uppercased()
        }
    }
}
