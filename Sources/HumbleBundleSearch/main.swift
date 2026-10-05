import SwiftUI

@main
struct HumbleBundleSearchApp: App {
    var body: some Scene {
        WindowGroup {
            NavigationSplitView {
                Text("Biblioteca")
                    .navigationTitle("HumbleBundleSearch")
            } detail: {
                ContentUnavailableView(
                    "Nenhum livro",
                    systemImage: "books.vertical",
                    description: Text("Importe um humble-export.json para começar.")
                )
            }
        }
    }
}
