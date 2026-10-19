import Foundation
import LibraryCore

/// Estado da tela "Baixar livros": opcoes gravadas no banco (app_prefs), o
/// download roda numa Task do modelo (sair da tela nao para) e a previa da
/// organizacao fica aqui ate aplicar.
@Observable @MainActor
final class BooksFolderModel {
    var settings = DownloadSettings() {
        didSet { persist("books.download", settings) }
    }
    var options = OrganizeOptions() {
        didSet { persist("books.organize", options) }
    }
    /// Banco onde as opcoes ficam — so depois de lidas (LibraryModel.loadPrefs).
    private var prefsDB: LibraryDatabase?
    var saveError: String?

    func attach(_ db: LibraryDatabase) { prefsDB = db }

    private func persist<T: Encodable & Sendable>(_ key: String, _ value: T) {
        guard let db = prefsDB else { return }
        Task {
            do { try await db.setPref(key, value) } catch {
                Log.write("download", "opcao \(key) nao gravada: \(error)")
                saveError = "Opção não gravada: \(error.localizedDescription)"
            }
        }
    }

    var summary: (files: Int, have: Int, bytesMissing: Int64, skipped: [String])?
    /// Status do download por loja (com os mesmos formatos/livros escolhidos).
    var storeSummaries: [(store: String, files: Int, have: Int, bytesMissing: Int64)] = []
    var progress: DownloadProgress?
    var report: DownloadReport?
    var error: String?
    private(set) var task: Task<Void, Never>?
    var running: Bool { task != nil }

    var publishers: [(name: String, files: Int)] = []
    var preview: [FileMove]?
    var lastBatch: (batch: Int64, files: Int)?
    var organizeMessage: String?
    /// Aplicar/Desfazer em andamento: clique duplo rodava duas vezes (o
    /// segundo desfazia o lote anterior, ou destrocava uma troca).
    private(set) var organizing = false

    func refresh(_ db: LibraryDatabase?) async {
        guard let db else { return }
        do {
            summary = try await db.downloadSummary(settings)
            // status por loja: mesmas opcoes (formatos, livros), uma loja por vez
            var per: [(store: String, files: Int, have: Int, bytesMissing: Int64)] = []
            for store in try await db.storeNames() {
                var s = settings
                s.store = store
                let r = try await db.downloadSummary(s)
                if r.files > 0 { per.append((store, r.files, r.have, r.bytesMissing)) }
            }
            storeSummaries = per
            publishers = try await db.organizePublishers(root: settings.root)
            lastBatch = try await db.lastOrganizeBatch()
        } catch {
            self.error = error.localizedDescription
            Log.write("download", "resumo falhou: \(error)")
        }
    }

    /// Baixa so um arquivo (botao "Baixar" da ficha — inclusive extras, como
    /// cupom e instalador). Usa as opcoes de sempre so com item/formato
    /// trocados, sem gravar nada nelas.
    func startOne(_ db: LibraryDatabase?, item: Int64, format: String) {
        var s = settings
        s.onlyItems = [item]
        s.formats = [format]
        s.store = nil // o item ja escolhe; a loja salva na janela nao filtra
        s.maxMB = nil // clique explicito: o limite de tamanho nao vale aqui
        start(db, settings: s)
    }

    /// restauracao em andamento: download gravaria local_path de ids do
    /// banco de antes no banco restaurado
    var refuseStart = false

    func start(_ db: LibraryDatabase?, settings override: DownloadSettings? = nil) {
        guard let db, task == nil else { return }
        guard !refuseStart else { error = "Espere a restauração terminar."; return }
        error = nil; report = nil
        let s = override ?? settings
        task = Task { [weak self] in
            do {
                // torrents/pastas ja baixados (Ajustes → pastas de busca):
                // vincula por tamanho+md5 antes, e o download pula o que casou
                for path in SearchFolders.all {
                    do {
                        let n = try await db.linkLocalFiles(in: URL(fileURLWithPath: path))
                        if n > 0 { Log.write("download", "\(n) arquivos ja baixados vinculados em \(path)") }
                    } catch {
                        Log.write("download", "vincular \(path) falhou: \(error.localizedDescription)")
                    }
                }
                let r = try await db.downloadBooks(s, progress: { p in
                    Task { @MainActor in self?.progress = p }
                })
                self?.report = r
                // livro novo no disco: metadados e capa do proprio arquivo ja
                if r.downloaded > 0 {
                    do { _ = try await db.enrichFromLocalFiles() } catch {
                        Log.write("download", "leitura dos arquivos baixados falhou: \(error)")
                    }
                }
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
        // download rodando ainda vincula copias pelos caminhos de antes
        guard let db, let moves = preview, !moves.isEmpty, !organizing, task == nil else { return }
        organizing = true
        preview = nil // o mesmo plano nao pode ser aplicado de novo
        defer { organizing = false }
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
        guard let db, !organizing, task == nil else { return }
        organizing = true
        defer { organizing = false }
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
