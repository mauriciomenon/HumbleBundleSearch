import Foundation

/// Log circular em ~/Library/Logs/HumbleBundleSearch.log — arquivo de texto
/// puro, máximo ~1 MB. Quando estoura, guarda a metade mais recente (o fim
/// é o que interessa ao depurar). Mensagens detalhadas que antes iam pra UI
/// (ex.: por que um item ficou "Metadados pendentes") vão pra cá.
public enum Log {
    public static let url: URL = {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/HumbleBundleSearch.log")
    }()
    private static let maxBytes = 1 << 20 // 1 MB
    private static let lock = NSLock()
    private static let fmt: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f
    }()

    /// Anexa uma linha `timestamp categoria: mensagem`.
    public static func write(_ category: String, _ message: String) {
        lock.lock(); defer { lock.unlock() }
        let line = "\(fmt.string(from: Date())) \(category): \(message)\n"
        var data = line.data(using: .utf8) ?? Data()
        let existing = (try? Data(contentsOf: url)) ?? Data()
        if existing.count + data.count > maxBytes {
            // circular: descarta a metade mais antiga e mantém o rabo
            let tail = existing.suffix(maxBytes / 2)
            data = tail + data
        } else {
            data = existing + data
        }
        try? data.write(to: url, options: .atomic)
    }
}
