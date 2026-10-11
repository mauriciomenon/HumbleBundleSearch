import Foundation
import GRDB
import Observation

/// Opcoes lidas de forma SINCRONA (tema, fonte, automacao, pastas,
/// ordenacao, colunas): copia em memoria de app_prefs, carregada no
/// `attach` e gravada de volta a cada mudanca, em ordem, fora da main.
/// @Observable: quem le um valor no body re-renderiza quando ele muda —
/// o que o @AppStorage fazia, sem UserDefaults.
@Observable
public final class PrefStore: @unchecked Sendable {
    public static let shared = PrefStore()

    // lock: a UI le do main, o agente/CLI de threads de Task
    @ObservationIgnored private let lock = NSLock()
    @ObservationIgnored private var queue: DatabaseQueue?
    // escrita serial: duas mudancas rapidas chegam ao banco na ordem certa;
    // fora da main porque o banco pode estar ocupado com o enriquecimento
    @ObservationIgnored private let writer = DispatchQueue(label: "PrefStore.writer")
    private var values: [String: String] = [:]

    /// Chaves que versoes antigas guardavam no UserDefaults do app.
    static let legacyKeys = ["appearance", "appTheme", "uiFontSize", "colSidebarFrac",
                             "colMiddleFrac", "itemSort", "purchaseSort",
                             "auto.readSafariSession", "auto.fetchCoversOnDisplay",
                             "auto.enrichSurvivesQuit", "searchFolders"]

    /// Liga ao banco: adota o que ainda estiver no UserDefaults (uma vez,
    /// apagando de la so depois de gravado) e carrega tudo.
    public func attach(_ q: DatabaseQueue, defaults: UserDefaults? = .standard) throws {
        var old: [String: String] = [:]
        for k in Self.legacyKeys {
            guard let v = defaults?.object(forKey: k) else { continue }
            if k == "searchFolders" {
                // formato mais antigo: string JSON '["a"]'
                if let s = v as? String { old[k] = s; continue }
                guard v is [String] else { continue }
            }
            let d = try JSONSerialization.data(withJSONObject: v, options: .fragmentsAllowed)
            old[k] = String(decoding: d, as: UTF8.self)
        }
        // pasta unica de antes da lista de pastas
        if old["searchFolders"] == nil, let f = defaults?.string(forKey: "localFolder"), !f.isEmpty {
            old["searchFolders"] = String(decoding: try JSONEncoder().encode([f]), as: UTF8.self)
        }
        let rows = try q.write { d in
            for (k, v) in old {
                try d.execute(sql: """
                    INSERT OR IGNORE INTO app_prefs(key, value, updated_at)
                    VALUES(?,?,datetime('now'))
                    """, arguments: [k, v])
            }
            return try Row.fetchAll(d, sql: "SELECT key, value FROM app_prefs")
        }
        for k in Self.legacyKeys + ["localFolder"] { defaults?.removeObject(forKey: k) }
        if !old.isEmpty { Log.write("prefs", "opcoes movidas do UserDefaults pro banco: \(old.keys.sorted())") }
        let loaded = Dictionary(rows.map { ($0["key"] as String, $0["value"] as String) },
                                uniquingKeysWith: { a, _ in a })
        lock.withLock { queue = q; values = loaded }
    }

    /// Valor gravado; nil se ausente. Ilegivel vai pro log e vale o padrao
    /// do chamador (a tela precisa de um valor para desenhar).
    public func get<T: Decodable>(_ key: String, as _: T.Type = T.self) -> T? {
        guard let s = lock.withLock({ values[key] }) else { return nil }
        do { return try JSONDecoder().decode(T.self, from: Data(s.utf8)) } catch {
            Log.write("prefs", "opcao \(key) ilegivel (\(s)): \(error)")
            return nil
        }
    }

    public func set<T: Encodable>(_ key: String, _ value: T) {
        let s: String
        do { s = String(decoding: try JSONEncoder().encode(value), as: UTF8.self) } catch {
            Log.write("prefs", "opcao \(key) nao codificavel: \(error)"); return
        }
        let q: DatabaseQueue? = lock.withLock {
            guard values[key] != s else { return nil }
            values[key] = s
            return queue
        }
        guard let q else { return }
        writer.async {
            do {
                try q.write { d in
                    try d.execute(sql: """
                        INSERT INTO app_prefs(key, value, updated_at) VALUES(?,?,datetime('now'))
                        ON CONFLICT(key) DO UPDATE SET value=excluded.value, updated_at=excluded.updated_at
                        """, arguments: [key, s])
                }
            } catch { Log.write("prefs", "opcao \(key) nao gravada: \(error)") }
        }
    }

    /// Espera as gravacoes pendentes (testes; sair do app).
    public func flush() { writer.sync {} }
}

/// Opcoes do app guardadas no banco (tabela app_prefs), nao em
/// UserDefaults: ficam junto da biblioteca, entram no backup diario e
/// voltam com uma restauracao.
extension LibraryDatabase {
    /// Valor gravado; nil se nunca gravado. Valor ilegivel (formato mudou)
    /// LANCA — o chamador decide, em vez de sumir com a opcao em silencio.
    public func pref<T: Decodable>(_ key: String, as type: T.Type) throws -> T? {
        guard let json = try db.read({ d in
            try String.fetchOne(d, sql: "SELECT value FROM app_prefs WHERE key=?",
                                arguments: [key])
        }) else { return nil }
        return try JSONDecoder().decode(T.self, from: Data(json.utf8))
    }

    /// Grava; nil apaga.
    public func setPref<T: Encodable>(_ key: String, _ value: T?) throws {
        guard let value else {
            try db.write { d in
                try d.execute(sql: "DELETE FROM app_prefs WHERE key=?", arguments: [key])
            }
            return
        }
        let json = String(decoding: try JSONEncoder().encode(value), as: UTF8.self)
        try db.write { d in
            try d.execute(sql: """
                INSERT INTO app_prefs(key, value, updated_at) VALUES(?,?,datetime('now'))
                ON CONFLICT(key) DO UPDATE SET value=excluded.value, updated_at=excluded.updated_at
                """, arguments: [key, json])
        }
    }

    /// Copia o valor (ilegivel) de `key` para `key.ilegivel` — preservado
    /// antes que um salvamento novo o sobrescreva.
    public func quarantinePref(_ key: String) throws {
        try db.write { d in
            try d.execute(sql: """
                INSERT OR REPLACE INTO app_prefs(key, value, updated_at)
                SELECT key || '.ilegivel', value, updated_at FROM app_prefs WHERE key = ?
                """, arguments: [key])
        }
    }

    /// Migracao unica de opcoes antigas (lidas do UserDefaults pelo
    /// chamador): grava as que o banco ainda nao tem. O chamador apaga do
    /// UserDefaults DEPOIS desta volta sem erro — nada se perde no meio.
    public func adoptPrefs(_ values: [String: Data]) throws {
        try db.write { d in
            for (key, data) in values {
                try d.execute(sql: """
                    INSERT OR IGNORE INTO app_prefs(key, value, updated_at)
                    VALUES(?,?,datetime('now'))
                    """, arguments: [key, String(decoding: data, as: UTF8.self)])
            }
        }
    }
}
