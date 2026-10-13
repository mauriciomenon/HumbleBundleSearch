import Foundation

/// Sessão do Humble persistida em arquivo 0600 no Application Support do app.
/// O cookie nasce no Safari (Cookies.binarycookies) mas depois de capturado
/// fica aqui — o launchd/agente não depende do Safari nem do Keychain
/// (que trava com prompt GUI quando o login.keychain está bloqueado).
/// Cookie expirado (401/403) é invalidado e re-capturado do Safari.
public enum SessionStore {
    public static var fileURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory,
                                 in: .userDomainMask)[0]
            .appendingPathComponent("HumbleBundleSearch/humble_session")
    }

    public static func load() -> String? {
        guard let s = try? String(contentsOf: fileURL, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !s.isEmpty else { return nil }
        return s
    }

    public static func save(_ cookie: String) throws {
        let dir = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // nasce com 0600: write(atomically:) criava 0644 e o chmod
        // depois abria janela legivel — tmp com attrs + rename atomico
        // tmp unico: app e agente salvando juntos nao roubam o tmp
        // um do outro; replaceItemAt e atomico — apagar o arquivo antes
        // abria janela em que a sessao sumia se o move falhasse
        let tmp = dir.appendingPathComponent(
            ".humble_session-\(ProcessInfo.processInfo.globallyUniqueString)")
        guard FileManager.default.createFile(
            atPath: tmp.path, contents: cookie.data(using: .utf8),
            attributes: [.posixPermissions: 0o600])
        else { throw CocoaError(.fileWriteUnknown) }
        do {
            _ = try FileManager.default.replaceItemAt(fileURL,
                                                      withItemAt: tmp)
        } catch {
            // arquivo ainda nao existia — move simples
            try FileManager.default.moveItem(at: tmp, to: fileURL)
        }
    }

    /// Cookie de sessao so de "humblebundle.com" ou subdominio — hasSuffix
    /// sozinho aceitava "evilhumblebundle.com".
    public static func isHumbleDomain(_ domain: String) -> Bool {
        let d = domain.lowercased().drop { $0 == "." }
        return d == "humblebundle.com" || d.hasSuffix(".humblebundle.com")
    }

    public static func clear() {
        try? FileManager.default.removeItem(at: fileURL)
    }

    /// Ordem de resolução: sessão salva → Safari (re-captura + salva) →
    /// Keychain manual (fallback pra quem não usa Safari — promove pro
    /// arquivo também, senão o agente bate no Keychain a cada run).
    public static func resolveCookie() -> String? {
        if let c = load() { return c }
        if let c = SafariCookies.humbleSession() {
            try? save(c)
            return c
        }
        if let c = Keychain.get(account: "humble_session"), !c.isEmpty {
            try? save(c)
            return c
        }
        return nil
    }
}
