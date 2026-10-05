import Foundation

/// Importador CSV genérico para compras de outras lojas.
/// Cabeçalho obrigatório: `title`. Opcionais:
/// store, bundle, date, total, currency, format, url, size,
/// isbn10, isbn13, publisher, pubdate, pages, author, language
/// (colunas bibliográficas criam work/edition direto → dedup de graça).
extension LibraryDatabase {
    @discardableResult
    public func importCSV(_ data: Data, source: String = "csv") throws -> ImportResult {
        guard let text = String(data: data, encoding: .utf8) else {
            throw ImportError.invalidExport
        }
        let rows = Self.parseCSV(text)
        guard let header = rows.first, header.contains("title") else {
            throw ImportError.invalidExport
        }
        let col = Dictionary(uniqueKeysWithValues: header.enumerated().map { ($1, $0) })
        func v(_ row: [String], _ name: String) -> String? {
            guard let i = col[name], i < row.count else { return nil }
            let s = row[i].trimmingCharacters(in: .whitespaces)
            return s.isEmpty ? nil : s
        }

        var result = ImportResult()
        var purchaseIds: [String: Int64] = [:]

        for row in rows.dropFirst() {
            guard let title = v(row, "title") else { continue }
            let store = v(row, "store") ?? "manual"
            let bundle = v(row, "bundle") ?? "Importado"
            let date = v(row, "date")
            let remoteKey = "\(store)|\(bundle)|\(date ?? "")"

            let purchaseId: Int64
            if let cached = purchaseIds[remoteKey] {
                purchaseId = cached
            } else {
                let storeId = try upsertStore(name: store)
                purchaseId = try upsertPurchase(Purchase(
                    storeId: storeId, remoteKey: remoteKey, title: bundle,
                    purchasedAt: date,
                    totalCents: v(row, "total").flatMap { Int((Double($0) ?? 0) * 100) },
                    currency: v(row, "currency")))
                purchaseIds[remoteKey] = purchaseId
                result.ordersSeen += 1
            }

            let item = Item(purchaseId: purchaseId, remoteName: title,
                            machineName: Self.normalizeTitle(title))
            let itemId = try upsertItem(item)
            result.itemsUpserted += 1

            if let format = v(row, "format") {
                _ = try upsertDownload(Download(
                    itemId: itemId, format: format.lowercased(),
                    sizeBytes: v(row, "size").flatMap { Int64($0) },
                    url: v(row, "url")))
                result.downloadsUpserted += 1
            }

            // colunas bibliográficas → edição real + dedup por ISBN
            if v(row, "isbn13") != nil || v(row, "isbn10") != nil || v(row, "publisher") != nil {
                var d = EditionDraft()
                d.title = title
                d.isbn10 = v(row, "isbn10")
                d.isbn13 = v(row, "isbn13")
                d.publisher = v(row, "publisher")
                d.pubDate = v(row, "pubdate")
                d.pages = v(row, "pages").flatMap { Int($0) }
                d.language = v(row, "language")
                if let a = v(row, "author") { d.authors = [a] }
                var linked = item
                linked.id = itemId
                try apply(d, to: linked)
            }
        }
        try rebuildFTS()
        try recordSync(source: source, purchasesSeen: result.ordersSeen)
        return result
    }

    /// Parser CSV mínimo RFC4180 (aspas, vírgula, \r\n).
    static func parseCSV(_ s: String) -> [[String]] {
        var rows: [[String]] = []
        var row: [String] = []
        var field = ""
        var inQuotes = false
        var i = s.startIndex
        func endRow() {
            row.append(field)
            field = ""
            if row.count > 1 || !(row.first?.isEmpty ?? true) { rows.append(row) }
            row = []
        }
        while i < s.endIndex {
            let ch = s[i]
            if inQuotes {
                if ch == "\"" {
                    let n = s.index(after: i)
                    if n < s.endIndex && s[n] == "\"" {
                        field.append("\"")
                        i = n
                    } else {
                        inQuotes = false
                    }
                } else {
                    field.append(ch)
                }
            } else {
                switch ch {
                case "\"": inQuotes = true
                case ",": row.append(field); field = ""
                case "\n": endRow()
                case "\r":
                    let n = s.index(after: i)
                    if n < s.endIndex && s[n] == "\n" { i = n }
                    endRow()
                default: field.append(ch)
                }
            }
            i = s.index(after: i)
        }
        if !field.isEmpty || !row.isEmpty { endRow() }
        return rows
    }
}
