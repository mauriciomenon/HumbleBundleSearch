import AppKit
import LibraryCore
import SwiftUI
import WebKit

/// Entrar no Humble pelo proprio site, numa janela do app: a pessoa faz o
/// login normal (senha, Google/Apple, codigo por e-mail) e o app pega SO o
/// cookie de sessao `_simpleauth_sess` que o site cria — nada de colar
/// cookie a mao nem ler o arquivo de cookies do Safari. A janela usa um
/// armazenamento proprio e descartavel: nada fica no navegador.
struct HumbleLoginView: View {
    let onDone: (Bool) -> Void
    @State private var status = "Entre na sua conta do Humble Bundle."

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "lock.fill").foregroundStyle(.green)
                Text("humblebundle.com").font(.system(.callout, design: .monospaced))
                Spacer()
                Text(status).font(uiStyle(.caption)).foregroundStyle(.secondary)
                Button("Cancelar") { onDone(false) }.keyboardShortcut(.cancelAction)
            }
            .padding(8)
            Divider()
            HumbleLoginWeb { cookie in
                let k = Keychain.set(cookie, account: "humble_session")
                let f = (try? SessionStore.save(cookie)) != nil
                if k || f {
                    Log.write("sync", "sessão do Humble salva pelo login no app")
                    onDone(true)
                } else {
                    status = "Login feito, mas não foi possível guardar a sessão (Keychain e arquivo falharam)."
                }
            }
        }
        .frame(minWidth: 520, minHeight: 640)
    }
}

private struct HumbleLoginWeb: NSViewRepresentable {
    let onSession: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onSession: onSession) }

    func makeNSView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .nonPersistent()
        let web = WKWebView(frame: .zero, configuration: cfg)
        web.navigationDelegate = context.coordinator
        context.coordinator.store = cfg.websiteDataStore.httpCookieStore
        cfg.websiteDataStore.httpCookieStore.add(context.coordinator)
        web.load(URLRequest(url: URL(string: "https://www.humblebundle.com/login?goto=%2Fhome%2Flibrary")!))
        return web
    }
    func updateNSView(_ v: WKWebView, context: Context) {}

    static func dismantleNSView(_ v: WKWebView, coordinator: Coordinator) {
        v.configuration.websiteDataStore.httpCookieStore.remove(coordinator)
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKHTTPCookieStoreObserver {
        let onSession: (String) -> Void
        weak var store: WKHTTPCookieStore?
        private var delivered = false
        init(onSession: @escaping (String) -> Void) { self.onSession = onSession }

        nonisolated func cookiesDidChange(in cookieStore: WKHTTPCookieStore) {
            Task { @MainActor in await self.check(cookieStore) }
        }

        func webView(_ w: WKWebView, didFinish n: WKNavigation!) {
            if let store { Task { await check(store) } }
        }

        private var tested = Set<String>()

        /// O Humble da `_simpleauth_sess` ate pra visitante anonimo: so vale
        /// depois que a API da conta responde 200 com ele (anonimo = 401).
        private func check(_ store: WKHTTPCookieStore) async {
            guard !delivered else { return }
            let cookies = await store.allCookies()
            guard let c = cookies.first(where: {
                $0.name == "_simpleauth_sess" && $0.domain.hasSuffix("humblebundle.com") && !$0.value.isEmpty
            }), !tested.contains(c.value) else { return }
            tested.insert(c.value)
            if await HumbleSession.isLoggedIn(c.value), !delivered {
                delivered = true
                onSession(c.value)
            }
        }

    }
}

/// Estado real da sessao: a API da conta responde 200 so pra quem esta
/// logado (visitante anonimo tambem recebe `_simpleauth_sess`: 401).
enum HumbleSession {
    static func isLoggedIn(_ session: String) async -> Bool {
        var req = URLRequest(url: URL(string: "https://www.humblebundle.com/api/v1/user/order")!)
        req.setValue("_simpleauth_sess=\(session)", forHTTPHeaderField: "Cookie")
        req.httpShouldHandleCookies = false
        let s = URLSession(configuration: .ephemeral)
        let code = (try? await s.data(for: req).1 as? HTTPURLResponse)?.statusCode
        return code == 200
    }
}
