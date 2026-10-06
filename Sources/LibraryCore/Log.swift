import Foundation

/// Log circular em ~/Library/Logs/HumbleBundleSearch.log — arquivo de texto
/// puro, máximo ~1 MB. Append via FileHandle com flock: a versão anterior
/// lia e regravava o arquivo inteiro a cada linha (até 1 MB por write) e
/// perdia linhas quando app e agente de sync escreviam juntos. Quando
/// estoura, guarda a metade mais recente cortada em limite de linha.
/// Mensagens detalhadas que antes iam pra UI (ex.: por que um item ficou
/// "Metadados pendentes") vão pra cá.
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
        guard let data = line.data(using: .utf8) else { return }
        if !FileManager.default.fileExists(atPath: url.path) {
            FileManager.default.createFile(atPath: url.path, contents: nil)
        }
        guard let h = try? FileHandle(forWritingTo: url) else { return }
        defer { try? h.close() }
        // LOCK_EX serializa app + agente de sync; truncar dentro do lock
        // evita corrida de tamanho entre processos
        flock(h.fileDescriptor, LOCK_EX)
        defer { flock(h.fileDescriptor, LOCK_UN) }
        guard let end = try? h.seekToEnd() else { return }
        try? h.write(contentsOf: data)
        if end + UInt64(data.count) > UInt64(maxBytes) {
            rotate(h)
        }
    }

    /// Descarta a metade antiga alinhando o corte no primeiro '\n' —
    /// nunca parte uma linha (ou um caractere UTF-8) no meio.
    private static func rotate(_ h: FileHandle) {
        let keep = UInt64(maxBytes / 2)
        guard let size = try? h.seekToEnd(), size > keep,
              let _ = try? h.seek(toOffset: size - keep),
              var tail = try? h.readToEnd() else { return }
        if let i = tail.firstIndex(of: UInt8(ascii: "\n")) {
            tail = tail.suffix(from: tail.index(after: i))
        }
        try? h.truncate(atOffset: 0)
        try? h.seek(toOffset: 0)
        try? h.write(contentsOf: tail)
    }
}
