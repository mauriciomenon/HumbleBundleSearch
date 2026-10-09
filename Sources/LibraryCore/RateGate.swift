import Foundation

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
///  - bloqueio persistido em disco: o agente diário e o app respeitam o
///    mesmo bloqueio, a rodada de amanhã não insiste num host barrado
public actor RateGate {
    public static let shared = RateGate(store: RateGate.defaultStore)

    /// Host barrado — o chamador trata como "fonte indisponível", nunca
    /// como "livro não encontrado".
    public struct Blocked: Error, CustomStringConvertible {
        public let host: String
        public let until: Date
        public var description: String { "\(host) bloqueado até \(until)" }
    }

    /// Resposta HTTP que não é 200 nem bloqueio (404, 500…).
    public struct HTTPStatus: Error { public let code: Int }

    private let store: URL?
    private var lastSlot: [String: Date] = [:]
    private var blockedUntil: [String: Date] = [:]
    private var calls: [String: Int] = [:]
    private var refusals: [String: Int] = [:]
    /// respostas servidas pelo SourceArchive, sem rede
    private var cacheHits: [String: Int] = [:]

    init(store: URL?) {
        self.store = store
        if let store, let data = try? Data(contentsOf: store),
           let raw = try? JSONDecoder().decode([String: Date].self, from: data) {
            blockedUntil = raw.filter { $0.value > Date() }
        }
    }

    static let defaultStore: URL? = {
        guard let dir = FileManager.default.urls(for: .applicationSupportDirectory,
                                                 in: .userDomainMask).first
        else { return nil }
        return dir.appendingPathComponent("HumbleBundleSearch/rate-blocks.json")
    }()

    /// Intervalo mínimo entre chamadas ao mesmo host. Conservador de
    /// propósito: o app roda em lote, ninguém espera resposta interativa.
    static func interval(for host: String) -> TimeInterval {
        switch host {
        case "covers.openlibrary.org": return 3.1   // 100 req / 5 min
        case "openlibrary.org": return 1.0
        case "www.googleapis.com": return 1.0
        case "itunes.apple.com": return 3.0     // ~20 req/min publico
        case let h where h.hasSuffix("imgix.net"): return 0.2 // CDN da Humble
        default: return 2.0                          // páginas de editora
        }
    }

    /// Bloqueio sem `Retry-After`: cota diária do Google zera em ~24 h;
    /// o resto costuma liberar em 1 h.
    static func defaultCooldown(for host: String) -> TimeInterval {
        host == "www.googleapis.com" ? 24 * 3600 : 3600
    }

    /// GET pelo portão. 200 → dados; 429/403/503 → bloqueia o host e
    /// lança `Blocked`; outro status → `HTTPStatus`.
    public func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        guard let url = request.url, let host = url.host else { throw URLError(.badURL) }
        // resposta ja arquivada e valida: sem rede, sem fila, sem bloqueio
        // (o host barrado nao impede reler o que ja foi buscado)
        let isGET = (request.httpMethod ?? "GET") == "GET"
        if isGET, let hit = SourceArchive.lookup(url) {
            cacheHits[host, default: 0] += 1
            if hit.status != 200 { throw HTTPStatus(code: hit.status) }
            let resp = HTTPURLResponse(url: url, statusCode: 200,
                                       httpVersion: nil, headerFields: nil)!
            return (hit.body, resp)
        }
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
        if request.value(forHTTPHeaderField: "User-Agent") == nil {
            request.setValue("HumbleBundleSearch/1.2 (biblioteca pessoal; macOS)",
                             forHTTPHeaderField: "User-Agent")
        }
        let (data, resp) = try await URLSession.shared.data(for: request)
        guard let http = resp as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        if isGET { SourceArchive.store(url, status: http.statusCode, body: data) }
        switch http.statusCode {
        case 200:
            return (data, http)
        case 429, 403, 503:
            let retry = http.value(forHTTPHeaderField: "Retry-After")
                .flatMap(TimeInterval.init) ?? Self.defaultCooldown(for: host)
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
        (blockedUntil[host] ?? .distantPast) > Date()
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

    private func block(_ host: String, until: Date, code: Int) {
        blockedUntil[host] = until
        Log.write("rate", "\(host) HTTP \(code) — bloqueado até \(until)")
        guard let store else { return }
        // relê o arquivo: app e agente diário escrevem no mesmo
        var merged = (try? Data(contentsOf: store))
            .flatMap { try? JSONDecoder().decode([String: Date].self, from: $0) } ?? [:]
        merged = merged.filter { $0.value > Date() }
        merged[host] = until
        if let data = try? JSONEncoder().encode(merged) {
            try? data.write(to: store, options: .atomic)
        }
    }
}
