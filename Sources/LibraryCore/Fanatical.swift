import Foundation

/// Fanatical (fanatical.com): pedidos, livros e download, como o Humble.
/// API mapeada em 14/10 na conta do usuario:
///  - login guarda `localStorage.bsauth.token` (JWT); toda chamada leva
///    o header `authorization: <token>`
///  - GET /api/user/orders → resumo dos pedidos (so `_id` interessa)
///  - GET /api/user/orders/<id> → itens com tipo, capa e arquivos (md5)
///  - GET /api/user/download/<pedido>/<arquivo> → `signedGetUrl` que
///    expira: pedido na hora de baixar, nunca guardado
public enum Fanatical {
    public static let store = "fanatical"
    /// Conta do token no Keychain (servico do app).
    public static let tokenAccount = "fanatical_token"
    static let base = "https://www.fanatical.com"
    /// Prefixo do link guardado em downloads.url: "fanatical:<pedido>/<arquivo>".
    static let linkPrefix = "fanatical:"

    /// Token vencido ou ausente: o usuario entra de novo pela janela do app.
    public struct NotLoggedIn: Error, CustomStringConvertible {
        public var description: String { "sessão da Fanatical expirou — entre de novo em Ajustes → Contas" }
    }

    struct OrderSummary: Decodable { let _id: String }

    public struct Order: Decodable, Sendable {
        public let _id: String
        public let date: String?
        public let items: [Item]

        public struct Item: Decodable, Sendable {
            public let _id: String
            public let name: String
            /// "book", "game", "voucher" ou "bundle" (pacote: os livros
            /// ficam em `bundles[].games`, 136 dos 165 da conta em 14/10)
            public let type: String?
            public let cover: String?
            public let downloads: [Download]?
            public let bundles: [Group]?
        }
        public struct Group: Decodable, Sendable { public let games: [Item]? }
        public struct Download: Decodable, Sendable { public let files: [File]? }
        public struct File: Decodable, Sendable {
            public let _id: String
            public let format: String?
            public let md5: String?
            public let size: Int64?
            public let path: String?
        }
    }

    public static func decodeOrder(_ data: Data) throws -> Order {
        try JSONDecoder().decode(Order.self, from: data)
    }

    static func link(order: String, file: String) -> String { "\(linkPrefix)\(order)/\(file)" }

    /// "fanatical:<pedido>/<arquivo>" → (pedido, arquivo).
    static func parseLink(_ s: String) -> (order: String, file: String)? {
        guard s.hasPrefix(linkPrefix) else { return nil }
        let parts = s.dropFirst(linkPrefix.count).split(separator: "/")
        guard parts.count == 2 else { return nil }
        return (String(parts[0]), String(parts[1]))
    }

    /// Token guardado (Keychain); nil = nunca entrou ou saiu.
    public static var token: String? {
        Keychain.get(account: tokenAccount).flatMap { $0.isEmpty ? nil : $0 }
    }
}

/// Chamadas autenticadas. Pelo RateGate (espacamento e pausa por host),
/// sem arquivar resposta: pedido tem dado pessoal e link assinado.
public struct FanaticalAPI: Sendable {
    let token: String
    public init(token: String) { self.token = token }

    func get(_ path: String) async throws -> Data {
        var req = URLRequest(url: URL(string: Fanatical.base + path)!)
        req.setValue(token, forHTTPHeaderField: "authorization")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("1", forHTTPHeaderField: RateGate.noArchiveHeader)
        do {
            return try await RateGate.shared.data(for: req).0
        } catch let e as RateGate.HTTPStatus where e.code == 401 {
            throw Fanatical.NotLoggedIn()
        }
    }

    public func orderIds() async throws -> [String] {
        try JSONDecoder().decode([Fanatical.OrderSummary].self, from: try await get("/api/user/orders")).map(\._id)
    }

    public func order(_ id: String) async throws -> Fanatical.Order {
        try Fanatical.decodeOrder(try await get("/api/user/orders/\(id)"))
    }

    /// Link assinado de um arquivo (expira em minutos — so na hora de baixar).
    public func signedURL(order: String, file: String) async throws -> URL {
        struct R: Decodable { let signedGetUrl: String }
        let r = try JSONDecoder().decode(R.self, from: try await get("/api/user/download/\(order)/\(file)"))
        guard let u = URL(string: r.signedGetUrl), u.scheme == "https" else { throw URLError(.badURL) }
        return u
    }
}

extension LibraryDatabase {
    public struct FanaticalResult: Sendable, Equatable {
        public var orders = 0, items = 0, files = 0, games = 0
    }

    /// Grava os pedidos: loja "fanatical", compra por pedido, item por
    /// produto, arquivo por formato (md5/tamanho do servidor). Idempotente:
    /// a chave do item e o `_id` da Fanatical. Jogo/bonus entra marcado
    /// (`type: game`) e vai para Extras.
    @discardableResult
    public func importFanatical(_ orders: [Fanatical.Order]) throws -> FanaticalResult {
        var r = FanaticalResult()
        let storeId = try upsertStore(name: Fanatical.store)
        for order in orders {
            let day = order.date.map { String($0.prefix(10)) }
            // itens avulsos do pedido numa compra; cada pacote na sua (como o
            // bundle do Humble), com o nome do pacote
            var orderPurchase: Int64?
            r.orders += 1
            for item in order.items {
                if item.type == "bundle" {
                    let pid = try upsertPurchase(Purchase(
                        storeId: storeId, remoteKey: "fanatical:\(order._id):\(item._id)",
                        title: item.name, purchasedAt: order.date))
                    for book in (item.bundles ?? []).flatMap({ $0.games ?? [] }) {
                        try importFanaticalItem(book, order: order._id, purchase: pid, into: &r)
                    }
                    continue
                }
                if orderPurchase == nil {
                    orderPurchase = try upsertPurchase(Purchase(
                        storeId: storeId, remoteKey: "fanatical:" + order._id,
                        title: "Fanatical — pedido de \(day ?? order._id)",
                        purchasedAt: order.date))
                }
                try importFanaticalItem(item, order: order._id, purchase: orderPurchase!, into: &r)
            }
        }
        _ = try createSkeletalEditions()
        try rebuildFTS()
        Log.write("sync", "fanatical: \(r.orders) pedidos, \(r.items) itens (\(r.games) jogos/bônus), \(r.files) arquivos")
        return r
    }

    /// Um produto: livro com seus arquivos; jogo/voucher marcado (vai para
    /// Extras). "mixed" e o zip com todos os formatos → "zip".
    private func importFanaticalItem(_ item: Fanatical.Order.Item, order: String,
                                     purchase: Int64, into r: inout FanaticalResult) throws {
        var extras: [String: String] = [:]
        if (item.type ?? "book") != "book" { extras["type"] = "game"; r.games += 1 }
        if let c = item.cover, !c.isEmpty { extras["icon"] = c }
        let json = extras.isEmpty ? nil
            : (try? JSONSerialization.data(withJSONObject: extras)).flatMap { String(data: $0, encoding: .utf8) }
        let itemId = try upsertItem(Item(purchaseId: purchase, remoteName: item.name,
                                         machineName: "fanatical:" + item._id, extras: json))
        r.items += 1
        for file in (item.downloads ?? []).flatMap({ $0.files ?? [] }) {
            guard var fmt = file.format?.lowercased(), !fmt.isEmpty else { continue }
            if fmt == "mixed" { fmt = "zip" }
            _ = try upsertDownload(Download(
                itemId: itemId, format: fmt, sizeBytes: file.size,
                url: Fanatical.link(order: order, file: file._id), md5: file.md5))
            r.files += 1
        }
    }

    /// Na hora de baixar: "fanatical:<pedido>/<arquivo>" vira o link assinado
    /// (expira em minutos, nunca vai pro banco). Sem token ou com falha, o
    /// arquivo fica sem link e o relatorio do download mostra "sem link".
    static func resolveStoreLinks(_ queue: [PlannedFile],
                                  sign: (@Sendable (String, String) async throws -> URL)? = nil) async -> [PlannedFile] {
        guard queue.contains(where: { $0.url?.hasPrefix(Fanatical.linkPrefix) == true }) else { return queue }
        let signer = sign ?? Fanatical.token.map { t in
            { (o: String, f: String) async throws -> URL in try await FanaticalAPI(token: t).signedURL(order: o, file: f) }
        }
        var out = queue
        for i in out.indices {
            guard let u = out[i].url, let (o, f) = Fanatical.parseLink(u) else { continue }
            guard let signer else {
                out[i].url = nil
                continue
            }
            do { out[i].url = try await signer(o, f).absoluteString } catch {
                Log.write("download", "fanatical: link de \(out[i].title) (\(out[i].format)) falhou: \(error)")
                out[i].url = nil
            }
        }
        if signer == nil { Log.write("download", "fanatical: sem sessão — entre em Ajustes para baixar os livros da Fanatical") }
        return out
    }

    /// Sincroniza tudo pela API (token da janela de login).
    public func syncFanatical(_ api: FanaticalAPI) async throws -> FanaticalResult {
        var orders: [Fanatical.Order] = []
        for id in try await api.orderIds() {
            if Task.isCancelled { break }
            orders.append(try await api.order(id))
        }
        return try importFanatical(orders)
    }
}
