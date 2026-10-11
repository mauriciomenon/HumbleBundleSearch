import Foundation
import GRDB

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
