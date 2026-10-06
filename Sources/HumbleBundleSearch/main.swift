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

/// Reabre a janela principal no clique no Dock depois de fechada.
/// (WindowGroup não recria janela sozinho — sem isso o app fica
/// rodando invisível, "recolheu e nunca mais abriu".)
final class AppDelegate: NSObject, NSApplicationDelegate {
    var reopenMainWindow: (() -> Void)?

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
              --enrich            enriquece metadados (Google Books + OpenLibrary + capas)
              --sync              sincroniza Humble via API (cookie no Keychain, Ajustes)
              --repair            devolve pra fila itens com metadados de outro livro
              --compare <url>     compara um bundle com a biblioteca (tenho/parecido/novo)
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
            let sema = DispatchSemaphore(value: 0)
            let box = ExitBox()
            Task.detached { // detached: init() é @MainActor — Task comum travaria a main thread
                do {
                    let db = try LibraryDatabase(path: LibraryDatabase.defaultURL().path)
                    let data = try Data(contentsOf: URL(fileURLWithPath: path))
                    let r = path.lowercased().hasSuffix(".csv")
                        ? try await db.importCSV(data, source: path)
                        : try await db.importHumbleExport(data)
                    print("import: \(r.ordersSeen) orders, \(r.itemsUpserted) items, \(r.downloadsUpserted) downloads")
                } catch {
                    print("import failed: \(error)")
                    box.code = 1
                }
                sema.signal()
            }
            sema.wait()
            exit(box.code)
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
        if CommandLine.arguments.contains("--repair") {
            let sema = DispatchSemaphore(value: 0)
            let box = ExitBox()
            Task.detached {
                do {
                    let db = try LibraryDatabase(path: LibraryDatabase.defaultURL().path)
                    let bad = try await db.quarantineMismatchedEditions()
                    for b in bad {
                        print("repair: '\(b.item.prefix(60))' <- era '\(b.work.prefix(60))'")
                    }
                    print("repair: \(bad.count) itens devolvidos pra fila")
                } catch {
                    print("repair failed: \(error)")
                    box.code = 1
                }
                sema.signal()
            }
            sema.wait()
            exit(box.code)
        }
        if CommandLine.arguments.contains("--enrich") {
            let sema = DispatchSemaphore(value: 0)
            let box = ExitBox()
            Task.detached {
                do {
                    let db = try LibraryDatabase(path: LibraryDatabase.defaultURL().path)
                    let (r, covers, ol, descs) = try await db.enrichAll()
                    print("enrich: \(r.matched)/\(r.checked) matched, \(r.failed) failed, \(r.netErrors) net, \(covers) covers, \(descs) sinopses, ol:\(ol)")
                } catch {
                    print("enrich failed: \(error)")
                    box.code = 1
                }
                sema.signal()
            }
            sema.wait()
            exit(box.code)
        }
        if let i = CommandLine.arguments.firstIndex(of: "--compare"),
           CommandLine.arguments.indices.contains(i + 1),
           let url = URL(string: CommandLine.arguments[i + 1]) {
            let sema = DispatchSemaphore(value: 0)
            let box = ExitBox()
            Task.detached {
                do {
                    let page = try await BundleScraper.fetch(url)
                    var entries = page.entries
                    if page.ended {
                        print("bundle encerrado"
                              + (page.liveRange.map { " (ativo de \($0))" } ?? ""))
                        box.done = true; sema.signal(); return
                    }
                    // pagina nova (React): itens so existem renderizados —
                    // WKWebView escondido entrega o DOM montado
                    if entries.count < 2 {
                        let titles = await BundlePageRenderer.fetchTitles(url)
                        entries = titles.map { BundleEntry(title: $0) }
                    }
                    print("compare: \(entries.count) títulos na página")
                    let db = try LibraryDatabase(path: LibraryDatabase.defaultURL().path)
                    for row in try await db.bundleReport(entries) {
                        if row.ownedCopies > 0 {
                            let dates = row.myPubDates.isEmpty ? ""
                                : " (suas edições: \(row.myPubDates.joined(separator: ", ")))"
                            let kind = row.editionMismatch
                                ? "Possui edição diferente"
                                  + (row.editionDirection.map { " (\($0))" } ?? "")
                                : "Possui a mesma edição"
                            print("  \(kind) ×\(row.ownedCopies)\(dates) — \(row.title)")
                        } else if let sim = row.similarTitle {
                            print("  PARECIDO — \(row.title) ≈ \(sim)")
                        } else {
                            print("  NOVO — \(row.title)")
                        }
                    }
                } catch {
                    print("compare failed: \(error)")
                    box.code = 1
                }
                box.done = true
                sema.signal()
            }
            // WKWebView entrega callbacks na main queue — sema.wait() puro
            // bloqueava a main e matava o render; RunLoop bombeia enquanto
            // espera a task terminar
            while !box.done {
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.1))
            }
            sema.wait()
            exit(box.code)
        }
        if let i = CommandLine.arguments.firstIndex(of: "--linkfiles"),
           CommandLine.arguments.indices.contains(i + 1) {
            let dir = URL(fileURLWithPath: CommandLine.arguments[i + 1])
            let sema = DispatchSemaphore(value: 0)
            let box = ExitBox()
            Task.detached {
                do {
                    let db = try LibraryDatabase(path: LibraryDatabase.defaultURL().path)
                    let n = try await db.linkLocalFiles(in: dir)
                    print("linkfiles: \(n) arquivos vinculados")
                } catch {
                    print("linkfiles failed: \(error)")
                    box.code = 1
                }
                sema.signal()
            }
            sema.wait()
            exit(box.code)
        }
        if let i = CommandLine.arguments.firstIndex(of: "--export"),
           CommandLine.arguments.indices.contains(i + 1) {
            let out = URL(fileURLWithPath: CommandLine.arguments[i + 1])
            let sema = DispatchSemaphore(value: 0)
            let box = ExitBox()
            Task.detached {
                do {
                    let db = try LibraryDatabase(path: LibraryDatabase.defaultURL().path)
                    try await db.exportCSV().write(to: out, atomically: true,
                                                   encoding: .utf8)
                    print("export: \(out.path)")
                } catch {
                    print("export failed: \(error)")
                    box.code = 1
                }
                sema.signal()
            }
            sema.wait()
            exit(box.code)
        }
        if CommandLine.arguments.contains("--sync")
            || CommandLine.arguments.contains("--daily") {
            let sema = DispatchSemaphore(value: 0)
            let box = ExitBox()
            let alsoEnrich = CommandLine.arguments.contains("--daily")
            Task.detached {
                do {
                    let db = try LibraryDatabase(path: LibraryDatabase.defaultURL().path)
                    let r = try await db.syncHumbleAuto()
                    print("sync: \(r.ordersSeen) orders, \(r.itemsUpserted) items, \(r.downloadsUpserted) downloads")
                    if r.ordersFailed > 0 {
                        print("sync: \(r.ordersFailed) orders falharam na API — sync parcial")
                        box.code = 1
                    }
                    if alsoEnrich {
                        let (r2, covers, ol, descs) = try await db.enrichAll()
                        print("enrich: \(r2.matched)/\(r2.checked) matched, \(r2.failed) failed, \(r2.netErrors) net, \(covers) covers, \(descs) sinopses, ol:\(ol)")
                    }
                } catch is LibraryDatabase.SyncAuthError {
                    print("sync: sem sessão do Humble — faça login no Safari ou cole o cookie em Ajustes")
                    box.code = 1
                } catch {
                    print("sync failed: \(error)")
                    box.code = 1
                }
                sema.signal()
            }
            sema.wait()
            exit(box.code)
        }
    }

    @State private var model = LibraryModel()
    @AppStorage("appearance") private var appearance = 0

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
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("Sobre o HumbleBundleSearch") {
                    openWindow(id: "about")
                }
            }
        }
        Window("Sobre o HumbleBundleSearch", id: "about") {
            AboutView()
        }
        .windowResizability(.contentSize)
        Settings {
            SettingsView(onLinkAll: {
                await model.linkConfiguredFolders()
            }, onSessionSaved: {
                model.sessionExpired = false
            })
        }
    }

    private var colorScheme: ColorScheme? {
        appearance == 1 ? .light : appearance == 2 ? .dark : nil
    }
}
