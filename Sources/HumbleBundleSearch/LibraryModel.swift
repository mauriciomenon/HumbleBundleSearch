import Foundation
import LibraryCore

@Observable @MainActor
final class LibraryModel {
    var db: LibraryDatabase?
    var purchases: [Purchase] = []
    var items: [ItemRow] = []
    var formats: [String] = []
    var publishers: [String] = []
    var years: [String] = []
    var lastSync: String = ""
    var isBusy = false
    var alertMessage: String?

    var searchText = ""
    var formatFilter: String?
    var publisherFilter: String?
    var yearFilter: String?
    var selectedPurchase: Int64 = 0

    /// mudança nessa chave dispara reload via .task(id:)
    var filterKey: String {
        "\(selectedPurchase)|\(searchText)|\(formatFilter ?? "")|\(publisherFilter ?? "")|\(yearFilter ?? "")"
    }

    func load() async {
        if db == nil {
            guard let url = try? LibraryDatabase.defaultURL(),
                  let db = try? LibraryDatabase(path: url.path) else { return }
            self.db = db
        }
        purchases = (try? await db?.purchases()) ?? []
        formats = (try? await db?.distinctFormats()) ?? []
        publishers = (try? await db?.distinctPublishers()) ?? []
        years = (try? await db?.distinctYears()) ?? []
        await reloadItems()
        if let s = try? await db?.lastSync() { lastSync = s.finishedAt }
    }

    func reloadItems() async {
        do {
            try await Task.sleep(for: .milliseconds(150)) // debounce
            items = try await db?.itemRows(
                purchaseId: selectedPurchase == 0 ? nil : selectedPurchase,
                search: searchText, format: formatFilter,
                publisher: publisherFilter, year: yearFilter) ?? []
        } catch { /* cancelado por keystroke nova */ }
    }

    func enrich() async {
        guard let db else { return }
        isBusy = true
        defer { isBusy = false }
        do {
            let r = try await db.enrichMissing()
            alertMessage = "Enriquecidos: \(r.matched)/\(r.checked)"
                + (r.failed > 0 ? " (\(r.failed) falhas)" : "")
            await load()
        } catch {
            alertMessage = "Falha no enriquecimento: \(error.localizedDescription)"
        }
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
