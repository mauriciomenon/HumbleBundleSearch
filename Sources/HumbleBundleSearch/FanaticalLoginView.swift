import AppKit
import LibraryCore
import SwiftUI
import WebKit

/// Entrar na Fanatical pelo proprio site, numa janela do app (como o
/// Humble). O site guarda a sessao em `localStorage.bsauth` (JSON com
/// `token`); o app le SO esse token e so aceita depois que a API da conta
/// responde com ele. Armazenamento descartavel: nada fica no navegador.
struct FanaticalLoginView: View {
    let onDone: (Bool) -> Void
    @State private var status = "Entre na sua conta da Fanatical."
    @State private var cancelled = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "lock.fill").foregroundStyle(.green)
                Text("fanatical.com").font(.system(.callout, design: .monospaced))
                Spacer()
                Text(status).font(uiStyle(.caption)).foregroundStyle(.secondary)
                Button("Cancelar") { cancelled = true; onDone(false) }.keyboardShortcut(.cancelAction)
            }
            .padding(8)
            Divider()
            FanaticalLoginWeb { token in
                // validacao que terminou entre o clique e a desmontagem nao salva
                guard !cancelled else { return }
                if Keychain.set(token, account: Fanatical.tokenAccount) {
                    Log.write("sync", "sessão da Fanatical salva pelo login no app")
                    onDone(true)
                } else {
                    status = "Login feito, mas o Keychain recusou guardar a sessão."
                }
            }
        }
        .frame(minWidth: 520, minHeight: 640)
    }
}

private struct FanaticalLoginWeb: NSViewRepresentable {
    let onToken: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onToken: onToken) }

    func makeNSView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .nonPersistent()
        let web = WKWebView(frame: .zero, configuration: cfg)
        context.coordinator.web = web
        web.load(URLRequest(url: URL(string: "https://www.fanatical.com/pt/orders")!))
        context.coordinator.startPolling()
        return web
    }
    func updateNSView(_ v: WKWebView, context: Context) {}

    static func dismantleNSView(_ v: WKWebView, coordinator: Coordinator) {
        coordinator.stop()
    }

    @MainActor
    final class Coordinator: NSObject {
        let onToken: (String) -> Void
        weak var web: WKWebView?
        private var timer: Timer?
        private var delivered = false
        private var tested = Set<String>()
        init(onToken: @escaping (String) -> Void) { self.onToken = onToken }

        /// O token aparece no localStorage depois do login (sem evento de
        /// navegacao garantido: login por popup/Google). Confere a cada 2 s.
        func startPolling() {
            timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
                Task { @MainActor in await self?.check() }
            }
        }
        /// Janela fechada/cancelada: nenhuma validacao em andamento salva nada.
        private var closed = false
        func stop() { closed = true; timer?.invalidate(); timer = nil }

        private func check() async {
            // so a pagina da propria Fanatical: hasSuffix sozinho aceitava
            // "evilfanatical.com" (revisao de seguranca de 14/10)
            guard !delivered, !closed, let web, web.url?.scheme == "https",
                  Fanatical.isOwnHost(web.url?.host) else { return }
            let raw = try? await web.evaluateJavaScript("localStorage.getItem('bsauth')") as? String
            guard let raw, let data = raw.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let token = obj["token"] as? String, !token.isEmpty,
                  !tested.contains(token) else { return }
            tested.insert(token)
            // so vale se a API da conta aceita (visitante nao tem token valido).
            // Falha de rede/servidor (nao "sessao invalida") pode tentar de novo.
            do {
                _ = try await FanaticalAPI(token: token).orderIds()
            } catch is Fanatical.NotLoggedIn {
                return
            } catch {
                tested.remove(token)
                return
            }
            guard !delivered, !closed else { return }
            delivered = true
            timer?.invalidate(); timer = nil
            onToken(token)
        }
    }
}
