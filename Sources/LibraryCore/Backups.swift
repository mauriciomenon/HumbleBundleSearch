import Foundation
import GRDB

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
    public static func delete(_ url: URL, in dir: URL, reason: String = "pelo usuário") throws {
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
        Log.write("backup", "cópia apagada \(reason): \(url.lastPathComponent)")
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

    public struct LimitResult: Sendable, Equatable {
        public let totalBefore: Int64
        public let totalAfter: Int64
        public let removed: [String]
        public let overLimit: Bool
    }

    /// Copias que contam no limite: o snapshot de enriquecimento em andamento
    /// e passageiro (some no fim da rodada) e nao pode empurrar copias boas.
    static func counted(in dir: URL) -> [BackupFile] {
        list(in: dir).filter { !$0.url.lastPathComponent.hasPrefix("pre-enrich-run-") }
    }

    /// Completa com capas: a restauracao de uma diaria repoe as capas dela.
    static func hasCovers(_ url: URL) -> Bool {
        // so leitura: leitura-escrita CRIAVA um arquivo vazio se a copia
        // sumiu no meio (rotacao do agente rodando junto)
        var cfg = Configuration(); cfg.readonly = true
        guard let q = try? DatabaseQueue(path: url.path, configuration: cfg) else { return false }
        defer { try? q.close() }
        return (try? q.read { d in
            try d.tableExists("cover_blobs")
                && Bool.fetchOne(d, sql: "SELECT EXISTS(SELECT 1 FROM cover_blobs)") == true
        }) ?? false
    }

    /// Pasta acima de maxBytes: apaga do mais antigo ao mais novo — seguranca,
    /// depois diarias, depois completas alem de minFull — ate caber. A mais
    /// recente de cada tipo, as 2 antes-de-restaurar (restaurar A e depois B
    /// precisa do estado de antes de A), a completa com capas mais recente e
    /// o enriquecimento em andamento nunca saem; se nao couber, overLimit.
    @discardableResult
    public static func enforceLimit(in dir: URL, maxBytes: Int64, minFull: Int) -> LimitResult {
        let all = counted(in: dir)
        let before = all.reduce(0) { $0 + $1.bytes }
        var total = before
        var removed: [String] = []
        if total > maxBytes {
            // mais novo primeiro PELO NOME (que traz a data), como o resto da
            // rotacao — data de modificacao muda com Finder/Time Machine
            func group(_ prefix: String) -> [BackupFile] {
                all.filter { $0.url.lastPathComponent.hasPrefix(prefix) }
                    .sorted { $0.url.lastPathComponent > $1.url.lastPathComponent }
            }
            // tira as `keep` mais novas e inverte: apaga a mais antiga primeiro
            func older(_ prefix: String, keep: Int) -> [BackupFile] {
                group(prefix).dropFirst(keep).reversed()
            }
            // "antes de restaurar" e "enriquecimento nao conferido" ficam 2:
            // sao a unica volta de uma restauracao/rodada (A depois B)
            let keepTwo: Set<String> = ["antes-de-restaurar", "pre-enrich-NAO-CONFERIDO-"]
            let safety = BackupFile.safetyPrefixes
                .flatMap { older($0, keep: keepTwo.contains($0) ? 2 : 1) }
                .sorted { $0.date < $1.date }
            let fulls = group("completa-")
            let keepF = max(1, minFull)
            var candidates = safety + older("library-", keep: 1)
                + Array(fulls.dropFirst(keepF).reversed())
            // a copia mais nova COM capas nunca sai, de qualquer tipo (completa
            // sem capas apos restauracao que falhou; diarias antigas inteiras)
            let kept = all.filter { b in !candidates.contains { $0.url == b.url } }
            if !kept.contains(where: { $0.url.lastPathComponent.hasPrefix("completa-") && hasCovers($0.url) }),
               let good = candidates.sorted(by: { $0.date > $1.date }).first(where: { hasCovers($0.url) }) {
                candidates.removeAll { $0.url == good.url }
            }
            // so apaga se ISSO chega ao limite: se o que fica (protegido) ja
            // passa, apagar o resto todo dia so destruiria historico sem caber
            let protectedBytes = before - candidates.reduce(0) { $0 + $1.bytes }
            let limit = ByteCountFormatter.string(fromByteCount: maxBytes, countStyle: .file)
            if protectedBytes > maxBytes {
                Log.write("backup", "limite de \(limit): as cópias protegidas já ocupam "
                          + ByteCountFormatter.string(fromByteCount: protectedBytes, countStyle: .file)
                          + "; nada apagado")
                candidates = []
            }
            for b in candidates {
                if total <= maxBytes { break }
                let name = b.url.lastPathComponent
                do { try delete(b.url, in: dir, reason: "pelo limite de \(limit)") } catch {
                    // ja apagada (o agente rodou junto, ou so o -wal falhou):
                    // conta como saida, senao apagaria copias a mais
                    guard !FileManager.default.fileExists(atPath: b.url.path) else {
                        Log.write("backup", "limite de \(limit): \(name) não removida: \(error)")
                        continue
                    }
                }
                total -= b.bytes
                removed.append(name)
                Log.write("backup", "limite de \(limit): removida \(name) "
                          + "(\(ByteCountFormatter.string(fromByteCount: b.bytes, countStyle: .file)))")
            }
        }
        return LimitResult(totalBefore: before, totalAfter: total, removed: removed, overLimit: total > maxBytes)
    }

    /// Ocupacao da pasta contra o limite das prefs (so tamanhos, barato).
    public static func usage(in dir: URL) -> (total: Int64, limit: Int64, overLimit: Bool) {
        let total = counted(in: dir).reduce(0) { $0 + $1.bytes }
        let limit = BackupPrefs.maxBytes
        return (total, limit, total > limit)
    }
}
