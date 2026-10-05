import Foundation
import LibraryCore

enum SidebarSel: Hashable {
    case all
    case works
    case purchase(Int64)

    var key: String {
        switch self {
        case .all: "all"
        case .works: "works"
        case .purchase(let id): "p\(id)"
        }
    }
}

@Observable @MainActor
final class LibraryModel {
    var db: LibraryDatabase?
    var purchases: [Purchase] = []
    var items: [ItemRow] = []
    var works: [WorkRow] = []
    var formats: [String] = []
    var publishers: [String] = []
    var years: [String] = []
    var lastSync: String = ""
    var isBusy = false
    var alertMessage: String?
    var dataVersion = 0

    var searchText = ""
    var formatFilter: String?
    var publisherFilter: String?
    var yearFilter: String?
    var selection: SidebarSel = .all

    /// mudança nessa chave dispara reload via .task(id:)
    var filterKey: String {
        "\(selection.key)|\(searchText)|\(formatFilter ?? "")|\(publisherFilter ?? "")|\(yearFilter ?? "")"
    }

    func load() async {
        if db == nil {
            guard let url = try? LibraryDatabase.defaultURL(),
                  let db = try? LibraryDatabase(path: url.path) else { return }
            self.db = db
        }
        purchases = (try? await db?.purchases()) ?? []
        works = (try? await db?.workRows()) ?? []
        formats = (try? await db?.distinctFormats()) ?? []
        publishers = (try? await db?.distinctPublishers()) ?? []
        years = (try? await db?.distinctYears()) ?? []
        await reloadItems()
        if let s = try? await db?.lastSync() { lastSync = s.finishedAt }
        dataVersion += 1
    }

    func reloadItems() async {
        do {
            try await Task.sleep(for: .milliseconds(150)) // debounce
            switch selection {
            case .works:
                works = try await db?.workRows() ?? []
            case .all:
                items = try await db?.itemRows(
                    search: searchText, format: formatFilter,
                    publisher: publisherFilter, year: yearFilter) ?? []
            case .purchase(let id):
                items = try await db?.itemRows(
                    purchaseId: id, search: searchText, format: formatFilter,
                    publisher: publisherFilter, year: yearFilter) ?? []
            }
        } catch { /* cancelado por keystroke nova */ }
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

    func mergeWork(from: Int64, into: Int64) async {
        do { try await db?.mergeWork(from: from, into: into); await load() }
        catch { alertMessage = "Merge falhou: \(error.localizedDescription)" }
    }

    func unlinkItem(_ itemId: Int64) async {
        do { try await db?.unlinkItem(itemId); await load() }
        catch { alertMessage = "Desvincular falhou: \(error.localizedDescription)" }
    }

    func assignSeries(workId: Int64, name: String, volume: String?) async {
        do { try await db?.assignSeries(workId: workId, name: name, volume: volume); await load() }
        catch { alertMessage = "Coleção falhou: \(error.localizedDescription)" }
    }
}
