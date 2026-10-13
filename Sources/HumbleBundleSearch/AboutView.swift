import SwiftUI

/// About customizado — o padrão do macOS mostra só "Version X (Y)" sem o
/// commit/build que identifica qual binário está rodando.
struct AboutView: View {
    private var info: [String: Any] {
        Bundle.main.infoDictionary ?? [:]
    }
    var body: some View {
        VStack(spacing: 10) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable().frame(width: 72, height: 72)
            Text("HumbleBundleSearch").font(uiStyle(.title2, weight: .bold))
            // so a versao: o numero de build interno nao diz nada a quem usa
            Text("Versão \(info["CFBundleShortVersionString"] as? String ?? "?")")
                .font(uiStyle(.body))
            Text("commit \(info["GitCommit"] as? String ?? "?")"
                 + " · compilado \(info["BuildTimestamp"] as? String ?? "?")")
                .font(uiStyle(.callout)).foregroundStyle(.secondary)
                .textSelection(.enabled)
        }
        .padding(28)
        .frame(width: 380)
    }
}
