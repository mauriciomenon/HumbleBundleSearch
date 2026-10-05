import Foundation
import LibraryCore

@Observable @MainActor
final class LibraryModel {
    var db: LibraryDatabase?
    var purchases: [Purchase] = []
    var items: [ItemRow] = []
    var lastSync: String = ""
    var isBusy = false
    var alertMessage: String?

    func load() async {
        if db == nil {
            guard let url = try? LibraryDatabase.defaultURL(),
                  let db = try? LibraryDatabase(path: url.path) else { return }
            self.db = db
        }
        purchases = (try? await db?.purchases()) ?? []
        await reloadItems()
        if let s = try? await db?.lastSync() { lastSync = s.finishedAt }
    }

    func reloadItems(purchaseId: Int64? = nil) async {
        items = (try? await db?.itemRows(purchaseId: purchaseId)) ?? []
    }

    func importFile(_ url: URL) async {
        guard let db else { return }
        isBusy = true
        defer { isBusy = false }
        do {
            let r = try await db.importHumbleExport(try Data(contentsOf: url))
            alertMessage = "\(r.ordersSeen) compras, \(r.itemsUpserted) itens, \(r.downloadsUpserted) arquivos"
            await load()
        } catch {
            alertMessage = "Falha na importação: \(error.localizedDescription)"
        }
    }
}
