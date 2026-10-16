import Foundation
import GRDB
import Network

/// Toda chamada a serviço de terceiros (Google Books, OpenLibrary, capas,
/// páginas de editora) passa por aqui. Antes não havia nada: o Google com
/// cota zerada respondia 429 e o app lia como "sem resultado" e seguia
/// batendo em todo item, todo dia; capas saíam em rajada sem pausa
/// (covers.openlibrary.org bloqueia acima de ~100 req/5 min por IP).
///
///  - espaçamento mínimo por host (reserva de slot — chamadas concorrentes
///    não furam o intervalo)
///  - disjuntor: 429/403/503 bloqueia o host pelo `Retry-After` (ou um
///    padrão por host) e as próximas chamadas falham SEM rede
///  - bloqueio persistido no BANCO (tabela host_blocks): o agente diário e
///    o app respeitam o mesmo bloqueio, a rodada de amanhã não insiste num
///    host barrado. Era rate-blocks.json — migrado e apagado no 1º uso.
public actor RateGate {
    public static let shared = RateGate()

    /// Host barrado — o chamador trata como "fonte indisponível", nunca
    /// como "livro não encontrado".
    public struct Blocked: Error, CustomStringConvertible {
        public let host: String
        public let until: Date
        public var description: String { "\(host) bloqueado até \(until)" }
    }

    /// Resposta HTTP que não é 200 nem bloqueio (404, 500…).
    public struct HTTPStatus: Error { public let code: Int }

    private var lastSlot: [String: Date] = [:]
    /// Ultima leitura de host_blocks — outro processo (agente) pode ter
    /// barrado um host; relido a cada 15 s, nao a cada chamada.
    private var blocksSyncedAt = Date.distantPast
    private var blockedUntil: [String: Date] = [:]
    private var calls: [String: Int] = [:]
    /// Recusas seguidas por host (espera exponencial). So em memoria: cada
    /// rodada do agente recomeca curta — insistir amanha custa 1 chamada.
    private var strikes: [String: Int] = [:]
    private var refusals: [String: Int] = [:]
    /// respostas servidas pelo SourceArchive, sem rede
    private var cacheHits: [String: Int] = [:]

    init() {}

    /// Arquivo antigo dos bloqueios — lido uma vez pro banco e apagado.
    static var legacyStore: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first?.appendingPathComponent("HumbleBundleSearch/rate-blocks.json")
    }

    /// Traz pra memoria os bloqueios vigentes do banco (inclusive os que
    /// o outro processo gravou). Sem banco anexado: so memoria.
    private func syncBlocks(force: Bool = false) {
        let now = Date()
        guard let q = SharedDatabase.queue,
              force || now.timeIntervalSince(blocksSyncedAt) > 15 else { return }
        blocksSyncedAt = now
        do {
            try importLegacyBlocks(into: q)
            let rows = try q.read { d in
                try Row.fetchAll(d, sql: "SELECT host, until FROM host_blocks WHERE until > ?",
                                 arguments: [now])
            }
            // o banco manda (todo bloqueio local tambem e gravado la): um
            // `unblock` de outro processo — chave nova salva no app — vale
            // aqui; antes o MAX com a memoria segurava o bloqueio antigo
            var fresh: [String: Date] = [:]
            for r in rows {
                let host: String = r["host"], until: Date = r["until"]
                fresh[host] = until
            }
            blockedUntil = fresh
        } catch {
            Log.write("rate", "falha ao ler bloqueios do banco: \(error)")
        }
    }

    private func importLegacyBlocks(into q: DatabaseQueue) throws {
        guard let url = Self.legacyStore,
              FileManager.default.fileExists(atPath: url.path) else { return }
        let raw = (try? Data(contentsOf: url))
            .flatMap { try? JSONDecoder().decode([String: Date].self, from: $0) } ?? [:]
        try q.write { d in
            for (host, until) in raw where until > Date() {
                try d.execute(sql: """
                    INSERT INTO host_blocks(host, until, reason) VALUES(?,?,'migrado')
                    ON CONFLICT(host) DO UPDATE SET until = MAX(until, excluded.until)
                    """, arguments: [host, until])
            }
        }
        try FileManager.default.removeItem(at: url)
        Log.write("rate", "rate-blocks.json migrado pro banco (\(raw.count) hosts) e removido")
    }

    /// Intervalo mínimo entre chamadas ao mesmo host. Conservador de
    /// propósito: o app roda em lote, ninguém espera resposta interativa.
    static func interval(for host: String) -> TimeInterval {
        switch host {
        case "covers.openlibrary.org": return 3.1   // 100 req / 5 min
        case "openlibrary.org": return 1.0
        case "www.googleapis.com": return 1.0
        case "itunes.apple.com": return 3.0     // ~20 req/min publico
        case let h where h.hasSuffix("imgix.net"): return 0.2 // CDN da Humble
        // pagina de produto: devagar, senao vem captcha (a 5 s, 549 livros
        // viraram mais de 1 h de trafego continuo e a Amazon barrou)
        case "www.amazon.com", "www.amazon.com.br": return 15.0
        case "brasilapi.com.br": return 1.5
        default: return 2.0                          // páginas de editora
        }
    }

    /// Bloqueio sem `Retry-After`: espera exponencial por host — dobra a
    /// cada recusa seguida, zera na 1a resposta 200, teto de 24 h.
    /// 503 (servidor instavel) comeca em 1 min; 429/403 (cota, captcha) em
    /// 15 min. Antes era fixo (Google 24 h): um 503 na 1a chamada com a
    /// chave nova (14/10) barrou o Google ate o dia seguinte, e so o
    /// "Testar e salvar" dos Ajustes destravava.
    static func cooldown(status: Int, strike: Int) -> TimeInterval {
        let base: TimeInterval = status == 503 ? 60 : 15 * 60
        return min(24 * 3600, base * pow(2, Double(max(0, strike - 1))))
    }

    /// Rede de verdade. Prazo explicito (o padrao de 60 s segurava o lote
    /// num host mudo) e erro SEM a URL: a descricao do URLError trazia a
    /// URL com `key=` do Google para log e terminal.
    static func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
        var req = request
        if req.timeoutInterval >= 60 { req.timeoutInterval = 30 }
        // URL de payload/HTML (pagina da editora, capa) nao alcanca a rede
        // local nem o proprio Mac
        guard let u = req.url, isPublicHTTPS(u) else { throw URLError(.badURL) }
        do {
            // teto de corpo: servidor hostil/comprometido mandando GBs nao
            // enche a RAM (nem o arquivo de respostas no banco). Metadado e
            // capa ficam muito abaixo de 32 MB
            let (bytes, resp) = try await URLSession.shared.bytes(for: req, delegate: PublicRedirects.shared)
            guard resp.expectedContentLength <= maxBody else { throw URLError(.dataLengthExceedsMaximum) }
            var data = Data()
            data.reserveCapacity(Int(max(0, resp.expectedContentLength)))
            for try await b in bytes {
                data.append(b)
                if data.count > maxBody { throw URLError(.dataLengthExceedsMaximum) }
            }
            return (data, resp)
        } catch { throw Redact.networkError(error) }
    }

    static let maxBody = 32 << 20

    /// https para host publico: recusa localhost, .local e IP literal de
    /// loopback, rede privada, link-local, nao especificado (inclusive IPv4
    /// dentro de IPv6). IP so na forma canonica: "127.1", "2130706433" e
    /// "0x7f000001" (que o sistema aceita como 127.0.0.1) sao recusados.
    /// ponytail: nome que RESOLVE para IP interno passa — resolver o DNS e
    /// fixar o IP exigiria interceptar a conexao; app de desktop, pedidos
    /// cegos, sem credencial de nuvem a roubar.
    static func isPublicHTTPS(_ u: URL) -> Bool {
        guard u.scheme?.lowercased() == "https", var h = u.host?.lowercased(), !h.isEmpty else { return false }
        if h.hasPrefix("[") && h.hasSuffix("]") { h = String(h.dropFirst().dropLast()) }
        // "localhost." (FQDN com ponto final) e o mesmo host
        while h.hasSuffix(".") { h.removeLast() }
        guard !h.isEmpty else { return false }
        if h == "localhost" || h.hasSuffix(".localhost") || h.hasSuffix(".local") { return false }
        if let v4 = IPv4Address(h) {
            // forma canonica apenas (IPv4Address aceita so a classica a.b.c.d)
            return h.split(separator: ".").count == 4 && isPublic(Array(v4.rawValue))
        }
        if let v6 = IPv6Address(h) {
            let b = Array(v6.rawValue)
            // ::ffff:a.b.c.d e ::a.b.c.d → confere o IPv4 de dentro
            if b[0 ..< 10].allSatisfy({ $0 == 0 }) && (b[10 ..< 12] == [0xFF, 0xFF] || b[10 ..< 12] == [0, 0]) {
                return isPublic(Array(b[12 ..< 16])) && b != [UInt8](repeating: 0, count: 16)
            }
            if b == [UInt8](repeating: 0, count: 15) + [1] { return false }       // ::1
            if b[0] == 0xFE && (b[1] & 0xC0) == 0x80 { return false }            // fe80::/10
            if (b[0] & 0xFE) == 0xFC { return false }                            // fc00::/7
            return true
        }
        // host so de digitos/hex/pontos que nao e IP canonico: forma
        // alternativa de IP ("127.1", "2130706433", "0x7f.0.0.1")
        // dominio de topo nunca e numerico: ultimo rotulo so de digitos ou
        // "0x…" e forma alternativa de IP
        let last = h.split(separator: ".").last.map(String.init) ?? h
        if last.allSatisfy(\.isNumber) || last.hasPrefix("0x") { return false }
        return true
    }

    private static func isPublic(_ p: [UInt8]) -> Bool {
        !(p[0] == 10 || p[0] == 127 || p[0] == 0 || (p[0] == 169 && p[1] == 254)
          || (p[0] == 172 && (16...31).contains(p[1])) || (p[0] == 192 && p[1] == 168)
          || (p[0] == 100 && (64...127).contains(p[1])))
    }

    /// Redirecionamento so para https publico (o padrao seguia para http
    /// e para a rede interna).
    public final class PublicRedirects: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        public static let shared = PublicRedirects()
        public func urlSession(_ s: URLSession, task: URLSessionTask, willPerformHTTPRedirection r: HTTPURLResponse,
                        newRequest: URLRequest) async -> URLRequest? {
            newRequest.url.map(RateGate.isPublicHTTPS) == true ? newRequest : nil
        }
    }

    /// Esperas antes de repetir um 503 (testes zeram).
    nonisolated(unsafe) static var transientRetryDelays: [TimeInterval] = [2, 5]

    /// GET pelo portão. 200 → dados; 429/403/503 → bloqueia o host e
    /// lança `Blocked`; outro status → `HTTPStatus`.
    public func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        guard let url = request.url, let host = url.host else { throw URLError(.badURL) }
        // fonte desligada em Ajustes: nem rede nem arquivo de respostas
        if let g = MetadataSourceGroup.group(forHost: host), !g.isEnabled {
            throw SourceDisabled(group: g)
        }
        // resposta ja arquivada e valida: sem rede, sem fila, sem bloqueio
        // (o host barrado nao impede reler o que ja foi buscado)
        // paginas enormes (Amazon: ~1,5 MB) nao entram no arquivo de
        // respostas — o que importa delas vai pra field_candidates
        let archive = request.value(forHTTPHeaderField: Self.noArchiveHeader) == nil
        let isGET = (request.httpMethod ?? "GET") == "GET" && archive
        if isGET, let hit = SourceArchive.lookup(url) {
            cacheHits[host, default: 0] += 1
            if hit.status != 200 { throw HTTPStatus(code: hit.status) }
            let resp = HTTPURLResponse(url: url, statusCode: 200,
                                       httpVersion: nil, headerFields: nil)!
            return (hit.body, resp)
        }
        syncBlocks() // bloqueio gravado por outro processo vale aqui
        let now = Date()
        if let until = blockedUntil[host], until > now {
            refusals[host, default: 0] += 1
            throw Blocked(host: host, until: until)
        }
        // reserva o slot ANTES do await — a reentrância do actor deixaria
        // duas chamadas lerem o mesmo lastSlot e saírem juntas
        let slot = max(now, (lastSlot[host] ?? .distantPast)
                       .addingTimeInterval(Self.interval(for: host)))
        lastSlot[host] = slot
        let wait = slot.timeIntervalSince(now)
        if wait > 0 { try await Task.sleep(for: .seconds(wait)) }
        // outro caminho pode ter barrado o host durante a espera
        if let until = blockedUntil[host], until > Date() {
            refusals[host, default: 0] += 1
            throw Blocked(host: host, until: until)
        }
        calls[host, default: 0] += 1
        // OpenLibrary pede cliente identificado; o UA genérico do
        // CFNetwork parece robô anônimo. Quem já define UA (scraper) mantém
        var request = request
        request.setValue(nil, forHTTPHeaderField: Self.noArchiveHeader)
        if request.value(forHTTPHeaderField: "User-Agent") == nil {
            request.setValue("HumbleBundleSearch/1.2 (biblioteca pessoal; macOS)",
                             forHTTPHeaderField: "User-Agent")
        }
        var (data, resp) = try await Self.send(request)
        // 503 sem Retry-After e soluço do servidor: o Google devolve um 503
        // isolado com a chave boa. Antes ele pausava o host 1 min e o lote
        // inteiro (124 livros em 25 s) passava "Google bloqueado" (14/10).
        // Tenta de novo na hora, com espera curta, antes de pausar.
        for delay in Self.transientRetryDelays {
            guard let h = resp as? HTTPURLResponse, h.statusCode == 503,
                  h.value(forHTTPHeaderField: "Retry-After") == nil else { break }
            try await Task.sleep(for: .seconds(delay))
            calls[host, default: 0] += 1
            (data, resp) = try await Self.send(request)
        }
        guard let http = resp as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        if isGET { SourceArchive.store(url, status: http.statusCode, body: data) }
        switch http.statusCode {
        case 200:
            strikes[host] = nil // respondeu: a proxima recusa volta ao inicio
            return (data, http)
        case 429, 403, 503:
            strikes[host, default: 0] += 1
            let retry = http.value(forHTTPHeaderField: "Retry-After")
                .flatMap(TimeInterval.init)
                ?? Self.cooldown(status: http.statusCode, strike: strikes[host]!)
            let until = Date().addingTimeInterval(retry)
            block(host, until: until, code: http.statusCode)
            throw Blocked(host: host, until: until)
        default:
            throw HTTPStatus(code: http.statusCode)
        }
    }

    public func data(from url: URL) async throws -> (Data, HTTPURLResponse) {
        try await data(for: URLRequest(url: url))
    }

    /// Host barrado agora? Laços longos param cedo em vez de iterar
    /// centenas de itens só pra receber `Blocked` em cada um.
    public func isBlocked(_ host: String) -> Bool {
        syncBlocks()
        return (blockedUntil[host] ?? .distantPast) > Date()
    }

    /// "openlibrary.org 120 chamadas, www.googleapis.com bloqueado…" —
    /// vai pro log no fim de cada passada: volume visível, não silencioso.
    public func summary() -> String {
        let hosts = Set(calls.keys).union(refusals.keys).union(cacheHits.keys)
            .union(blockedUntil.keys).sorted()
        return hosts.map { h in
            var s = "\(h) \(calls[h] ?? 0) chamadas"
            if let r = refusals[h], r > 0 { s += ", \(r) recusadas sem rede" }
            if let c = cacheHits[h], c > 0 { s += ", \(c) do arquivo (sem rede)" }
            if isBlocked(h) { s += ", BLOQUEADO até \(blockedUntil[h]!)" }
            return s
        }.joined(separator: "; ")
    }

    /// Cabecalho interno (nao sai na rede): nao arquivar esta resposta.
    public static let noArchiveHeader = "X-HBS-No-Archive"

    /// Barra o host por fora do status HTTP (ex.: 200 com pagina de
    /// captcha da Amazon — insistir so piora).
    public func blockHost(_ host: String, for seconds: TimeInterval, reason: String) {
        block(host, until: Date().addingTimeInterval(seconds), code: 0)
        Log.write("rate", "\(host) barrado: \(reason)")
    }

    /// Tira o bloqueio (memoria e banco) — chave do Google testada e salva:
    /// o 429 de antes era da cota anonima, nao vale para a chave nova.
    public func unblock(_ host: String) {
        blockedUntil[host] = nil
        guard let q = SharedDatabase.queue else { return }
        do {
            try q.write { d in
                try d.execute(sql: "DELETE FROM host_blocks WHERE host = ?", arguments: [host])
            }
            Log.write("rate", "\(host) desbloqueado")
        } catch {
            Log.write("rate", "falha ao desbloquear \(host): \(error)")
        }
    }

    private func block(_ host: String, until: Date, code: Int) {
        blockedUntil[host] = until
        Log.write("rate", "\(host) HTTP \(code) — bloqueado até \(until)")
        guard let q = SharedDatabase.queue else { return }
        do {
            // MAX: app e agente podem barrar o mesmo host — vale o mais longo
            try q.write { d in
                try d.execute(sql: """
                    INSERT INTO host_blocks(host, until, reason) VALUES(?,?,?)
                    ON CONFLICT(host) DO UPDATE SET until = MAX(until, excluded.until),
                        reason = excluded.reason
                    """, arguments: [host, until, "HTTP \(code)"])
            }
        } catch {
            // bloqueio em memoria continua valendo nesta execucao
            Log.write("rate", "falha ao gravar bloqueio de \(host): \(error)")
        }
    }
}
