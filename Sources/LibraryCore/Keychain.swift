import Foundation
import Security

public enum Keychain {
    /// Cada leitura do Keychain com assinatura que mudou (ad-hoc a cada
    /// build) abre um pedido de acesso — e o app lia em todo redesenho dos
    /// Ajustes e em toda chamada ao Google: centenas de pedidos (14/10).
    /// Agora: no maximo UMA leitura por item por processo; set/delete
    /// atualizam a memoria. Ausencia (ou acesso negado) tambem fica
    /// guardada — negar uma vez nao repete o pedido.
    private static let lock = NSLock()
    nonisolated(unsafe) private static var cache: [String: String?] = [:]

    /// Testes: esquece o que foi lido.
    static func resetCache() { lock.withLock { cache = [:] } }
    /// Testes trocam a leitura real (que tocaria o Keychain do usuario).
    /// Smoke (HBS_SMOKE) nunca le: um pedido de acesso sem ninguem pra
    /// clicar travava a thread principal ate o timeout (14/10).
    nonisolated(unsafe) static var reader: (String) -> String? = {
        ProcessInfo.processInfo.environment["HBS_SMOKE"] == nil ? read(account: $0) : nil
    }

    /// Guarda segredo como generic password. App não é sandboxed — funciona
    /// tanto no CLI (--sync) quanto no app empacotado.
    @discardableResult
    public static func set(_ value: String, account: String) -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "com.menon.humblebundlesearch",
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
        var attrs = query
        attrs[kSecValueData as String] = Data(value.utf8)
        let status = SecItemAdd(attrs as CFDictionary, nil)
        if status != errSecSuccess {
            Log.write("keychain", "set \(account): falhou (\(status))")
        }
        lock.withLock { cache[account] = status == errSecSuccess ? .some(value) : .some(nil) }
        return status == errSecSuccess
    }

    /// Remove o item — "Apagar chave" escrevia "" e o item fantasma
    /// mantinha o botão de apagar visível pra sempre.
    @discardableResult
    public static func delete(account: String) -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "com.menon.humblebundlesearch",
            kSecAttrAccount as String: account,
        ]
        let status = SecItemDelete(query as CFDictionary)
        lock.withLock { cache[account] = .some(nil) }
        return status == errSecSuccess || status == errSecItemNotFound
    }

    public static func get(account: String) -> String? {
        if let hit = lock.withLock({ cache[account] }) { return hit }
        let value = reader(account)
        lock.withLock { cache[account] = .some(value) }
        return value
    }

    private static func read(account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "com.menon.humblebundlesearch",
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
