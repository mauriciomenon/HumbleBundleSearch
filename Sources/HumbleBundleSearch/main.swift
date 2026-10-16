import AppKit
import Foundation
import SwiftUI
import LibraryCore

/// Exit code mutável compartilhado com a Task.detached do CLI — o
/// semáforo garante a leitura só depois do signal.
private final class ExitBox: @unchecked Sendable {
    var code: Int32 = 0
    var done = false
}

/// Roda um modo CLI e sai com o exit code. Task.detached porque o init()
/// do App é @MainActor; o RunLoop.main é bombeado até terminar — o
/// WKWebView do --compare entrega callbacks na main queue e sema.wait()
/// puro travava a main (inócuo pros modos sem webview).
/// Corpo compartilhado do enrich em processo separado: flock + status
/// file + resumo final em `enrich-result.json` (o app mostra num box).
/// `false` = ja existe enrich rodando (lock ocupado).
/// Lote escolhido no app (pendentes/selecionados): o livro inteiro de cada
/// um, no processo separado e DENTRO do guarda — antes rodava no app sem
/// conferencia nenhuma (o caminho do incidente dos 96 ISBNs).
/// Comando que muda dados em lote (--refine, --corroborate, --repair
/// --apply, --reenrich --apply): o mesmo lock do enriquecimento (nao roda
/// junto com o --daily) e a copia do dia antes. nil = lock ocupado.
private func lockedWithBackup<T>(_ db: LibraryDatabase,
                                 _ work: () async throws -> T) async throws -> T? {
    guard let lockFd = EnrichJob.acquireLock() else {
        print("já há um enriquecimento em andamento — tente depois")
        return nil
    }
    defer { close(lockFd) }
    let dir = db.path.map(LibraryDatabase.backupDir(for:)) ?? FileManager.default.temporaryDirectory
    try await db.dailyBackup(dir: dir) // sem copia, nao mexe
    // a copia do dia pode ser das 08:00; antes de ALTERAR em lote, uma
    // copia de agora (as 3 mais recentes ficam — rotateBackups)
    let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "")
    try await db.snapshot(to: dir.appendingPathComponent("pre-apply-\(stamp).sqlite"))
    return try await work()
}

/// Dentro do guarda de dano (o mesmo do --daily): refinar/corroborar que
/// perder ISBN, autor ou sinopse e desfeito so nos livros afetados.
private func guardedCLI<T: Sendable>(_ db: LibraryDatabase,
                                     _ work: @Sendable () async throws -> T) async throws
    -> (T?, LibraryDatabase.Damage) {
    let dir = db.path.map(LibraryDatabase.backupDir(for:)) ?? FileManager.default.temporaryDirectory
    let r = try await db.guarded(snapshotDir: dir, work)
    return (r.result, r.damage)
}

private func runEnrichItemsJob(_ db: LibraryDatabase, _ ids: [Int64]) async throws -> Bool {
    guard let lockFd = EnrichJob.acquireLock() else { return false }
    defer { close(lockFd); EnrichJob.clear() }
    let dir = db.path.map(LibraryDatabase.backupDir(for:))
        ?? FileManager.default.temporaryDirectory
    do { try await db.dailyBackup(dir: dir) } catch {
        Log.write("backup", "copia diaria (lote) falhou: \(error)")
    }
    let (out, damage) = try await db.guarded(snapshotDir: dir) { () async throws -> Int in
        var changed = 0
        // completos que so carregavam a marca de esqueleto: sem rede
        try await db.mergeFoldedAuthors()
        if try await db.promoteCompleteSkeletons() > 0 { changed += 1 }
        for (n, id) in ids.enumerated() {
            if Task.isCancelled { break }
            EnrichJob.update("Completando dados \(n + 1)/\(ids.count)…")
            do {
                if let c = try await db.enrichBook(id), !c.isEmpty { changed += 1 }
            } catch is CancellationError { break } catch {
                Log.write("enrich", "livro \(id): \(error)")
            }
        }
        return changed
    }
    let summary = out.map { "\($0)/\(ids.count) livros com dado novo" }
        ?? ("DESFEITO pela proteção: o lote teria piorado dados (\(damage.summary)).")
    print("enrich-items: " + summary)
    EnrichJob.finish(summary)
    return true
}

private func runEnrichJob(_ db: LibraryDatabase) async throws -> Bool {
    guard let lockFd = EnrichJob.acquireLock() else { return false }
    defer { close(lockFd); EnrichJob.clear() }
    EnrichJob.update("Copiando a biblioteca (segurança)…")
    let dir = db.path.map(LibraryDatabase.backupDir(for:))
        ?? FileManager.default.temporaryDirectory
    // copia do dia antes de mexer + guarda: se o enrich perder/trocar
    // dado bom, o banco volta sozinho ao estado de antes
    // sem copia o guarda ainda protege (snapshot proprio), mas a falha
    // precisa aparecer no log — antes sumia
    do { try await db.dailyBackup(dir: dir) } catch {
        Log.write("backup", "copia diaria do agente falhou: \(error)")
    }
    let (out, damage) = try await db.guarded(snapshotDir: dir) {
        try await db.enrichAll { phase in
            // cada fase vai pro status file — o app lê e mostra
            EnrichJob.update(phase)
        }
    }
    let pend: Int
    do { pend = try await db.pendingCount() } catch {
        Log.write("enrich", "contar pendentes falhou: \(error)")
        pend = -1
    }
    let summary: String
    if let (r, covers, ol, descs) = out {
        summary = "\(r.matched)/\(r.checked) com metadados"
            + (r.failed > 0 ? ", \(r.failed) falhas" : "")
            + (r.netErrors > 0 ? ", \(r.netErrors) erros de rede" : "")
            + " · \(covers) capas · \(descs) sinopses · OL: \(ol)"
            + " · restam \(pend) pendentes"
    } else {
        summary = "DESFEITO em parte pela proteção: a busca de dados piorou "
            + "dados (\(damage.summary)); só esses livros voltaram ao estado de antes, "
            + "o resto do que foi preenchido ficou."
    }
    print("enrich: " + summary)
    // resumo efemero: result file pro box do app + log acima
    EnrichJob.finish(summary)
    return true
}

private func runCLI(_ label: String,
                    _ work: @escaping @Sendable (LibraryDatabase, ExitBox) async throws -> Void) -> Never {
    let sema = DispatchSemaphore(value: 0)
    let box = ExitBox()
    let task = Task.detached {
        do {
            // HBS_DB: roda o CLI numa CÓPIA do banco — valida reparo em
            // dado real sem arriscar a biblioteca
            let path = try ProcessInfo.processInfo.environment["HBS_DB"]
                ?? LibraryDatabase.defaultURL().path
            let db = try LibraryDatabase(path: path)
            // agente/CLI tambem relem do arquivo antes de ir a rede
            SharedDatabase.attach(db)
            try await work(db, box)
        } catch is LibraryDatabase.SyncAuthError {
            print("sync: sem sessão do Humble — entre na conta em Ajustes → Contas")
            box.code = 1
        } catch {
            print("\(label) failed: \(error)")
            box.code = 1
        }
        box.done = true
        sema.signal()
    }
    // Cancelar / fechar o app manda SIGTERM: sem tratar, o processo morria
    // na hora e o guarda nunca conferia nem desfazia o que ja tinha gravado.
    // Agora cancela a tarefa (os lacos checam Task.isCancelled) e o guarda
    // roda; se nao terminar em 2 min, sai mesmo assim.
    signal(SIGTERM, SIG_IGN)
    let term = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
    term.setEventHandler {
        Log.write(label, "SIGTERM: cancelando e conferindo o que ja foi gravado")
        task.cancel()
        DispatchQueue.main.asyncAfter(deadline: .now() + 120) {
            if let path = try? ProcessInfo.processInfo.environment["HBS_DB"]
                ?? LibraryDatabase.defaultURL().path {
                LibraryDatabase.keepUncheckedSnapshots(in: LibraryDatabase.backupDir(for: path))
            }
            exit(1)
        }
    }
    term.resume()
    while !box.done {
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.1))
    }
    sema.wait()
    exit(box.code)
}

/// Reabre a janela principal no clique no Dock depois de fechada.
/// (WindowGroup não recria janela sozinho — sem isso o app fica
/// rodando invisível, "recolheu e nunca mais abriu".)
final class AppDelegate: NSObject, NSApplicationDelegate {
    var reopenMainWindow: (() -> Void)?

    func applicationWillFinishLaunching(_ notification: Notification) {
        // dica (.help) quase na hora ao passar o mouse — o padrao do macOS
        // espera ~1-2 s e parecia que o botao nao tinha explicacao
        UserDefaults.standard.register(defaults: ["NSInitialToolTipDelay": 100])
    }

    func applicationShouldHandleReopen(_ sender: NSApplication,
                                       hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            if let reopen = reopenMainWindow {
                reopen()
            } else {
                sender.windows.forEach { $0.makeKeyAndOrderFront(nil) }
            }
        }
        return true
    }

    /// Com "continuar enriquecendo com o app fechado" desligado, fechar o
    /// app encerra o filho — nada roda em segundo plano sem o usuario
    /// saber. Cada item ja commitado fica; o resto volta como pendente.
    func applicationWillTerminate(_ notification: Notification) {
        // opcao mudada logo antes de sair ainda estava na fila de gravacao
        PrefStore.shared.flush()
        guard !AutomationPrefs.enrichSurvivesQuit,
              let st = EnrichJob.read(), EnrichJob.alive(st.pid) else { return }
        kill(st.pid, SIGTERM)
        Log.write("enrich", "app fechado: enriquecimento pid \(st.pid) encerrado (Ajustes)")
    }
}

@main
struct HumbleBundleSearchApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @Environment(\.openWindow) private var openWindow

    init() {
        if CommandLine.arguments.contains("--help") || CommandLine.arguments.contains("-h") {
            print("""
            HumbleBundleSearch — biblioteca local de ebooks
              --import <arquivo>  importa humble-export.json ou CSV de outra loja
              --import-kobo [arq] importa a biblioteca do Kobo (Desktop, aparelho ou .sqlite)
              --import-kindle [arq]      idem Kindle (BookData.sqlite ou KindleSyncMetadataCache.xml)
              --import-applebooks [arq]  idem Apple Books (BKLibrary-1-*.sqlite)
              --import-googleplay-takeout <pasta|zip>
                                  importa a exportação "Play Livros" do Google Takeout
              --sync-googleplay   sincroniza o Google Play Livros (conta conectada em Ajustes)
              --import-folder <pasta> --store <loja>
                                  importa livros soltos (PDF/EPUB/MOBI/AZW3/CBZ) comprados fora
              --enrich            enriquece metadados (Google Books + OpenLibrary + capas)
              --sync              sincroniza Humble via API (cookie no Keychain, Ajustes)
              --covers            refaz só as capas tiradas dos arquivos (sem rede; cópia antes)
              --repair            devolve pra fila itens com metadados de outro livro
              --compare <url>     compara um bundle com a biblioteca (tenho/parecido/novo)
              --download          baixa o que falta (opções da janela Baixar livros)
              --linkfiles <dir>   vincula arquivos locais aos downloads (md5 do Humble)
              --export <arquivo>  exporta a biblioteca em CSV (re-importável)
              --shot              renderiza a UI com dados reais em /tmp/hbs-shots (sem abrir janela)
              --help              esta ajuda
              (sem flags)         abre a GUI
            """)
            exit(0)
        }
        if let i = CommandLine.arguments.firstIndex(of: "--import"),
           CommandLine.arguments.indices.contains(i + 1) {
            let path = CommandLine.arguments[i + 1]
            runCLI("import") { db, _ in
                let data = try Data(contentsOf: URL(fileURLWithPath: path))
                let r = path.lowercased().hasSuffix(".csv")
                    ? try await db.importCSV(data, source: path)
                    : try await db.importHumbleExport(data)
                print("import: \(r.ordersSeen) orders, \(r.itemsUpserted) items, \(r.downloadsUpserted) downloads")
            }
        }
        // --import-kobo [arquivo] / --import-kindle / --import-applebooks:
        // sem arquivo, o caminho conhecido do app da plataforma
        for p in EbookPlatform.localApps {
            guard let i = CommandLine.arguments.firstIndex(of: "--import-\(p.rawValue)") else { continue }
            let next = CommandLine.arguments.indices.contains(i + 1) ? CommandLine.arguments[i + 1] : nil
            let url = next.flatMap { $0.hasPrefix("--") ? nil : URL(fileURLWithPath: $0) }
            runCLI("import") { db, box in
                do {
                    let r = try await db.importPlatform(p, try p.read(url))
                    print("import-\(p.rawValue): \(r.books) livros, \(r.files) arquivos sem DRM")
                } catch {
                    // mensagem legivel (permissao de disco) em vez do dump do erro
                    print("import-\(p.rawValue): \(error.localizedDescription)")
                    box.code = 1
                }
            }
        }
        if let i = CommandLine.arguments.firstIndex(of: "--import-googleplay-takeout"),
           CommandLine.arguments.indices.contains(i + 1) {
            let path = CommandLine.arguments[i + 1]
            runCLI("import-googleplay-takeout") { db, box in
                do {
                    let s = try await db.pref("books.download", as: DownloadSettings.self) ?? DownloadSettings()
                    let r = try await db.importGooglePlayTakeout(URL(fileURLWithPath: path), skipping: [s.root])
                    print("import-googleplay-takeout: \(r.platform.books) livros da lista, \(r.folder.files) arquivos enviados")
                    print("  reconhecidos: \(r.recognized.joined(separator: ", "))")
                    print("  ignorados: \(r.ignored.joined(separator: ", "))")
                } catch {
                    print("import-googleplay-takeout: \(error.localizedDescription)")
                    box.code = 1
                }
            }
        }
        if CommandLine.arguments.contains("--sync-googleplay") {
            runCLI("sync-googleplay") { db, box in
                do {
                    let r = try await GooglePlayBooks.sync(into: db)
                    print("sync-googleplay: \(r.books) livros")
                } catch {
                    print("sync-googleplay: \(Redact.secrets(error.localizedDescription))")
                    box.code = 1
                }
            }
        }
        if let i = CommandLine.arguments.firstIndex(of: "--import-folder"),
           CommandLine.arguments.indices.contains(i + 1) {
            let path = CommandLine.arguments[i + 1]
            let store = CommandLine.arguments.firstIndex(of: "--store")
                .flatMap { CommandLine.arguments.indices.contains($0 + 1) ? CommandLine.arguments[$0 + 1] : nil }
            guard let store else {
                print("import-folder: informe a loja com --store <nome> (ex.: --store \"Casa do Código\")")
                exit(2)
            }
            runCLI("import-folder") { db, _ in
                let s = try await db.pref("books.download", as: DownloadSettings.self) ?? DownloadSettings()
                let r = try await db.importFolder(URL(fileURLWithPath: path), store: store, skipping: [s.root])
                print("import-folder: \(r.newBooks) livros novos, \(r.linkedCopies) cópias ligadas, "
                      + "\(r.existing) já existentes, \(r.noISBN) sem ISBN, \(r.files) arquivos")
            }
        }
        if let i = CommandLine.arguments.firstIndex(of: "--probe-reader"),
           CommandLine.arguments.indices.contains(i + 1) {
            let book = URL(fileURLWithPath: CommandLine.arguments[i + 1])
            var done = false
            Task { @MainActor in
                print("probe-reader: \(await ReaderProbe.run(book))")
                done = true
            }
            while !done { _ = RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.05)) }
            exit(0)
        }
        if CommandLine.arguments.contains("--shot") {
            var done = false
            Task { // MainActor: ImageRenderer exige; runloop abaixo deixa a task rodar
                await Snapshot.run()
                done = true
            }
            while !done {
                _ = RunLoop.current.run(mode: .default,
                                        before: Date(timeIntervalSinceNow: 0.05))
            }
            exit(0)
        }
        // o que CADA fonte diz de um ISBN (diagnostico das fontes)
        if let i = CommandLine.arguments.firstIndex(of: "--probe-isbn"),
           CommandLine.arguments.indices.contains(i + 1) {
            let isbn = CommandLine.arguments[i + 1]
            runCLI("probe") { _, _ in
                for s in LibraryDatabase.corroborationSources {
                    do {
                        if let d = try await s.fetch(isbn) {
                            print("\(s.name): \(d.title ?? "-") | \(d.authors.joined(separator: "; ")) | "
                                  + "\(d.publisher ?? "-") | \(d.pubDate ?? "-") | \(d.pages.map(String.init) ?? "-") pág "
                                  + "| isbn \(d.isbn13 ?? "-") | \(d.source)")
                        } else { print("\(s.name): nada") }
                    } catch { print("\(s.name): erro " + Redact.secrets("\(error)")) }
                }
            }
        }
        // ISBN tirado do proprio arquivo: candidatos, rotulos e a escolha
        // (conferencia / ultimo recurso; nao grava nada)
        if let i = CommandLine.arguments.firstIndex(of: "--isbn-file"),
           CommandLine.arguments.indices.contains(i + 1) {
            let path = CommandLine.arguments[i + 1]
            let format = (path as NSString).pathExtension.lowercased()
            guard let m = LocalMetadata.read(path: path, format: format), let c = m.isbnChoice else {
                print("isbn-file: nada lido de \(path)"); exit(1)
            }
            for k in c.candidates {
                print("  \(k.original) → \(k.isbn13) \(k.valid ? "ok" : "INVALIDO") \(k.kind) "
                      + "\(k.label ?? (k.labeled ? "ISBN" : "sem rotulo"))")
            }
            print("escolha: \(c.isbn13 ?? "-") (\(c.verdict), \(c.confidence)) — \(c.reason)")
            exit(0)
        }
        // confere o ISBN de todos os arquivos baixados com o da edicao (so le)
        if CommandLine.arguments.contains("--audit-isbn") {
            runCLI("audit-isbn") { db, _ in
                let rows = try db.auditFileISBNs()
                for r in rows {
                    print("\(r.status)\titem \(r.itemId)\tedicao \(r.editionISBN13 ?? "-")\t"
                          + "arquivo \(r.choice.isbn13 ?? "-")\t\(r.path)")
                }
                print("audit-isbn: \(rows.count) para conferir")
            }
        }
        // guarda os ISBNs de dentro dos arquivos (ebook e impresso)
        if CommandLine.arguments.contains("--collect-isbn") {
            runCLI("collect-isbn") { db, _ in
                let r = try db.collectFileISBNs()
                print("collect-isbn: \(r.files) arquivos lidos, \(r.added) ISBNs novos, "
                      + "\(r.primaries) edições ganharam ISBN principal")
            }
        }
        // refinamento sem rede: candidatos locais (loja + valor atual) e escolha
        if CommandLine.arguments.contains("--refine") {
            runCLI("refine") { db, box in
                guard let (n, dmg) = try await lockedWithBackup(db, {
                    try await guardedCLI(db) { try await db.refineAll() } })
                else { box.code = 2; return }
                print(n.map { "refine: \($0) edições com campo trocado" }
                      ?? "refine: DESFEITO pela proteção (\(dmg.summary))")
                if Task.isCancelled { print("refine: cancelado antes de terminar"); box.code = 1 }
            }
        }
        if let i = CommandLine.arguments.firstIndex(of: "--corroborate") {
            let n = CommandLine.arguments.indices.contains(i + 1) ? Int(CommandLine.arguments[i + 1]) ?? 40 : 40
            runCLI("corroborate") { db, box in
                guard let (done, dmg) = try await lockedWithBackup(db, {
                    try await guardedCLI(db) { try await db.corroborate(limit: n) } })
                else { box.code = 2; return }
                print(done.map { "corroborate: \($0) edições conferidas em todas as fontes" }
                      ?? "corroborate: DESFEITO pela proteção (\(dmg.summary))")
                if Task.isCancelled { print("corroborate: cancelado antes de terminar"); box.code = 1 }
            }
        }
        // libera esperas ("ja procurei e nao achei") de um passo ou de todos:
        // fonte nova ou regra melhor. Mantem os "nunca mais" (404 da editora).
        if let i = CommandLine.arguments.firstIndex(of: "--clear-lookups") {
            let step = CommandLine.arguments.indices.contains(i + 1)
                ? LookupStep(rawValue: CommandLine.arguments[i + 1]) : nil
            runCLI("clear-lookups") { db, box in
                guard (try await lockedWithBackup(db, { try await db.clearLookups(step) })) != nil
                else { box.code = 2; return }
                print("clear-lookups: esperas de \(step?.rawValue ?? "todos os passos") liberadas")
            }
        }
        if CommandLine.arguments.contains("--repair") {
            // so lista; desliga de verdade apenas com --apply (e dentro do guarda)
            let apply = CommandLine.arguments.contains("--apply")
            runCLI("repair") { db, box in
                // --apply: lock + copia do dia, SEM o guarda de dano — desligar
                // a edicao errada E "edicao perdida" pra ele, que desfazia
                // tudo e imprimia 0 (nunca aplicava nada)
                let bad: [(id: Int64, item: String, work: String)]
                if apply {
                    guard let r = try await lockedWithBackup(db, {
                        try await db.quarantineMismatchedEditions(apply: true) })
                    else { box.code = 2; return }
                    bad = r
                } else {
                    bad = try await db.quarantineMismatchedEditions()
                }
                for b in bad {
                    print("repair: '\(b.item.prefix(60))' <- era '\(b.work.prefix(60))'")
                }
                print(apply ? "repair: \(bad.count) itens devolvidos pra fila"
                            : "repair: \(bad.count) suspeitos (nada alterado; --repair --apply para desligar)")
            }
        }
        if CommandLine.arguments.contains("--enrich") {
            runCLI("enrich") { db, box in
                // flock: um enrich por vez (toolbar do app + launchd
                // --daily + CLI manual disputam o mesmo lock)
                if try await !runEnrichJob(db) {
                    print("enrich: já há um enriquecimento em andamento")
                    box.code = 2
                }
            }
        }
        if CommandLine.arguments.contains("--download") {
            // mesmas opcoes da janela "Baixar livros" (pasta, formatos, livros)
            runCLI("download") { db, box in
                var s = try await db.pref("books.download", as: DownloadSettings.self) ?? DownloadSettings()
                // --store <loja>: todos os itens daquela loja (ignora a lista
                // "so estes livros" salva; pasta e formatos continuam os da janela)
                if let i = CommandLine.arguments.firstIndex(of: "--store"),
                   CommandLine.arguments.count > i + 1 {
                    s.onlyItems = Set(try await db.itemIds(store: CommandLine.arguments[i + 1]))
                    s.store = CommandLine.arguments[i + 1] // nao cruza com a loja salva
                    print("download: \(s.onlyItems?.count ?? 0) itens da loja \(CommandLine.arguments[i + 1])")
                }
                let r = try await db.downloadBooks(s, progress: { p in
                    // uma linha a cada 10 arquivos: progresso visivel no terminal
                    if p.done % 10 == 0 { print("download: \(p.done)/\(p.total)") }
                })
                print("download: \(r.downloaded) baixados, \(r.linked) vinculados, "
                      + "\(r.alreadyHad) já na pasta, \(r.failures.count) falhas")
                r.failures.forEach { print("  \($0)") }
                if !r.failures.isEmpty { box.code = 1 }
            }
        }
        if CommandLine.arguments.contains("--enrich-local") {
            // metadados e capa dos arquivos no disco (sem rede)
            runCLI("enrich-local") { db, _ in
                let r = try await db.enrichFromLocalFiles()
                print("enrich-local: \(r.editions) livros lidos, \(r.changed) com dados corrigidos, "
                      + "\(r.isbns) ISBNs preenchidos, \(r.covers) capas do arquivo escolhidas")
            }
        }
        if CommandLine.arguments.contains("--covers") {
            // so capas dos arquivos no disco: tira as sem forma de capa e
            // extrai de novo (sem rede, sem tocar outros dados; escolha
            // manual preservada), com lock e copia antes, como os lotes
            runCLI("covers") { db, _ in
                guard let n = try await lockedWithBackup(db, { try await db.preferFileCovers() }) else { return }
                print("covers: \(n) capas do arquivo escolhidas")
            }
        }
        if CommandLine.arguments.contains("--verify-downloads") {
            runCLI("verify-downloads") { db, _ in
                let s = try await db.pref("books.download", as: DownloadSettings.self) ?? DownloadSettings()
                let r = try await db.quarantineUnverified(
                    root: s.root, strict: CommandLine.arguments.contains("--strict"))
                print("verify-downloads: \(r.verified) conferidos pelo ETag, "
                      + "\(r.quarantined.count) em quarentena, \(r.unchecked.count) sem como conferir")
                r.quarantined.forEach { print("  quarentena: \($0)") }
                r.unchecked.forEach { print("  sem ETag: \($0)") }
            }
        }
        if let i = CommandLine.arguments.firstIndex(of: "--enrich-items"),
           CommandLine.arguments.indices.contains(i + 1) {
            let ids = CommandLine.arguments[i + 1].split(separator: ",").compactMap { Int64($0) }
            runCLI("enrich-items") { db, box in
                if try await !runEnrichItemsJob(db, ids) {
                    print("enrich-items: já há um enriquecimento em andamento")
                    box.code = 2
                }
            }
        }
        if let i = CommandLine.arguments.firstIndex(of: "--compare"),
           CommandLine.arguments.indices.contains(i + 1),
           let url = URL(string: CommandLine.arguments[i + 1]) {
            runCLI("compare") { db, _ in
                let page = try await BundleScraper.fetch(url)
                var entries = page.entries
                if page.ended {
                    print("bundle encerrado"
                          + (page.liveRange.map { " (ativo de \($0))" } ?? ""))
                    return
                }
                // pagina nova (React): itens so existem renderizados —
                // WKWebView escondido entrega o DOM montado. Renderer
                // vazio nao descarta um entry raspado valido
                if entries.count < 2 {
                    let titles = await BundlePageRenderer.fetchTitles(url)
                    if !titles.isEmpty {
                        entries = titles.map { BundleEntry(title: $0) }
                    }
                }
                print("compare: \(entries.count) títulos na página")
                for row in try await db.bundleReport(entries) {
                    if row.ownedCopies > 0 {
                        let kind = row.editionMismatch
                            ? "Possui edição diferente"
                              + (row.editionDirection.map { " (\($0))" } ?? "")
                            : row.edition == nil ? "Possui (edição não informada)"
                            : "Possui a mesma edição ×\(row.sameEditionCopies)"
                        print("  \(kind) — \(row.title)"
                              + (row.editionHint.map { " · \($0)" } ?? ""))
                        for c in row.owned {
                            print("      você tem: \(c.name)"
                                  + (c.editionHint.map { " · \($0)" } ?? "")
                                  + (c.year.map { " · \($0)" } ?? ""))
                        }
                    } else if let sim = row.similarTitle {
                        print("  PARECIDO — \(row.title) ≈ \(sim)")
                    } else {
                        print("  NOVO — \(row.title)")
                    }
                }
            }
        }
        if let i = CommandLine.arguments.firstIndex(of: "--linkfiles"),
           CommandLine.arguments.indices.contains(i + 1) {
            let dir = URL(fileURLWithPath: CommandLine.arguments[i + 1])
            runCLI("linkfiles") { db, _ in
                let n = try await db.linkLocalFiles(in: dir)
                print("linkfiles: \(n) arquivos vinculados")
            }
        }
        // re-enriquece itens ligados a OUTRO livro pelo enrich antigo
        // (C++ → obra de C#); só lista — religa/desvincula com --apply
        if CommandLine.arguments.contains("--reenrich") {
            let dry = !CommandLine.arguments.contains("--apply")
            runCLI("reenrich") { db, box in
                func run() async throws {
                let bad = try await db.itemsNeedingReenrich()
                print("reenrich: \(bad.count) itens ligados a outro livro")
                for it in bad {
                    print("  \(it.id) \(it.name)")
                    if dry { continue }
                    // cancelado (SIGTERM): parar aqui — o laco seguia sem
                    // trabalhar e a re-checagem abaixo desvinculava TODOS os
                    // que ainda nao tinham sido religados
                    if Task.isCancelled { print("reenrich: cancelado, nada desvinculado"); return }
                    do { _ = try await db.enrichItemCore(it.id) } catch {
                        print("  falhou: \(error)")
                        Log.write("enrich", "reenrich \(it.id) falhou: \(error)")
                    }
                    try? await Task.sleep(for: .milliseconds(250)) // educado com a API
                }
                if !dry {
                    if Task.isCancelled { print("reenrich: cancelado, nada desvinculado"); return }
                    // enrichItemCore devolve true até quando só achou a
                    // página da editora e NÃO religou — a verdade é
                    // re-checar. Sem substituto: esqueleto com o nome
                    // certo (payload da Humble) é melhor que obra alheia
                    let still = try await db.itemsNeedingReenrich()
                    for it in still {
                        try await db.unlinkItem(it.id)
                        print("  desvinculado: \(it.name)")
                    }
                    if !still.isEmpty { _ = try await db.createSkeletalEditions() }
                    try await db.rebuildFTS()
                    print("reenrich: \(bad.count - still.count) religados ao livro certo, "
                          + "\(still.count) viraram esqueleto")
                } else {
                    print("reenrich: nada alterado (--reenrich --apply para religar)")
                }
                }
                if dry { try await run() }
                else if try await lockedWithBackup(db, run) == nil { box.code = 2 }
            }
        }
        if let i = CommandLine.arguments.firstIndex(of: "--export"),
           CommandLine.arguments.indices.contains(i + 1) {
            let out = URL(fileURLWithPath: CommandLine.arguments[i + 1])
            runCLI("export") { db, _ in
                try await db.exportCSV().write(to: out, atomically: true,
                                               encoding: .utf8)
                print("export: \(out.path)")
            }
        }
        if CommandLine.arguments.contains("--sync")
            || CommandLine.arguments.contains("--daily") {
            let alsoEnrich = CommandLine.arguments.contains("--daily")
            if alsoEnrich && !EnrichJob.claimDaily() {
                print("daily: já rodou hoje — reserva das 09:30 pulada")
                exit(0)
            }
            runCLI("sync") { db, box in
                // a importacao grava pedidos/itens/downloads: copia do dia
                // ANTES (antes so o enriquecimento, depois, fazia a copia)
                let dir = db.path.map(LibraryDatabase.backupDir(for:)) ?? FileManager.default.temporaryDirectory
                do { try await db.dailyBackup(dir: dir) } catch {
                    Log.write("backup", "copia diaria (sync) falhou: \(error)")
                }
                let r = try await db.syncHumbleAuto()
                print("sync: \(r.ordersSeen) orders, \(r.itemsUpserted) items, \(r.downloadsUpserted) downloads")
                if r.ordersFailed > 0 {
                    print("sync: \(r.ordersFailed) orders falharam na API — sync parcial")
                    box.code = 1
                }
                if alsoEnrich {
                    if try await !runEnrichJob(db) {
                        print("enrich: já há um enriquecimento em andamento — pulado")
                    }
                }
            }
        }
        // O NSSplitView da sidebar grava frames em PIXELS num autosave
        // proprio que sobrescreve o ideal proporcional no mount — a coluna
        // abria com a largura absoluta de outro monitor/janela. Limpa a
        // entrada: quem restaura a largura e a fracao persistida do app.
        for key in UserDefaults.standard.dictionaryRepresentation().keys
        where key.hasSuffix(", SidebarNavigationSplitView") {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }

    @State private var model = LibraryModel()
    @Pref("appearance") private var appearance = 0
    // lido aqui pra root re-renderizar quando o tema muda — os
    // Palette.accent espalhados leem o valor novo na re-eval
    @Pref("appTheme") private var appTheme = AppTheme.padrao.rawValue

    var body: some Scene {
        WindowGroup(id: "main") {
            LibraryView(model: model)
                .frame(minWidth: 1300, minHeight: 640)
                .task {
                    appDelegate.reopenMainWindow = { openWindow(id: "main") }
                    // icns está no bundle mas o ícone do Dock depende do
                    // cache do LaunchServices (rsync não invalida) — setar
                    // em runtime garante o ícone sempre
                    if let u = Bundle.main.url(forResource: "Icon",
                                               withExtension: "icns"),
                       let img = NSImage(contentsOf: u) {
                        NSApplication.shared.applicationIconImage = img
                    }
                    await model.load()
                    // frame restaurado pode ficar fora da tela (monitor desconectado) — recentraliza
                    for w in NSApp.windows
                    where !NSScreen.screens.contains(where: { $0.visibleFrame.intersects(w.frame) }) {
                        w.center()
                    }
                }
                .preferredColorScheme(colorScheme)
                .tint(Palette.accent)
        }
        .defaultSize(width: 1500, height: 880)
        .commands { AppCommands(model: model, openWindow: openWindow) }
        Window("Ajuda", id: "help") {
            HelpView()
                .frame(minWidth: 620, minHeight: 480)
                .preferredColorScheme(colorScheme)
                .tint(Palette.accent)
        }
        .defaultSize(width: 760, height: 720)
        Window("Registro de atividade", id: "log") {
            ActivityLogView()
                .frame(minWidth: 760, minHeight: 420)
                .preferredColorScheme(colorScheme)
                .tint(Palette.accent)
        }
        .defaultSize(width: 980, height: 620)
        // download/organizacao numa janela propria — nao e uma secao da
        // biblioteca; o download segue rodando com a janela fechada
        Window("Baixar livros", id: "books") {
            BooksFolderView(model: model, folder: model.booksFolder)
                .frame(minWidth: 760, minHeight: 520)
                .preferredColorScheme(colorScheme)
                .tint(Palette.accent)
        }
        .defaultSize(width: 980, height: 720)
        Window("Sobre o HumbleBundleSearch", id: "about") {
            AboutView()
                .preferredColorScheme(colorScheme)
                .tint(Palette.accent)
        }
        .windowResizability(.contentSize)
        // toda janela segue o tema (Ajustes ficava na cor do sistema)
        Settings {
            SettingsView(model: model)
                .preferredColorScheme(colorScheme)
                .tint(Palette.accent)
        }
    }

    private var colorScheme: ColorScheme? {
        appearance == 1 ? .light : appearance == 2 ? .dark : nil
    }
}
