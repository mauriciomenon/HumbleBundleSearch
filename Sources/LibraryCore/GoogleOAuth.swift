import CryptoKit
import Foundation
import Network

/// OAuth do Google para app de desktop: Authorization Code + PKCE com
/// redirecionamento loopback (http://127.0.0.1:<porta>), o fluxo que o
/// Google recomenda para apps instalados. O usuario cria o proprio cliente
/// OAuth ("App para computador"); o segredo desse tipo de cliente nao e
/// confidencial, mas vai para o Keychain junto com o refresh token.
public enum GoogleOAuth {
    public static let scope = "https://www.googleapis.com/auth/books"
    static let authURL = "https://accounts.google.com/o/oauth2/v2/auth"
    static let tokenURL = URL(string: "https://oauth2.googleapis.com/token")!
    public static let consoleURL = URL(string: "https://console.cloud.google.com/apis/credentials")!

    public static let clientIdAccount = "googleplay_client_id"
    public static let clientSecretAccount = "googleplay_client_secret"
    public static let refreshTokenAccount = "googleplay_refresh_token"

    public enum Failure: Error, LocalizedError, Equatable {
        case noClient, notConnected, revoked, invalidClient, denied, wrongState, noCode, timeout
        case server(String)

        public var errorDescription: String? {
            switch self {
            case .noClient: "Informe o Client ID e o segredo do cliente OAuth em Ajustes → Contas → Google Play Livros."
            case .notConnected: "Conta Google não conectada. Em Ajustes → Contas, clique em “Conectar conta Google…”."
            case .revoked: "O acesso ao Google Play Livros expirou ou foi revogado. Em Ajustes → Contas, clique em “Conectar conta Google…” de novo."
            case .invalidClient: "O Google recusou o Client ID ou o segredo. Confira os dois em Ajustes → Contas (cliente do tipo “App para computador”)."
            case .denied: "O acesso foi negado na página do Google."
            case .wrongState: "Resposta do Google não confere com o pedido (state diferente). Tente conectar de novo."
            case .noCode: "O Google não devolveu o código de autorização. Tente conectar de novo."
            case .timeout: "Tempo esgotado esperando a autorização no navegador."
            case .server(let s): "O Google recusou o pedido: \(s)"
            }
        }
    }

    // MARK: PKCE (RFC 7636)

    /// 32 bytes aleatorios em base64url: 43 caracteres, dentro de 43...128.
    static func makeVerifier() -> String {
        var g = SystemRandomNumberGenerator()
        return base64url(Data((0..<32).map { _ in UInt8.random(in: 0...255, using: &g) }))
    }

    static func challenge(for verifier: String) -> String {
        base64url(Data(SHA256.hash(data: Data(verifier.utf8))))
    }

    static func base64url(_ d: Data) -> String {
        d.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    static func authorizationURL(clientId: String, redirect: String, challenge: String, state: String) -> URL {
        var c = URLComponents(string: authURL)!
        c.queryItems = [
            .init(name: "client_id", value: clientId), .init(name: "redirect_uri", value: redirect),
            .init(name: "response_type", value: "code"), .init(name: "scope", value: scope),
            .init(name: "code_challenge", value: challenge), .init(name: "code_challenge_method", value: "S256"),
            .init(name: "state", value: state),
            // offline + consent: garante refresh token mesmo reconectando
            .init(name: "access_type", value: "offline"), .init(name: "prompt", value: "consent"),
        ]
        return c.url!
    }

    // MARK: resposta no loopback

    /// "GET /?state=..&code=.. HTTP/1.1" → code. State diferente = recusa
    /// (outro processo local nao injeta codigo).
    static func parseCallback(_ head: String, expectedState: String) throws -> String {
        let line = head.split(separator: "\r\n", maxSplits: 1).first.map(String.init) ?? head
        let parts = line.split(separator: " ")
        guard parts.count >= 2, parts[0] == "GET",
              let c = URLComponents(string: "http://127.0.0.1" + parts[1]) else { throw Failure.noCode }
        func q(_ n: String) -> String? { c.queryItems?.first { $0.name == n }?.value }
        guard q("state") == expectedState else { throw Failure.wrongState }
        if let e = q("error") { throw e == "access_denied" ? Failure.denied : Failure.server(e) }
        guard let code = q("code"), !code.isEmpty else { throw Failure.noCode }
        return code
    }

    // MARK: fluxo completo

    /// Abre o navegador (`open`), espera o retorno no loopback, troca o
    /// codigo por tokens e guarda o refresh token no Keychain.
    public static func connect(clientId: String, clientSecret: String,
                               timeout: TimeInterval = 300,
                               open: @Sendable (URL) -> Void) async throws {
        let verifier = makeVerifier()
        let state = makeVerifier()
        let server = try LoopbackServer(expectedState: state)
        let port = try await server.start()
        let redirect = "http://127.0.0.1:\(port)"
        open(authorizationURL(clientId: clientId, redirect: redirect,
                              challenge: challenge(for: verifier), state: state))
        let code = try await server.receive(timeout: timeout)
        let json = try await tokenRequest([
            "code": code, "client_id": clientId, "client_secret": clientSecret,
            "redirect_uri": redirect, "grant_type": "authorization_code", "code_verifier": verifier,
        ])
        guard let refresh = json["refresh_token"] as? String else { throw Failure.server("sem refresh token") }
        // Keychain trancado/negado: antes dizia "conectada" e o 1o sync
        // falhava com "nao conectada"
        guard Keychain.set(refresh, account: refreshTokenAccount) else {
            throw Failure.server("o Keychain não guardou o acesso (cadeado trancado ou acesso negado)")
        }
        Log.write("googleplay", "conta Google conectada")
    }

    /// Access token novo a partir do refresh token guardado.
    public static func accessToken() async throws -> String {
        guard let id = Keychain.get(account: clientIdAccount), !id.isEmpty else { throw Failure.noClient }
        guard let refresh = Keychain.get(account: refreshTokenAccount) else { throw Failure.notConnected }
        let json = try await tokenRequest([
            "client_id": id, "client_secret": Keychain.get(account: clientSecretAccount) ?? "",
            "refresh_token": refresh, "grant_type": "refresh_token",
        ])
        guard let t = json["access_token"] as? String else { throw Failure.server("sem access token") }
        return t
    }

    /// POST no endpoint de token. Fora do RateGate de proposito: o corpo
    /// do erro (invalid_grant) e o que separa "revogado" de "cliente errado".
    static func tokenRequest(_ form: [String: String]) async throws -> [String: Any] {
        var req = URLRequest(url: tokenURL)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var c = URLComponents()
        c.queryItems = form.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        // "+" passa cru no percentEncodedQuery e viraria espaco no servidor
        req.httpBody = Data((c.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B").utf8)
        let (data, _) = try await RateGate.send(req)
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        if let err = json["error"] as? String { throw tokenFailure(err) }
        return json
    }

    static func tokenFailure(_ err: String) -> Failure {
        switch err {
        case "invalid_grant": .revoked
        case "invalid_client", "unauthorized_client": .invalidClient
        default: .server(err)
        }
    }
}

/// Escuta UMA requisicao em 127.0.0.1 (nunca em outra interface), responde
/// uma pagina curta e fecha.
final class LoopbackServer: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "hbs.oauth.loopback")
    private let lock = NSLock()
    private var finished = false
    private var onDone: ((Result<String, Error>) -> Void)?

    private let state: String
    /// Requisicao que chegou antes do `receive`.
    private var pending: Result<String, Error>?

    init(expectedState: String) throws {
        state = expectedState
        let p = NWParameters.tcp
        p.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        p.acceptLocalOnly = true
        listener = try NWListener(using: p)
    }

    /// Abre a porta (escolhida pelo sistema) e devolve o numero.
    func start() async throws -> UInt16 {
        try await withCheckedThrowingContinuation { (k: CheckedContinuation<UInt16, Error>) in
            let once = Once()
            listener.stateUpdateHandler = { [listener] st in
                switch st {
                case .ready: if once.take(), let p = listener.port?.rawValue { k.resume(returning: p) }
                case .failed(let e): if once.take() { k.resume(throwing: e) }
                default: break
                }
            }
            listener.newConnectionHandler = { [weak self] c in self?.handle(c) }
            listener.start(queue: queue)
        }
    }

    /// Espera a volta do navegador; `expectedState` errado = falha.
    func receive(timeout: TimeInterval) async throws -> String {
        defer { listener.cancel() }
        return try await withCheckedThrowingContinuation { (k: CheckedContinuation<String, Error>) in
            lock.withLock {
                onDone = { k.resume(with: $0) }
                if let early = pending { pending = nil; finish(early) }
            }
            queue.asyncAfter(deadline: .now() + timeout) { [weak self] in
                guard let self else { return }
                self.lock.withLock { self.finish(.failure(GoogleOAuth.Failure.timeout)) }
            }
        }
    }

    /// Chamar com `lock` tomado.
    private func finish(_ r: Result<String, Error>) {
        guard !finished else { return }
        guard let done = onDone else { pending = r; return }
        finished = true
        onDone = nil
        done(r)
    }

    private func handle(_ c: NWConnection) {
        c.start(queue: queue)
        read(c, Data())
    }

    private func read(_ c: NWConnection, _ acc: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, end, err in
            guard let self else { return }
            var buf = acc
            if let data { buf.append(data) }
            let head = String(decoding: buf, as: UTF8.self)
            if !head.contains("\r\n\r\n"), !end, err == nil, buf.count < 16_384 { return self.read(c, buf) }
            let result = Result { try GoogleOAuth.parseCallback(head, expectedState: self.state) }
            let ok = (try? result.get()) != nil
            // favicon, preconnect ou sondagem local de porta (sem o state
            // certo) nao encerram o login: responde e segue esperando o
            // retorno do Google ate o tempo limite
            // so encerra com o retorno de verdade (GET com o state certo):
            // OPTIONS/preflight ou linha ilegivel tambem sao ignorados
            if case .failure(let e) = result, let f = e as? GoogleOAuth.Failure,
               f == .wrongState || f == .noCode {
                let resp = "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                c.send(content: Data(resp.utf8), completion: .contentProcessed { _ in c.cancel() })
                return
            }
            let body = ok ? "Pronto: pode fechar esta aba e voltar ao HumbleBundleSearch."
                          : "Não foi possível conectar. Volte ao HumbleBundleSearch para ver o motivo."
            let html = "<!doctype html><meta charset=utf-8><title>HumbleBundleSearch</title><p>\(body)</p>"
            let resp = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\n"
                + "Content-Length: \(html.utf8.count)\r\nConnection: close\r\n\r\n" + html
            c.send(content: Data(resp.utf8), completion: .contentProcessed { _ in c.cancel() })
            self.lock.withLock { self.finish(result) }
            self.listener.cancel() // uma requisicao so
        }
    }
}

/// Primeira chamada leva; as outras nao (resume unico da continuation).
private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var used = false
    func take() -> Bool { lock.withLock { defer { used = true }; return !used } }
}
