import Foundation

public struct ImportResult: Sendable {
    public var ordersSeen = 0
    public var itemsUpserted = 0
    public var downloadsUpserted = 0
}

public enum ImportError: Error {
    case invalidExport
}

private struct HumbleOrder: Decodable {
    var gamekey: String?
    var product: Product?
    var created: String?
    var amountSpent: Double?
    var currency: String?
    var subproducts: [Subproduct]?

    struct Product: Decodable {
        var humanName: String?
        var machineName: String?
    }
    struct Subproduct: Decodable {
        var machineName: String?
        var humanName: String?
        var url: String?
        var payee: Payee?
        var downloads: [DownloadGroup]?

        struct Payee: Decodable {
            var humanName: String?
            var machineName: String?
        }
        struct DownloadGroup: Decodable {
            var platform: String?
            var downloadStruct: [Entry]?
            struct Entry: Decodable {
                var name: String?
                var fileSize: Int64?
                var md5: String?
                var url: WebURL?
                struct WebURL: Decodable { var web: String? }
            }
        }
    }
}

extension LibraryDatabase {
    /// Importa humble-export.json (array de orders da API do Humble).
    /// Idempotente: upsert por gamekey/machine_name; raw payload de cada
    /// order fica em purchases.remote_payload para re-parse futuro.
    @discardableResult
    public func importHumbleExport(_ data: Data, source: String = "humble-export.json") throws -> ImportResult {
        guard let rawOrders = try JSONSerialization.jsonObject(with: data) as? [Any] else {
            throw ImportError.invalidExport
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let storeId = try upsertStore(name: "humble", url: "https://www.humblebundle.com", country: "us")
        var result = ImportResult()

        for raw in rawOrders {
            guard let orderData = try? JSONSerialization.data(withJSONObject: raw),
                  let rawString = String(data: orderData, encoding: .utf8),
                  let order = try? decoder.decode(HumbleOrder.self, from: orderData),
                  let key = order.gamekey else { continue }
            result.ordersSeen += 1

            let purchaseId = try upsertPurchase(Purchase(
                storeId: storeId,
                remoteKey: key,
                title: order.product?.humanName ?? order.product?.machineName ?? key,
                purchasedAt: order.created,
                totalCents: order.amountSpent.map { Int(($0 * 100).rounded()) },
                currency: order.currency,
                remotePayload: rawString))

            for sub in order.subproducts ?? [] {
                let machine = sub.machineName ?? ""
                let name = sub.humanName ?? machine
                guard !name.isEmpty else { continue }
                var extras: [String: String] = [:]
                if let payee = sub.payee?.humanName { extras["payee"] = payee }
                if let url = sub.url { extras["url"] = url }
                let extrasJSON = extras.isEmpty ? nil
                    : (try? JSONSerialization.data(withJSONObject: extras))
                        .flatMap { String(data: $0, encoding: .utf8) }
                let itemId = try upsertItem(Item(
                    purchaseId: purchaseId, remoteName: name,
                    machineName: machine, extras: extrasJSON))
                result.itemsUpserted += 1

                for group in sub.downloads ?? [] {
                    for entry in group.downloadStruct ?? [] {
                        _ = try upsertDownload(Download(
                            itemId: itemId,
                            format: (entry.name ?? group.platform ?? "unknown").lowercased(),
                            sizeBytes: entry.fileSize,
                            url: entry.url?.web,
                            md5: entry.md5))
                        result.downloadsUpserted += 1
                    }
                }
            }
        }
        try rebuildFTS()
        try recordSync(source: source, purchasesSeen: result.ordersSeen)
        return result
    }
}
