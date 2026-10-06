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
        try cookie.write(to: fileURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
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
