import Foundation

public struct ImportResult: Sendable {
    public var ordersSeen = 0
    public var itemsUpserted = 0
    public var downloadsUpserted = 0
    /// Orders que a API não devolveu (HTTP != 200) — sync parcial não
    /// pode fingir sucesso completo.
    public var ordersFailed = 0
}

public enum ImportError: Error {
    case invalidExport
    case duplicateHeader
    case http(Int)
}

private struct HumbleOrder: Decodable {
    var gamekey: String?
    var product: Product?
    var created: String?
    var amountSpent: Double?
    var currency: String?
    var subproducts: [Subproduct]?

    struct Product: Decodable {
        var humanName: String?
        var machineName: String?
    }
    struct Subproduct: Decodable {
        var machineName: String?
        var humanName: String?
        var url: String?
        var icon: String?
        var payee: Payee?
        var downloads: [DownloadGroup]?

        struct Payee: Decodable {
            var humanName: String?
            var machineName: String?
        }
        struct DownloadGroup: Decodable {
            var platform: String?
            var downloadStruct: [Entry]?
            struct Entry: Decodable {
                var name: String?
                var fileSize: Int64?
                var md5: String?
                var url: WebURL?
                struct WebURL: Decodable { var web: String? }
            }
        }
    }
}

/// Cancela redirect pra host fora de *.humblebundle.com — URLSession
/// repassa headers explícitos (Cookie) no redirect, e um open-redirect
/// do Humble vazaria a sessão pra domínio terceiro. `shared` não aceita
/// delegate, então a sessão é própria e efêmera.
private final class HumbleRedirectGuard: NSObject, URLSessionTaskDelegate {
    /// host exato ou subdomínio — hasSuffix("humblebundle.com") casaria
    /// "evilhumblebundle.com" (review de segurança)
    static func isHumble(_ host: String?) -> Bool {
        host == "humblebundle.com" || host?.hasSuffix(".humblebundle.com") == true
    }
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(Self.isHumble(request.url?.host) ? request : nil)
    }
}

/// Sync M2/M3: fetch autenticado da API do Humble com o cookie _simpleauth_sess.
public enum HumbleSync {
    private static let session = URLSession(
        configuration: .ephemeral, delegate: HumbleRedirectGuard(),
        delegateQueue: nil)

    /// GET autenticado: cookie no header + guard do host final (o
    /// delegate já cancela redirect pra fora de *.humblebundle.com).
    private static func authedGet(_ url: String, cookie: String)
        async throws -> (Data, HTTPURLResponse) {
        var req = URLRequest(url: URL(string: url)!)
        req.setValue("_simpleauth_sess=\(cookie)", forHTTPHeaderField: "Cookie")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, resp) = try await session.data(for: req)
        let http = resp as! HTTPURLResponse
        guard HumbleRedirectGuard.isHumble(http.url?.host)
        else { throw ImportError.http(http.statusCode) }
        return (data, http)
    }

    /// `failed` conta orders que a API não devolveu — o chamador reporta
    /// sync parcial em vez de fingir sucesso completo.
    public static func fetchOrders(cookie: String, skip: Set<String> = [])
        async throws -> (orders: [Any], failed: Int) {
        let (listData, listResp) = try await authedGet(
            "https://www.humblebundle.com/api/v1/user/order?all_tpkds=true&ajax=true",
            cookie: cookie)
        guard listResp.statusCode == 200 else { throw ImportError.http(listResp.statusCode) }
        guard let list = try JSONSerialization.jsonObject(with: listData) as? [Any] else {
            throw ImportError.invalidExport
        }

        var orders: [Any] = []
        var failed = 0
        for entry in list {
            // a API de lista ja devolveu os dois formatos: [{"gamekey":…}]
            // e ["ABC123",…] — so dict deixava o sync passar com 0 orders
            let key = (entry as? [String: Any])?["gamekey"] as? String
                ?? entry as? String
            guard let key, !skip.contains(key),
                  let safe = key.addingPercentEncoding(
                      withAllowedCharacters: .alphanumerics)
            else { continue }
            // um pedido que falha (rede, JSON) conta como falha DELE: antes o
            // erro abortava a sync inteira e descartava os ja baixados — e se
            // aquele pedido falhasse sempre, nenhuma sync terminava
            var obj: [String: Any]
            do {
                let (odata, oresp) = try await authedGet(
                    "https://www.humblebundle.com/api/v1/order/\(safe)?all_tpkds=true",
                    cookie: cookie)
                guard oresp.statusCode == 200,
                      let o = try JSONSerialization.jsonObject(with: odata) as? [String: Any]
                else { failed += 1; continue }
                obj = o
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                Log.write("sync", "pedido \(Redact.gamekey(key)) falhou: \(Redact.networkError(error))")
                failed += 1
                continue
            }
            obj["gamekey"] = key // order detail nem sempre traz o gamekey
            orders.append(obj)
            try await Task.sleep(for: .milliseconds(250)) // educado com a API
        }
        return (orders, failed)
    }

    /// Busca UM pedido pelo gamekey (o `key=` do link /downloads?key=…).
    /// Mesma rota do sync de lista, mas sem varrer a conta inteira.
    public static func fetchOrder(cookie: String, key: String) async throws -> [String: Any]? {
        // key vem de URL colada — escapa caracteres que quebrariam a path
        let safe = key.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? key
        let (data, resp) = try await authedGet(
            "https://www.humblebundle.com/api/v1/order/\(safe)?all_tpkds=true",
            cookie: cookie)
        let code = resp.statusCode
        // 404 = pedido nao existe; 401/403 = sessao expirada (chamador
        // recaptura e tenta de novo) — engolir os dois como nil escondia
        // "sessao morta" atras de "pedido nao encontrado"
        guard code == 200 else {
            if code == 404 { return nil }
            throw ImportError.http(code)
        }
        guard var obj = try JSONSerialization.jsonObject(with: data)
                as? [String: Any] else { return nil }
        obj["gamekey"] = key // order detail nem sempre traz o gamekey
        return obj
    }
}

extension LibraryDatabase {
    /// Editora pelo dominio do link do proprio livro.
    static func publisherOfURL(_ url: String?) -> String? {
        guard let host = url.flatMap({ URL(string: $0)?.host?.lowercased() }) else { return nil }
        let map: [(String, String)] = [
            ("packtpub.com", "Packt"), ("manning.com", "Manning Publications"),
            ("oreilly.com", "O'Reilly"), ("makershed.com", "O'Reilly"),
            ("makezine.com", "O'Reilly"), ("nostarch.com", "No Starch Press"),
            ("informit.com", "Pearson"), ("ciscopress.com", "Pearson"),
            ("wiley.com", "Wiley"), ("apress.com", "Springer"),
            ("springer.com", "Springer"), ("pragprog.com", "Pragmatic Programmers"),
        ]
        return map.first { host == $0.0 || host.hasSuffix("." + $0.0) }?.1
    }

    /// Editora do item. A Humble erra as duas pistas, cada uma as vezes:
    /// payee "Packt" num livro da Manning (link manning.com, bundle "by
    /// Manning") e link packtpub.com num O'Reilly (payee e bundle "by
    /// O'Reilly" certos). Payee e o padrao; o dominio do link so vence
    /// quando discorda E o nome do bundle confirma o dominio.
    static func resolvePayee(_ payee: String?, url: String?, bundle: String?) -> String? {
        guard let payee, !payee.isEmpty else { return publisherOfURL(url) }
        guard let fromURL = publisherOfURL(url),
              publishingHouse(fromURL) != publishingHouse(payee),
              let bundle else { return payee }
        let b = AdvancedSearch.norm(bundle, false)
        let says = { (p: String) in b.contains(AdvancedSearch.norm(canonicalPublisher(p), false)) }
        return says(fromURL) && !says(payee) ? fromURL : payee
    }

    /// Importa humble-export.json (array de orders) — M1.
    @discardableResult
    public func importHumbleExport(_ data: Data, source: String = "humble-export.json") throws -> ImportResult {
        guard let rawOrders = try JSONSerialization.jsonObject(with: data) as? [Any] else {
            throw ImportError.invalidExport
        }
        return try importOrders(rawOrders, source: source)
    }

    /// Sync ao vivo — M2/M3: busca orders e passa pelo mesmo pipeline idempotente.
    @discardableResult
    public func syncHumble(cookie: String) async throws -> ImportResult {
        // incremental: pedido ja baixado nos ultimos 30 dias nao e
        // rebaixado (antes: os 62 pedidos TODO DIA, pedido antigo nao muda)
        let known = try recentlySyncedKeys()
        let (orders, failed) = try await HumbleSync.fetchOrders(cookie: cookie,
                                                               skip: known)
        var notes: [String] = []
        if failed > 0 { notes.append("\(failed) orders falharam na API") }
        if !known.isEmpty { notes.append("\(known.count) pedidos já atualizados, não rebaixados") }
        var r = try importOrders(orders, source: "humble-sync",
                                 notes: notes.isEmpty ? nil : notes.joined(separator: "; "))
        r.ordersFailed += failed // soma com falhas de decode do import
        return r
    }

    /// Gamekeys do Humble com payload gravado ha menos de `days` dias —
    /// o sync pula esses; cada pedido ainda e revisto 1x por mes
    /// (o Humble pode acrescentar formato/arquivo a um pedido antigo).
    func recentlySyncedKeys(days: Int = 30) throws -> Set<String> {
        try db.read { d in
            Set(try String.fetchAll(d, sql: """
                SELECT p.remote_key FROM purchases p
                JOIN stores s ON s.id = p.store_id
                WHERE s.name = 'humble' AND p.remote_payload IS NOT NULL
                  AND p.synced_at >= datetime('now', ?)
                """, arguments: ["-\(days) days"]))
        }
    }

    public enum SyncAuthError: Error { case noSession }

    /// Sync com resolução de sessão: usa o cookie salvo; se a API responder
    /// 401/403 (expirado), invalida e re-captura do Safari/Keychain — o app
    /// não fica preso ao cookie colado nem depende do Safari pra sempre.
    @discardableResult
    public func syncHumbleAuto() async throws -> ImportResult {
        guard let cookie = SessionStore.resolveCookie() else {
            throw SyncAuthError.noSession
        }
        do {
            return try await syncHumble(cookie: cookie)
        } catch ImportError.http(let code) where code == 401 || code == 403 {
            SessionStore.clear()
            guard let fresh = SafariCookies.humbleSession()
                    ?? Keychain.get(account: "humble_session") else {
                throw SyncAuthError.noSession
            }
            try? SessionStore.save(fresh)
            return try await syncHumble(cookie: fresh)
        }
    }

    /// Pipeline compartilhado. Idempotente: upsert por gamekey/machine_name;
    /// raw payload de cada order fica em purchases.remote_payload.
    /// `notes` vai pra auditoria em sync_runs (ex.: "N orders falharam").
    @discardableResult
    public func importOrders(_ rawOrders: [Any], source: String,
                             notes: String? = nil) throws -> ImportResult {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let storeId = try upsertStore(name: "humble", url: "https://www.humblebundle.com", country: "us")
        var result = ImportResult()

        for raw in rawOrders {
            guard let orderData = try? JSONSerialization.data(withJSONObject: raw),
                  let rawString = String(data: orderData, encoding: .utf8),
                  let order = try? decoder.decode(HumbleOrder.self, from: orderData),
                  let key = order.gamekey else {
                // order que nao decodifica some do sync sem rastro —
                // conta como falha parcial igual às falhas de API
                result.ordersFailed += 1
                continue
            }
            result.ordersSeen += 1

            let purchaseId = try upsertPurchase(Purchase(
                storeId: storeId,
                remoteKey: key,
                title: order.product?.humanName ?? order.product?.machineName ?? key,
                purchasedAt: order.created,
                totalCents: Self.cents(order.amountSpent),
                currency: order.currency,
                remotePayload: rawString))

            for sub in order.subproducts ?? [] {
                let name = sub.humanName ?? sub.machineName ?? ""
                guard !name.isEmpty else { continue }
                // sem machine_name, dois subprodutos do mesmo pedido viravam a
                // mesma chave "" e um apagava o outro: o nome serve de chave
                let machine = (sub.machineName?.isEmpty == false ? sub.machineName : nil)
                    ?? "nome:" + name
                var extras: [String: String] = [:]
                if let payee = LibraryDatabase.resolvePayee(
                    sub.payee?.humanName, url: sub.url,
                    bundle: order.product?.humanName) {
                    extras["payee"] = payee
                    // o valor cru fica guardado quando foi corrigido
                    if payee != sub.payee?.humanName { extras["payee_humble"] = sub.payee?.humanName }
                }
                if let url = sub.url { extras["url"] = url }
                if let icon = sub.icon { extras["icon"] = icon }
                let extrasJSON = extras.isEmpty ? nil
                    : (try? JSONSerialization.data(withJSONObject: extras))
                        .flatMap { String(data: $0, encoding: .utf8) }
                let itemId = try upsertItem(Item(
                    purchaseId: purchaseId, remoteName: name,
                    machineName: machine, extras: extrasJSON))
                result.itemsUpserted += 1

                // formato e a chave do arquivo no item: nome repetido no mesmo
                // subproduto (outra plataforma, dois "Download") ganha sufixo
                // em vez de sobrescrever o primeiro. ponytail: 0 casos nos
                // 1881 arquivos reais; sufixo pela ordem do payload
                var seenFormats: [String: Int] = [:]
                for group in sub.downloads ?? [] {
                    for entry in group.downloadStruct ?? [] {
                        let base = (entry.name ?? group.platform ?? "unknown").lowercased()
                        seenFormats[base, default: 0] += 1
                        let n = seenFormats[base]!
                        _ = try upsertDownload(Download(
                            itemId: itemId,
                            format: n == 1 ? base : "\(base) \(n)",
                            sizeBytes: entry.fileSize,
                            url: entry.url?.web,
                            md5: entry.md5))
                        result.downloadsUpserted += 1
                    }
                }
            }
        }
        // todo item novo ja nasce com edicao (esqueleto): sem isso ficava
        // fora de Obras ate a proxima rodada de enriquecimento
        _ = try createSkeletalEditions()
        try rebuildFTS()
        let auditNotes = [notes,
                          result.ordersFailed > 0
                            ? "\(result.ordersFailed) orders nao decodificaram"
                            : nil]
            .compactMap { $0 }.joined(separator: "; ")
        try recordSync(source: source, purchasesSeen: result.ordersSeen,
                       notes: auditNotes.isEmpty ? nil : auditNotes)
        return result
    }
}
