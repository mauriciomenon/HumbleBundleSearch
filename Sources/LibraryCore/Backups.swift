import Foundation

/// Uma copia da biblioteca na pasta backups/ — todo tipo que o app cria,
/// com o porque dela, a data e o tamanho (a tela lista e apaga qualquer uma).
public struct BackupFile: Sendable, Hashable, Identifiable {
    public var id: URL { url }
    public let url: URL
    public let kind: String
    public let date: Date
    public let bytes: Int64

    /// Tipo legivel pelo prefixo do nome.
    /// "Diária" cobre leves e antigas inteiras; a pref coversOmitted so e lida na restauracao.
    static func kind(of name: String) -> String {
        switch true {
        case name.hasPrefix("completa-"): "Completa (com capas)"
        case name.hasPrefix("library-"): "Diária"
        case name.hasPrefix("pre-migracao-"): "Antes de atualizar o banco"
        case name.hasPrefix("pre-apply-"): "Antes de aplicar correções"
        case name.hasPrefix("pre-capas-"): "Antes de consertar capas"
        case name.hasPrefix("pre-enrich-NAO-CONFERIDO-"): "Enriquecimento não conferido"
        case name.hasPrefix("pre-enrich-run-"): "Enriquecimento em andamento"
        case name.hasPrefix("antes-de-restaurar"): "Antes de restaurar"
        case name.hasPrefix("antes-instalacao-"): "Antes de instalar versão"
        default: "Outra"
        }
    }

    /// Prefixos de copia de seguranca com rotacao por keepSafety.
    static let safetyPrefixes = [
        "pre-migracao-", "pre-apply-", "pre-capas-",
        "antes-de-restaurar", "antes-instalacao-", "pre-enrich-NAO-CONFERIDO-",
    ]
}

public enum Backups {
    /// Todas as copias .sqlite da pasta, mais recente primeiro.
    public static func list(in dir: URL) -> [BackupFile] {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])) ?? []
        return urls.filter { $0.pathExtension == "sqlite" }.compactMap { u in
            let v = try? u.resourceValues(forKeys: Set(keys))
            return BackupFile(url: u, kind: BackupFile.kind(of: u.lastPathComponent),
                              date: v?.contentModificationDate ?? .distantPast,
                              bytes: Int64(v?.fileSize ?? 0))
        }
        .sorted { $0.date > $1.date }
    }

    /// Apaga a copia e os arquivos -wal/-shm dela. So dentro de `dir` —
    /// a biblioteca em uso (fora de backups/) nunca e apagada por aqui.
    public static func delete(_ url: URL, in dir: URL) throws {
        let root = dir.standardizedFileURL.path + "/"
        guard url.standardizedFileURL.path.hasPrefix(root), url.pathExtension == "sqlite" else {
            throw CocoaError(.fileWriteNoPermission)
        }
        try FileManager.default.removeItem(at: url)
        for suffix in ["-wal", "-shm"] {
            let side = URL(fileURLWithPath: url.path + suffix)
            if FileManager.default.fileExists(atPath: side.path) {
                try FileManager.default.removeItem(at: side)
            }
        }
        Log.write("backup", "cópia apagada pelo usuário: \(url.lastPathComponent)")
    }

    /// Tipos de seguranca: ficam as `keep` mais recentes de cada
    /// (keepSafety das prefs; inclui pre-capas que antes crescia pra sempre).
    static func pruneUnrotated(in dir: URL, keep: Int? = nil) {
        let keep = keep ?? BackupPrefs.keepSafety
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        for prefix in BackupFile.safetyPrefixes {
            let all = list(in: dir).filter { $0.url.lastPathComponent.hasPrefix(prefix) }
            guard names.contains(where: { $0.hasPrefix(prefix) }) else { continue }
            for old in all.dropFirst(keep) {
                do { try delete(old.url, in: dir) } catch {
                    Log.write("backup", "cópia antiga não removida \(old.url.lastPathComponent): \(error)")
                }
            }
        }
    }
}
