import Foundation

/// Estado do enrich em processo separado (`--enrich` no próprio
/// binário): o filho grava `pid + fase` neste JSON dentro de
/// Application Support; o app lê para mostrar o progresso e mata pelo
/// pid no Cancelar. Fechar o app não encerra o filho — cada item
/// commita sozinho (WAL), nada se perde. Na próxima abertura o app
/// "adota" um status cujo pid ainda vive e volta a mostrar/matar o job.
public enum EnrichJob {
    public struct Status: Codable, Sendable {
        public var pid: Int32
        public var phase: String
        public var updated: TimeInterval
    }

    /// Testes apontam pra um diretorio temporario — o default e o
    /// Application Support real, onde o status sobrevive ao processo.
    /// unsafe: so escrito em setUp/tearDown serial de teste.
    nonisolated(unsafe) static var dirOverride: URL?

    private static var dir: URL {
        dirOverride ?? FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("HumbleBundleSearch", isDirectory: true)
    }

    public static var statusURL: URL {
        dir.appendingPathComponent("enrich-status.json")
    }

    /// Arquivo só existe pro flock — o conteúdo não importa.
    private static var lockURL: URL {
        dir.appendingPathComponent("enrich.lock")
    }

    /// Relatorio do fim do job — separado do status vivo porque o
    /// status some com o processo e o resumo precisa sobreviver pra
    /// o app mostrar num box. Kill/crash nao gera resultado.
    public struct Result: Codable, Sendable {
        public var updated: TimeInterval
        public var summary: String
    }

    public static var resultURL: URL {
        dir.appendingPathComponent("enrich-result.json")
    }

    /// O filho grava o resumo final — o app le quando o processo morre.
    public static func finish(_ summary: String) {
        let r = Result(updated: Date().timeIntervalSince1970,
                       summary: summary)
        try? JSONEncoder().encode(r).write(to: resultURL, options: .atomic)
    }

    public static func lastResult() -> Result? {
        guard let d = try? Data(contentsOf: resultURL) else { return nil }
        return try? JSONDecoder().decode(Result.self, from: d)
    }

    /// Job vivo? O pid sozinho nao basta: se o filho crashou, o pid
    /// pode ter sido reusado por outro processo e o Cancelar mataria
    /// um inocente. So conta como vivo se o pid existe E alguem segura
    /// o flock (o filho segura ate morrer — o kernel solta na morte).
    public static func alive(_ pid: Int32) -> Bool {
        guard kill(pid, 0) == 0 || errno == EPERM else { return false }
        return lockHeld()
    }

    /// Sonda o flock: se conseguimos pegar, ninguem roda — solta na hora.
    /// ponytail: a sonda segura o lock por microssegundos; um enrich
    /// iniciando exatamente nesse instante desiste ("ja rodando").
    static func lockHeld() -> Bool {
        guard let fd = acquireLock() else { return true }
        close(fd)
        return false
    }

    /// O filho grava sua fase — atômico (tmp + rename), nunca truncado.
    public static func update(_ phase: String) {
        let s = Status(pid: getpid(), phase: phase,
                       updated: Date().timeIntervalSince1970)
        try? JSONEncoder().encode(s)
            .write(to: statusURL, options: .atomic)
    }

    public static func read() -> Status? {
        guard let d = try? Data(contentsOf: statusURL) else { return nil }
        return try? JSONDecoder().decode(Status.self, from: d)
    }

    public static func clear() {
        try? FileManager.default.removeItem(at: statusURL)
    }

    /// flock exclusivo não-bloqueante: impede dois enriches ao mesmo
    /// tempo (toolbar + `launchd --daily` + CLI manual). O retorno é o
    /// fd a segurar até o fim do job — `close(fd)` ou a morte do
    /// processo soltam o lock automaticamente.
    public static func acquireLock() -> Int32? {
        let fd = open(lockURL.path, O_CREAT | O_RDWR, 0o600)
        guard fd >= 0 else { return nil }
        if flock(fd, LOCK_EX | LOCK_NB) != 0 {
            close(fd)
            return nil
        }
        return fd
    }
}
