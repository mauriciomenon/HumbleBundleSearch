import Foundation

/// Log circular em ~/Library/Application Support/HumbleBundleSearch/atividade.log
/// — arquivo de texto puro, máximo ~4 MB. Escrita por open(2) O_WRONLY|O_CREAT|O_APPEND sob
/// flock: atômico entre app e agente de sync, sem ler o arquivo inteiro a
/// cada linha e sem a janela de truncamento do createFile. Quando estoura,
/// guarda a metade mais recente cortada em limite de linha — o handle
/// write-only não serve pra ler (EBADF), a rotação usa Data(contentsOf:).
/// Mensagens detalhadas que antes iam pra UI (ex.: por que um item ficou
/// "Metadados pendentes") vão pra cá.
public enum Log {
    public static let url: URL = {
        // testes (swift test) gravavam no log REAL do usuario — linhas de
        // "enrich" falsas confundiam o diagnostico. Runner de teste → tmp
        let runner = ProcessInfo.processInfo.processName
        if runner == "xctest" || runner.hasPrefix("swiftpm-testing") {
            return FileManager.default.temporaryDirectory
                .appendingPathComponent("HumbleBundleSearch-tests.log")
        }
        // o log fica na pasta de dados do app (junto do banco), onde a
        // janela "Registro de atividade" o le. Antes: ~/Library/Logs.
        let fm = FileManager.default
        let dir = (try? fm.url(for: .applicationSupportDirectory, in: .userDomainMask,
                               appropriateFor: nil, create: true))?
            .appendingPathComponent("HumbleBundleSearch", isDirectory: true)
            ?? fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs")
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let new = dir.appendingPathComponent("atividade.log")
        let old = fm.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/HumbleBundleSearch.log")
        // migra o historico uma vez
        if !fm.fileExists(atPath: new.path), fm.fileExists(atPath: old.path) {
            try? fm.moveItem(at: old, to: new)
        }
        return new
    }()
    private static let maxBytes = 4 << 20 // 4 MB: e a trilha de auditoria
    private static let lock = NSLock()
    private static let fmt: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        // sem POSIX, calendário não-gregoriano gera ano errado no timestamp
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()

    /// Anexa uma linha `timestamp categoria: mensagem`.
    /// Leitura cuja falha devolve nil MAS fica no log — em vez de try?,
    /// que fazia erro de banco parecer "nao tem".
    public static func reading<T>(_ what: String, _ f: () throws -> T) -> T? {
        do { return try f() } catch {
            write("db", "ler \(what) falhou: \(error)")
            return nil
        }
    }

    public static func write(_ category: String, _ message: String) {
        writeLine(to: url, maxBytes: maxBytes,
                  category: category, message: message)
    }

    /// Núcleo com destino/limite parametrizáveis — o teste exercita a
    /// rotação num arquivo temporário em vez de poluir o log real.
    static func writeLine(to file: URL, maxBytes: Int,
                          category: String, message: String) {
        lock.lock(); defer { lock.unlock() }
        let line = "\(fmt.string(from: Date())) \(category): \(Redact.secrets(message))\n"
        guard let data = line.data(using: .utf8) else { return }
        // O_APPEND: create+append atômico, sem truncar arquivo existente
        let fd = open(file.path, O_WRONLY | O_CREAT | O_APPEND, 0o600)
        guard fd >= 0 else { return }
        defer { close(fd) }
        // LOCK_EX serializa app + agente de sync; EINTR repete em vez
        // de seguir sem lock (rotação concorrente corrompia o arquivo)
        while flock(fd, LOCK_EX) == -1, errno == EINTR {}
        defer { flock(fd, LOCK_UN) }
        var st = stat()
        if fstat(fd, &st) != 0 { st.st_size = 0 } // sem tamanho, sem rotação
        writeAll(fd, data)
        if st.st_size + off_t(data.count) > maxBytes {
            rotate(file, maxBytes: maxBytes)
        }
    }

    /// write(2) pode devolver menos bytes (fs cheio/quota) ou -1 com
    /// EINTR — o retorno ignorado perdia linha inteira ou truncava o
    /// trecho preservado na rotação.
    private static func writeAll(_ fd: Int32, _ data: Data) {
        data.withUnsafeBytes { buf in
            var off = 0
            while off < buf.count, let base = buf.baseAddress {
                let n = Darwin.write(fd, base + off, buf.count - off)
                if n > 0 { off += n }
                else if n == -1 && errno == EINTR { continue }
                else { break } // erro real: sem retry cego
            }
        }
    }

    /// Descarta a metade antiga alinhando o corte no primeiro '\n' —
    /// nunca parte uma linha (ou um caractere UTF-8) no meio.
    /// Chamado só sob flock: leitores concorrentes podem ver a janela
    /// de truncamento, escritores não (estão bloqueados no lock).
    private static func rotate(_ file: URL, maxBytes: Int) {
        guard let all = try? Data(contentsOf: file) else { return }
        var tail = all.suffix(maxBytes / 2)
        if let i = tail.firstIndex(of: UInt8(ascii: "\n")) {
            tail = tail[tail.index(after: i)...]
        }
        let fd = open(file.path, O_WRONLY | O_TRUNC)
        guard fd >= 0 else { return }
        defer { close(fd) }
        writeAll(fd, Data(tail))
    }
}
