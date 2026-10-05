import Foundation
import SwiftUI
import LibraryCore

@main
struct HumbleBundleSearchApp: App {
    init() {
        if let i = CommandLine.arguments.firstIndex(of: "--import"),
           CommandLine.arguments.indices.contains(i + 1) {
            let path = CommandLine.arguments[i + 1]
            let sema = DispatchSemaphore(value: 0)
            Task {
                do {
                    let db = try LibraryDatabase(path: LibraryDatabase.defaultURL().path)
                    let data = try Data(contentsOf: URL(fileURLWithPath: path))
                    let r = try await db.importHumbleExport(data)
                    print("import: \(r.ordersSeen) orders, \(r.itemsUpserted) items, \(r.downloadsUpserted) downloads")
                } catch {
                    print("import failed: \(error)")
                }
                sema.signal()
            }
            sema.wait()
            exit(0)
        }
    }

    @State private var model = LibraryModel()

    var body: some Scene {
        WindowGroup {
            LibraryView(model: model)
                .frame(minWidth: 900, minHeight: 560)
                .task { await model.load() }
        }
    }
}
