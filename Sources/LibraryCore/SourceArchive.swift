import Foundation
import GRDB

/// Arquivo das respostas cruas das fontes externas (Google Books,
/// OpenLibrary, Apple Books, paginas de editora), DENTRO do banco.
///
/// Por que: antes so o resultado interpretado era gravado e o resto ia
/// fora. Cada melhoria de regra (casamento de titulo, ano, autores)
/// exigia buscar tudo de novo na rede — 946 chamadas num unico ensaio.
/// Agora a mesma pergunta respondida nos ultimos meses volta do banco,
/// sem rede, e reprocessar com regra nova custa zero chamadas.
///
/// Fica no `RateGate` (por onde passa TODA chamada externa), entao vale
/// pra todas as fontes de uma vez, sem cada uma ter seu cache.
/// So texto (JSON/HTML) — capas tem a tabela propria (cover_blobs).
/// A sessao do Humble nao passa pelo RateGate: nunca e arquivada.
public enum SourceArchive {
    /// Banco que recebe o arquivo — o app/CLI registram o banco aberto.
    /// Sem banco anexado (testes), tudo segue sem cache.
    nonisolated(unsafe) private static var attached: DatabaseQueue?

    public static func attach(_ lib: LibraryDatabase) { attached = lib.db }
    static func attach(queue: DatabaseQueue?) { attached = queue }

    /// Validade: resposta boa vale meses (livro publicado nao muda);
    /// "nao existe" (404) vale menos — o catalogo da fonte cresce.
    static let okMaxAge: TimeInterval = 180 * 86400
    static let notFoundMaxAge: TimeInterval = 30 * 86400

    /// Chave = URL sem parametros de credencial (a chave do Google nao
    /// pode ir pro banco nem separar a mesma pergunta em duas linhas).
    static func key(_ url: URL) -> String {
        guard var c = URLComponents(url: url, resolvingAgainstBaseURL: false)
        else { return url.absoluteString }
        c.queryItems = c.queryItems?.filter {
            !["key", "api_key", "apikey", "token"].contains($0.name.lowercased())
        }
        if c.queryItems?.isEmpty == true { c.queryItems = nil }
        return c.url?.absoluteString ?? url.absoluteString
    }

    /// JSON/HTML/XML — imagem e binario ficam fora.
    static func isText(_ d: Data) -> Bool {
        guard let first = d.first(where: { ![0x20, 0x09, 0x0A, 0x0D, 0xEF, 0xBB, 0xBF].contains($0) })
        else { return false }
        return first == UInt8(ascii: "{") || first == UInt8(ascii: "[")
            || first == UInt8(ascii: "<")
    }

    public struct Hit: Sendable { public let status: Int; public let body: Data }

    /// Resposta arquivada e ainda valida pra esta URL, se houver.
    static func lookup(_ url: URL, now: Date = Date()) -> Hit? {
        guard let q = attached else { return nil }
        return try? q.read { d -> Hit? in
            guard let row = try Row.fetchOne(d, sql: """
                    SELECT status, body, fetched_at FROM source_records WHERE key=?
                    """, arguments: [key(url)]),
                  let at = row["fetched_at"] as Date? else { return nil }
            let status: Int = row["status"]
            let age = now.timeIntervalSince(at)
            guard age < (status == 200 ? okMaxAge : notFoundMaxAge) else { return nil }
            return Hit(status: status, body: row["body"] ?? Data())
        }
    }

    /// Guarda 200 (so texto) e 404/410. Bloqueio/erro nao e resposta.
    static func store(_ url: URL, status: Int, body: Data, now: Date = Date()) {
        guard let q = attached else { return }
        let keep: Bool = switch status {
        case 200: isText(body)
        case 404, 410: true
        default: false
        }
        guard keep else { return }
        do {
            try q.write { d in
                try d.execute(sql: """
                    INSERT INTO source_records(key,host,status,body,fetched_at)
                    VALUES(?,?,?,?,?)
                    ON CONFLICT(key) DO UPDATE SET status=excluded.status,
                        body=excluded.body, fetched_at=excluded.fetched_at
                    """, arguments: [key(url), url.host ?? "", status,
                                     status == 200 ? body : Data(), now])
            }
        } catch {
            // cache e otimizacao: falhar aqui nao pode derrubar a busca
            Log.write("archive", "falha ao arquivar \(url.host ?? "?"): \(error)")
        }
    }
}
