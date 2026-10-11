import Foundation
import LibraryCore

/// Estado da tela "Baixar livros": opcoes gravadas em UserDefaults, o
/// download roda numa Task do modelo (sair da tela nao para) e a previa da
/// organizacao fica aqui ate aplicar.
@Observable @MainActor
final class BooksFolderModel {
    var settings: DownloadSettings = load("books.download") ?? DownloadSettings() {
        didSet { save(settings, "books.download") }
    }
    var options: OrganizeOptions = load("books.organize") ?? OrganizeOptions() {
        didSet { save(options, "books.organize") }
    }

    var summary: (files: Int, have: Int, bytesMissing: Int64)?
    var progress: DownloadProgress?
    var report: DownloadReport?
    var error: String?
    private(set) var task: Task<Void, Never>?
    var running: Bool { task != nil }

    var publishers: [(name: String, files: Int)] = []
    var preview: [FileMove]?
    var lastBatch: (batch: Int64, files: Int)?
    var organizeMessage: String?

    func refresh(_ db: LibraryDatabase?) async {
        guard let db else { return }
        do {
            summary = try await db.downloadSummary(formats: settings.formats,
                                                   items: settings.onlyItems)
            publishers = try await db.organizePublishers(root: settings.root)
            lastBatch = try await db.lastOrganizeBatch()
        } catch {
            self.error = error.localizedDescription
            Log.write("download", "resumo falhou: \(error)")
        }
    }

    func start(_ db: LibraryDatabase?) {
        guard let db, task == nil else { return }
        error = nil; report = nil
        let s = settings
        task = Task { [weak self] in
            do {
                let r = try await db.downloadBooks(s, progress: { p in
                    Task { @MainActor in self?.progress = p }
                })
                self?.report = r
            } catch {
                self?.error = error.localizedDescription
                Log.write("download", "parou: \(error)")
            }
            self?.task = nil
            self?.progress = nil
            await self?.refresh(db)
        }
    }

    func stop() { task?.cancel() }

    func makePreview(_ db: LibraryDatabase?) async {
        guard let db else { return }
        do {
            preview = try await db.organizePlan(root: settings.root, options: options)
            organizeMessage = nil
        } catch {
            organizeMessage = "Prévia falhou: \(error.localizedDescription)"
        }
    }

    func apply(_ db: LibraryDatabase?) async {
        guard let db, let moves = preview, !moves.isEmpty else { return }
        do {
            let r = try await db.applyOrganize(moves)
            organizeMessage = r.failures.isEmpty
                ? "\(moves.count) arquivos organizados."
                : "\(moves.count - r.failures.count) organizados, \(r.failures.count) falharam: "
                  + r.failures.prefix(3).joined(separator: "; ")
        } catch {
            organizeMessage = "Organização falhou: \(error.localizedDescription)"
        }
        preview = nil
        await refresh(db)
    }

    func undo(_ db: LibraryDatabase?) async {
        guard let db else { return }
        do {
            let r = try await db.undoLastOrganize()
            organizeMessage = r.failures.isEmpty
                ? "\(r.restored) arquivos voltaram ao lugar anterior."
                : "\(r.restored) voltaram, \(r.failures.count) não: "
                  + r.failures.prefix(3).joined(separator: "; ")
        } catch {
            organizeMessage = "Desfazer falhou: \(error.localizedDescription)"
        }
        preview = nil
        await refresh(db)
    }
}

private func load<T: Decodable>(_ key: String) -> T? {
    guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
    do { return try JSONDecoder().decode(T.self, from: data) } catch {
        Log.write("ui", "opcao \(key) ilegivel, usando padrao: \(error)")
        return nil
    }
}

private func save<T: Encodable>(_ value: T, _ key: String) {
    do { UserDefaults.standard.set(try JSONEncoder().encode(value), forKey: key) } catch {
        Log.write("ui", "opcao \(key) nao gravada: \(error)")
    }
}
