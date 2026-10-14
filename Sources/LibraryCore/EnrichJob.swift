import Foundation
import GRDB

/// Enrich em processo separado (`--enrich` no proprio binario). O estado
/// de cada execucao — pid, fase, resultado — mora na tabela `job_runs` do
/// banco (antes: enrich-status.json + enrich-result.json, sem historico).
/// O app le de la para mostrar o progresso e mata pelo pid no Cancelar.
/// Fechar o app nao encerra o filho (salvo opcao em Ajustes) — cada item
/// commita sozinho, nada se perde. Na proxima abertura o app "adota" uma
/// execucao aberta cujo pid ainda vive.
///
/// Fica em arquivo SO o flock: e o primitivo certo para exclusao entre
/// processos — o kernel solta o lock quando o processo morre, inclusive
/// num crash; uma linha de tabela ficaria "presa" ate alguem limpar.
public enum EnrichJob {
    public struct Status: Sendable {
        public var pid: Int32
        public var phase: String
        public var updated: TimeInterval
    }

    public struct Result: Sendable {
        public var updated: TimeInterval
        public var summary: String
    }

    /// Testes apontam o LOCK pra um diretorio temporario.
    /// unsafe: so escrito em setUp/tearDown serial de teste.
    nonisolated(unsafe) static var dirOverride: URL?

    private static var dir: URL {
        dirOverride ?? FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("HumbleBundleSearch", isDirectory: true)
    }

    private static var lockURL: URL { dir.appendingPathComponent("enrich.lock") }

    /// `--daily` roda 09:00 e de novo 09:30 (reserva). App ad-hoc: cada
    /// reinstalacao troca o cdhash e o macOS mata o 1o spawn do agente
    /// (Launch Constraint Violation); o launchd so refaz a constraint no
    /// spawn seguinte. A reserva cobre isso — e pula se o dia ja rodou.
    /// Marca no INICIO: quem morre no spawn nunca chega aqui.
    public static func claimDaily(now: Date = Date()) -> Bool {
        let url = dir.appendingPathComponent("daily.stamp")
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        let today = f.string(from: now)
        if (try? String(contentsOf: url, encoding: .utf8)) == today { return false }
        do {
            try FileManager.default.createDirectory(
                at: dir, withIntermediateDirectories: true)
            try today.write(to: url, atomically: true, encoding: .utf8)
        } catch {
            // sem marca a reserva roda de novo — melhor que pular o dia
            Log.write("job", "falha ao marcar rodada diaria: \(error)")
        }
        return true
    }

    /// Execucao aberta por ESTE processo (o filho).
    nonisolated(unsafe) private static var currentRun: Int64?

    /// Escrita de estado nunca derruba o job: sem banco ou com erro, loga.
    private static func write(_ what: String, _ body: (Database) throws -> Void) {
        guard let q = SharedDatabase.queue else { return }
        do { try q.write(body) }
        catch { Log.write("job", "falha ao gravar \(what): \(error)") }
    }

    /// O filho grava sua fase — a 1a chamada abre a execucao.
    public static func update(_ phase: String) {
        let now = Date()
        write("fase") { d in
            if let id = currentRun {
                try d.execute(sql: """
                    UPDATE job_runs SET phase=?, updated_at=?
                    WHERE id=? AND finished_at IS NULL
                    """, arguments: [phase, now, id])
            }
            // sem execucao aberta deste processo (1a fase, ou a anterior
            // ja foi fechada): abre uma nova — progresso nunca some
            if currentRun == nil || d.changesCount == 0 {
                try d.execute(sql: """
                    INSERT INTO job_runs(kind,pid,phase,started_at,updated_at)
                    VALUES('enrich',?,?,?,?)
                    """, arguments: [getpid(), phase, now, now])
                currentRun = d.lastInsertedRowID
            }
        }
    }

    /// Execucao em curso mais recente (de qualquer processo).
    public static func read() -> Status? {
        guard let q = SharedDatabase.readQueue else { return nil }
        return Log.reading("status do enriquecimento") { try q.read { d -> Status? in
            guard let r = try Row.fetchOne(d, sql: """
                    SELECT pid, phase, updated_at FROM job_runs
                    WHERE kind='enrich' AND finished_at IS NULL
                    ORDER BY id DESC LIMIT 1
                    """) else { return nil }
            let at: Date = r["updated_at"]
            return Status(pid: r["pid"], phase: r["phase"] ?? "",
                          updated: at.timeIntervalSince1970)
        } } ?? nil
    }

    /// O filho grava o resumo final e fecha a execucao.
    public static func finish(_ summary: String) {
        let outcome = summary.hasPrefix("DESFEITO") ? "desfeito" : "ok"
        write("resultado") { d in
            guard let id = currentRun else { return }
            try d.execute(sql: """
                UPDATE job_runs SET finished_at=?, outcome=?, summary=? WHERE id=?
                """, arguments: [Date(), outcome, summary, id])
        }
        currentRun = nil // execucao fechada: a proxima fase abre outra
    }

    /// Ultimo resumo (sobrevive ao processo — o app mostra num box).
    public static func lastResult() -> Result? {
        guard let q = SharedDatabase.readQueue else { return nil }
        return Log.reading("resultado do enriquecimento") { try q.read { d -> Result? in
            guard let r = try Row.fetchOne(d, sql: """
                    SELECT finished_at, summary FROM job_runs
                    WHERE kind='enrich' AND summary IS NOT NULL
                    ORDER BY id DESC LIMIT 1
                    """) else { return nil }
            let at: Date = r["finished_at"]
            return Result(updated: at.timeIntervalSince1970, summary: r["summary"])
        } } ?? nil
    }

    /// Fecha execucoes abertas sem processo vivo (crash, kill, Cancelar)
    /// como "interrompido" — e a do proprio processo, se ainda aberta.
    public static func clear() {
        write("limpeza") { d in
            let open = try Row.fetchAll(d, sql: """
                SELECT id, pid FROM job_runs WHERE kind='enrich' AND finished_at IS NULL
                """)
            for r in open {
                let id: Int64 = r["id"], pid: Int32 = r["pid"]
                guard id == currentRun || !alive(pid) else { continue }
                try d.execute(sql: """
                    UPDATE job_runs SET finished_at=?, outcome='interrompido'
                    WHERE id=? AND finished_at IS NULL
                    """, arguments: [Date(), id])
            }
        }
        currentRun = nil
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
    public static func lockHeld() -> Bool {
        guard let fd = acquireLock() else { return true }
        close(fd)
        return false
    }

    /// flock exclusivo nao-bloqueante: impede dois enriches ao mesmo
    /// tempo (toolbar + `launchd --daily` + CLI manual). O retorno e o
    /// fd a segurar ate o fim do job — `close(fd)` ou a morte do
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

    /// Arquivos JSON da versao antiga — removidos ao abrir o banco novo.
    static func removeLegacyFiles() {
        for f in ["enrich-status.json", "enrich-result.json"] {
            try? FileManager.default.removeItem(at: dir.appendingPathComponent(f))
        }
    }
}
