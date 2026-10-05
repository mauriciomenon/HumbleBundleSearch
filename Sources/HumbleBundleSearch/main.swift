import Foundation
import SwiftUI
import LibraryCore

@main
struct HumbleBundleSearchApp: App {
    init() {
        if CommandLine.arguments.contains("--help") || CommandLine.arguments.contains("-h") {
            print("""
            HumbleBundleSearch — biblioteca local de ebooks
              --import <arquivo>  importa humble-export.json ou CSV de outra loja
              --enrich            enriquece metadados (Google Books + OpenLibrary + capas)
              --sync              sincroniza Humble via API (cookie no Keychain, Ajustes)
              --help              esta ajuda
              (sem flags)         abre a GUI
            """)
            exit(0)
        }
        if let i = CommandLine.arguments.firstIndex(of: "--import"),
           CommandLine.arguments.indices.contains(i + 1) {
            let path = CommandLine.arguments[i + 1]
            let sema = DispatchSemaphore(value: 0)
            Task {
                do {
                    let db = try LibraryDatabase(path: LibraryDatabase.defaultURL().path)
                    let data = try Data(contentsOf: URL(fileURLWithPath: path))
                    let r = path.lowercased().hasSuffix(".csv")
                        ? try await db.importCSV(data, source: path)
                        : try await db.importHumbleExport(data)
                    print("import: \(r.ordersSeen) orders, \(r.itemsUpserted) items, \(r.downloadsUpserted) downloads")
                } catch {
                    print("import failed: \(error)")
                }
                sema.signal()
            }
            sema.wait()
            exit(0)
        }
        if CommandLine.arguments.contains("--enrich") {
            let sema = DispatchSemaphore(value: 0)
            Task {
                do {
                    let db = try LibraryDatabase(path: LibraryDatabase.defaultURL().path)
                    let r = try await db.enrichMissing()
                    print("enrich: \(r.matched)/\(r.checked) matched, \(r.failed) failed")
                } catch {
                    print("enrich failed: \(error)")
                }
                sema.signal()
            }
            sema.wait()
            exit(0)
        }
        if CommandLine.arguments.contains("--sync") {
            let sema = DispatchSemaphore(value: 0)
            Task {
                do {
                    guard let cookie = Keychain.get(account: "humble_session") else {
                        print("sync: cookie humble_session não está no Keychain")
                        sema.signal()
                        return
                    }
                    let db = try LibraryDatabase(path: LibraryDatabase.defaultURL().path)
                    let r = try await db.syncHumble(cookie: cookie)
                    print("sync: \(r.ordersSeen) orders, \(r.itemsUpserted) items, \(r.downloadsUpserted) downloads")
                } catch {
                    print("sync failed: \(error)")
                }
                sema.signal()
            }
            sema.wait()
            exit(0)
        }
    }

    @State private var model = LibraryModel()
    @AppStorage("appearance") private var appearance = 0

    var body: some Scene {
        WindowGroup {
            LibraryView(model: model)
                .frame(minWidth: 900, minHeight: 560)
                .task { await model.load() }
                .preferredColorScheme(colorScheme)
                .tint(Palette.accent)
        }
        .defaultSize(width: 1100, height: 700)
        Settings {
            SettingsView()
        }
    }

    private var colorScheme: ColorScheme? {
        appearance == 1 ? .light : appearance == 2 ? .dark : nil
    }
}
