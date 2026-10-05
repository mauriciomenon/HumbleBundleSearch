import Foundation
import GRDB

public struct StatPoint: Decodable, FetchableRecord, Sendable, Equatable {
    public var label: String
    public var value: Double
    public init(label: String, value: Double) { self.label = label; self.value = value }
}

public struct LibraryStats: Sendable {
    public var purchasesPerYear: [StatPoint] = []
    public var spendPerYear: [StatPoint] = []
    public var itemsPerPublisher: [StatPoint] = []
    public var filesPerFormat: [StatPoint] = []
    public var totalPurchases = 0
    public var totalItems = 0
    public var totalWorks = 0
    public var totalDownloads = 0
    public var totalBytes: Int64 = 0
}

extension LibraryDatabase {
    public func stats() throws -> LibraryStats {
        try db.read { d in
            var s = LibraryStats()
            s.purchasesPerYear = try StatPoint.fetchAll(d, sql: """
                SELECT substr(purchased_at,1,4) AS label, COUNT(*) AS value
                FROM purchases WHERE purchased_at IS NOT NULL
                GROUP BY label ORDER BY label
                """)
            s.spendPerYear = try StatPoint.fetchAll(d, sql: """
                SELECT substr(purchased_at,1,4) AS label, SUM(total_cents)/100.0 AS value
                FROM purchases WHERE purchased_at IS NOT NULL
                GROUP BY label ORDER BY label
                """)
            let rawPublishers = try StatPoint.fetchAll(d, sql: """
                SELECT COALESCE(e.publisher, json_extract(i.extras,'$.payee'), '(sem editora)') AS label,
                       COUNT(*) AS value
                FROM items i LEFT JOIN editions e ON e.id = i.edition_id
                GROUP BY label
                """)
            // variantes da mesma editora ("O'Reilly" vs "O'Reilly Media") somam junto
            var merged: [String: Double] = [:]
            for p in rawPublishers {
                merged[canonicalPublisher(p.label), default: 0] += p.value
            }
            s.itemsPerPublisher = merged
                .map { StatPoint(label: $0.key, value: $0.value) }
                .sorted { $0.value == $1.value ? $0.label < $1.label
                                               : $0.value > $1.value }
                .prefix(15).map { $0 }
            s.filesPerFormat = try StatPoint.fetchAll(d, sql: """
                SELECT format AS label, COUNT(*) AS value FROM downloads
                GROUP BY format ORDER BY value DESC
                """)
            s.totalPurchases = try Int.fetchOne(d, sql: "SELECT COUNT(*) FROM purchases") ?? 0
            s.totalItems = try Int.fetchOne(d, sql: "SELECT COUNT(*) FROM items") ?? 0
            s.totalWorks = try Int.fetchOne(d, sql: "SELECT COUNT(*) FROM works") ?? 0
            s.totalDownloads = try Int.fetchOne(d, sql: "SELECT COUNT(*) FROM downloads") ?? 0
            s.totalBytes = try Int64.fetchOne(d,
                sql: "SELECT COALESCE(SUM(size_bytes),0) FROM downloads") ?? 0
            return s
        }
    }
}

/// Remove sufixos corporativos pra agrupar variantes da mesma editora.
/// Mantém "Press" (No Starch Press, Cisco Press são os nomes canônicos).
func canonicalPublisher(_ name: String) -> String {
    var s = name.trimmingCharacters(in: .whitespaces)
    let suffixes = [" Media", " Publishing", " Publications", " Books",
                    " Inc.", " Inc", " LLC", " Ltd.", " Ltd", ", LLC", ", Inc."]
    for suf in suffixes where s.hasSuffix(suf) {
        s = String(s.dropLast(suf.count))
        break
    }
    return s.isEmpty ? name : s
}
