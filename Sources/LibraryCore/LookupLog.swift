import Foundation
import GRDB

/// Registro unico de "ja procurei isto e nao achei" — substitui as marcas
/// soltas no extras (upgrade_tried, fill_tried, meta_tried, pub_try,
/// pub_fail), cada uma com sua regra: 30 dias fixos em umas, 3 falhas em
/// outra. Resultado: ou re-tentava demais ou travava (165 esqueletos
/// presos 30 dias depois de uma rodada sem fonte boa).
///
/// Regra unica: cada busca sem resultado espera mais (7 → 30 → 90 → 180
/// dias). "Nao existe mesmo" (404 da pagina da editora) = nunca mais.
/// Ninguem respondeu (offline, fontes barradas) NAO e registrado — ver
/// MetadataSources.Unreachable. Fonte nova → `clearLookups` libera tudo.
public enum LookupStep: String, Sendable, CaseIterable {
    case skeletonUpgrade = "skeleton_upgrade"   // identificar livro so-titulo
    case workFill = "work_fill"                 // autor/sinopse faltando
    case meta = "meta"                          // sinopse por ISBN (precisa do Google)
    case metaOL = "meta_ol"                     // registro de edicao do OpenLibrary (lugar/sumario)
    case publisher = "publisher"                // pagina da editora
    case corroborate = "corroborate"            // todas as fontes por ISBN (refinamento)
    case cover = "cover"                        // baixar a capa da URL gravada
}

extension LibraryDatabase {
    /// Espera depois da N-esima busca sem resultado.
    static func backoff(attempts: Int) -> TimeInterval {
        let days: Double = switch attempts {
        case ...1: 7
        case 2: 30
        case 3: 90
        default: 180
        }
        return days * 86400
    }

    /// Condicao SQL "esta na hora de tentar": sem registro, ou o prazo
    /// do registro passou. Registro com next_at NULL = nunca mais.
    static func dueSQL(subject: String, id: String, step: LookupStep) -> String {
        """
        NOT EXISTS (SELECT 1 FROM lookups lk
                    WHERE lk.subject = '\(subject)' AND lk.subject_id = \(id)
                      AND lk.step = '\(step.rawValue)'
                      AND (lk.next_at IS NULL OR lk.next_at > datetime('now')))
        """
    }

    /// Busca feita e sem resultado: soma tentativa e agenda a proxima.
    /// `permanent` (pagina 404): nunca mais tenta.
    static func noteMiss(_ d: Database, subject: String, id: Int64,
                         step: LookupStep, permanent: Bool = false,
                         now: Date = Date()) throws {
        let attempts = (try Int.fetchOne(d, sql: """
            SELECT attempts FROM lookups
            WHERE subject = ? AND subject_id = ? AND step = ?
            """, arguments: [subject, id, step.rawValue]) ?? 0) + 1
        let next: Date? = permanent ? nil : now.addingTimeInterval(backoff(attempts: attempts))
        try d.execute(sql: """
            INSERT INTO lookups(subject, subject_id, step, attempts, last_at, next_at)
            VALUES(?,?,?,?,?,?)
            ON CONFLICT(subject, subject_id, step) DO UPDATE SET
                attempts = excluded.attempts, last_at = excluded.last_at,
                next_at = excluded.next_at
            """, arguments: [subject, id, step.rawValue, attempts,
                             sqliteDate(now), next.map(sqliteDate)])
    }

    /// Achou: o registro de falhas daquele passo some.
    static func noteHit(_ d: Database, subject: String, id: Int64,
                        step: LookupStep) throws {
        try d.execute(sql: """
            DELETE FROM lookups WHERE subject = ? AND subject_id = ? AND step = ?
            """, arguments: [subject, id, step.rawValue])
    }

    /// Fonte nova ou regra melhor: libera re-tentativa de um passo (ou de
    /// todos), sem migracao escrita a mao. Mantem os "nunca mais".
    public func clearLookups(_ step: LookupStep? = nil) throws {
        try db.write { d in
            if let step {
                try d.execute(sql: "DELETE FROM lookups WHERE step = ? AND next_at IS NOT NULL",
                              arguments: [step.rawValue])
            } else {
                try d.execute(sql: "DELETE FROM lookups WHERE next_at IS NOT NULL")
            }
        }
    }

    /// Formato do datetime('now') do SQLite (UTC) — compara como texto.
    static func sqliteDate(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f.string(from: d)
    }
}
