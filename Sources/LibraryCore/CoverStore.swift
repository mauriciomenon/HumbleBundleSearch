import Foundation
import CryptoKit
import GRDB
import ImageIO

/// Capas guardadas DENTRO do banco (tabela `cover_blobs`). Historico:
/// ~/Library/Caches (o macOS purgava ~700 capas) → arquivos soltos em
/// Application Support/covers (fora do backup do banco) → agora o
/// library.sqlite sozinho contem tudo: um arquivo, um backup completo.
/// Chave = md5 da URL. Dentro do LibraryDatabase use as funcoes que
/// recebem `Database` (mesma transacao); a UI le pela conexao do banco
/// do app registrada com `attach` — mesma conexao, sem segunda porta.
public enum CoverStore {
    /// Conexao do banco do processo (SharedDatabase) — a UI le miniaturas
    /// por ela; antes do banco abrir a UI nao tem capa.
    private static var attached: DatabaseQueue? { SharedDatabase.queue }

    public enum StoreError: Error { case noDatabase }

    /// md5 hex da URL — mesmo nome dos arquivos antigos de covers/.
    /// Chave de busca, nao seguranca: precisa casar com os nomes legados.
    static func key(_ url: URL) -> String {
        Insecure.MD5.hash(data: Data(url.absoluteString.utf8))
            .map { String(format: "%02x", $0) }.joined()
    }

    /// Placeholder em branco do OpenLibrary (~43 B) nao e capa; custom/
    /// book sao bytes do usuario/arquivo e valem com qualquer tamanho.
    private static func isReal(_ url: URL, size: Int) -> Bool {
        url.scheme == "custom" || url.scheme == "book" || size > 500
    }

    static func data(_ d: Database, _ url: URL) throws -> Data? {
        guard let blob = try Data.fetchOne(d, sql:
                "SELECT data FROM cover_blobs WHERE key=?",
                arguments: [key(url)]),
              isReal(url, size: blob.count) else { return nil }
        return blob
    }

    static func exists(_ d: Database, _ url: URL) throws -> Bool {
        let size = try Int.fetchOne(d, sql:
            "SELECT length(data) FROM cover_blobs WHERE key=?",
            arguments: [key(url)])
        return size.map { isReal(url, size: $0) } ?? false
    }

    /// Bytes que decodificam como imagem e cabem no teto (20 MB). Toda
    /// gravacao de capa passa por aqui: pagina HTML de erro, arquivo
    /// corrompido ou resposta enorme nunca viram capa nem sobrescrevem uma.
    static func isImage(_ blob: Data) -> Bool {
        guard blob.count <= 20 << 20,
              let src = CGImageSourceCreateWithData(blob as CFData, nil),
              CGImageSourceGetCount(src) > 0 else { return false }
        return CGImageSourceCopyPropertiesAtIndex(src, 0, nil) != nil
    }

    /// Decodifica a imagem inteira — escolha do usuario (uma por vez).
    static func isImageFully(_ blob: Data) -> Bool {
        guard isImage(blob), let src = CGImageSourceCreateWithData(blob as CFData, nil) else { return false }
        return CGImageSourceCreateImageAtIndex(src, 0, nil) != nil
    }

    static func put(_ d: Database, _ blob: Data, _ url: URL) throws {
        guard isImage(blob) else {
            throw CocoaError(.fileReadCorruptFile, userInfo: [NSLocalizedDescriptionKey:
                "A imagem não pôde ser lida (ou passa de 20 MB); a capa não foi gravada."])
        }
        try d.execute(sql: """
            INSERT INTO cover_blobs(key,url,data) VALUES(?,?,?)
            ON CONFLICT(key) DO UPDATE SET url=excluded.url,
                data=excluded.data, stored_at=CURRENT_TIMESTAMP
            """, arguments: [key(url), url.absoluteString, blob])
    }

    /// Registra uma capa candidata em edition_covers. `selected` só é
    /// marcado quando a capa entrou em extras.cover — OR IGNORE não
    /// atualiza linha existente, então o flag é reforçado depois.
    public static func registerCover(_ d: Database, editionId: Int64,
                                     source: String, url: String,
                                     selected: Bool) throws {
        try d.execute(sql: """
            INSERT OR IGNORE INTO
                edition_covers(edition_id,source,url,selected)
            VALUES(?,?,?,?)
            """, arguments: [editionId, source, url, selected])
        if selected {
            try d.execute(sql: """
                UPDATE edition_covers SET selected = (url = ?)
                WHERE edition_id = ?
                """, arguments: [url, editionId])
        }
    }

    /// Fonte da capa a partir do URL — rotulo da versao no seletor.
    public static func source(for url: URL) -> String {
        if url.scheme == "custom" { return "custom" }
        if url.scheme == "book" { return "book" }
        switch url.host {
        case "books.google.com", "books.googleusercontent.com",
             "encrypted-tbn0.gstatic.com": return "google"
        case "covers.openlibrary.org": return "openlibrary"
        case let h? where h.hasSuffix("mzstatic.com"): return "apple"
        default:
            // icones do payload Humble vem do imgix da loja
            guard let h = url.host else { return "publisher" }
            return h.contains("humble") || h.contains("imgix")
                ? "humble" : "publisher"
        }
    }

    /// Bytes da capa guardada (UI) — nil sem banco anexado ou sem capa.
    /// Pela conexao de leitura: a `queue` fica presa durante a copia do
    /// banco (guarded/backup) e a UI chama isto na thread principal.
    public static func cached(_ url: URL) -> Data? {
        try? SharedDatabase.readQueue?.read { try data($0, url) }
    }

    /// Guarda a capa baixada pela UI (exibicao sob demanda).
    public static func store(_ blob: Data, for url: URL) throws {
        guard let q = attached else { throw StoreError.noDatabase }
        try store(blob, for: url, in: q)
    }

    /// Fila capturada por quem chama: fora da main, ler SharedDatabase.queue
    /// corre com a troca dela na restauracao.
    public static func store(_ blob: Data, for url: URL, in q: DatabaseQueue) throws {
        try q.write { try put($0, blob, url) }
    }

    /// A fila de agora (na main), para passar a store(_:for:in:).
    public static var currentQueue: DatabaseQueue? { attached }
}

extension LibraryDatabase {
    /// Importa a pasta antiga `covers/` (vizinha do banco) para dentro do
    /// banco e manda a pasta pro Lixo — so depois de conferir que TODO
    /// arquivo virou linha. Pasta ausente (banco novo, copia em outro
    /// lugar, banco em memoria) = nada a fazer.
    nonisolated static func importLegacyCoverFiles(_ q: DatabaseQueue,
                                                   dbPath: String) {
        let fm = FileManager.default
        let dir = URL(fileURLWithPath: dbPath).deletingLastPathComponent()
            .appendingPathComponent("covers", isDirectory: true)
        guard let names = try? fm.contentsOfDirectory(atPath: dir.path)
        else { return }
        let files = names.filter { !$0.hasPrefix(".") }
        do {
            try q.write { d in
                for f in files {
                    let blob = try Data(contentsOf: dir.appendingPathComponent(f),
                                        options: .alwaysMapped)
                    // OR IGNORE: capa ja no banco (gravada depois) ganha
                    try d.execute(sql: """
                        INSERT OR IGNORE INTO cover_blobs(key,data) VALUES(?,?)
                        """, arguments: [f, blob])
                }
            }
            let inDB = try q.read { d in
                try files.filter {
                    try Bool.fetchOne(d, sql:
                        "SELECT 1 FROM cover_blobs WHERE key=?",
                        arguments: [$0]) == true
                }.count
            }
            guard inDB == files.count else {
                Log.write("covers", "import incompleto \(inDB)/\(files.count) — pasta mantida")
                return
            }
            try fm.trashItem(at: dir, resultingItemURL: nil)
            Log.write("covers", "\(files.count) capa(s) importadas pro banco; pasta covers/ no Lixo")
        } catch {
            // nada apagado: a pasta continua e o import roda de novo
            Log.write("covers", "import das capas falhou: \(error)")
        }
    }
}

/// Uma versao de capa conhecida da edicao — seletor no sheet de edicao.
public struct EditionCover: Sendable, Identifiable {
    public let id: Int64
    public let source: String   // google | openlibrary | publisher | book | custom | humble
    public let url: String
    public let selected: Bool
    public let cached: Bool

    /// Rotulo curto da fonte na UI.
    public var sourceLabel: String {
        switch source {
        case "google": return "Google"
        case "openlibrary": return "OpenLibrary"
        case "publisher": return "Editora"
        case "book": return "Arquivo"
        case "custom": return "Manual"
        case "humble": return "Humble"
        case "apple": return "Apple Books"
        default: return source
        }
    }
}

extension LibraryDatabase {
    /// Registra uma capa candidata na edicao. Se a edicao ainda nao tem
    /// capa selecionada, esta vira a selecionada; caso contrario fica como
    /// alternativa no seletor — nada e sobrescrito nem perdido.
    /// `select: true` (escolha do usuario) forca a selecao.
    @discardableResult
    public func addCoverCandidate(_ editionId: Int64, url: String,
                                  source: String? = nil,
                                  select: Bool = false) throws -> Bool {
        guard let u = URL(string: url), !url.isEmpty else { return false }
        let src = source ?? CoverStore.source(for: u)
        return try db.write { d in
            try d.execute(sql: """
                INSERT OR IGNORE INTO edition_covers(edition_id,source,url,selected)
                VALUES(?,?,?,0)
                """, arguments: [editionId, src, url])
            let hasCover = (try String.fetchOne(d, sql: """
                SELECT COALESCE(json_extract(extras,'$.cover'),'')
                FROM editions WHERE id=?
                """, arguments: [editionId])) ?? ""
            // selecionada quando: escolha explicita, edicao sem capa,
            // ou o candidato E a capa atual (apply grava extras.cover
            // antes de registrar a versao)
            let becomesSelected = select || hasCover.isEmpty || hasCover == url
            if becomesSelected {
                // a fonte da capa e conhecida: declarada aqui, nao herdada de
                // outra gravacao que esteja com fonte ativa na mesma conexao
                try Self.setSource(d, src)
                try d.execute(sql: """
                    UPDATE editions SET extras =
                        json_set(COALESCE(extras,'{}'),'$.cover',?)
                    WHERE id=?
                    """, arguments: [url, editionId])
                try d.execute(sql: """
                    UPDATE edition_covers SET selected = (url = ?)
                    WHERE edition_id=?
                    """, arguments: [url, editionId])
            }
            return becomesSelected
        }
    }

    /// Versões de capa registradas na edicao — seletor no sheet de edicao.
    /// `cached` diz se os bytes ja estao em disco (exibicao offline).
    public func editionCovers(_ editionId: Int64) throws -> [EditionCover] {
        try db.read { d in
            try Row.fetchAll(d, sql: """
                SELECT id, source, url, selected FROM edition_covers
                WHERE edition_id=? ORDER BY selected DESC, id
                """, arguments: [editionId])
            .compactMap { r -> EditionCover? in
                guard let id = r["id"] as Int64?,
                      let url = r["url"] as String?,
                      let u = URL(string: url) else { return nil }
                return EditionCover(id: id, source: r["source"] as String,
                                    url: url,
                                    selected: r["selected"] as Bool,
                                    cached: try CoverStore.exists(d, u))
            }
        }
    }

    /// Bytes de uma capa guardada no banco.
    public func coverData(_ url: URL) throws -> Data? {
        try db.read { try CoverStore.data($0, url) }
    }

    /// Escolhe uma das versoes registradas (seletor) — mesma regra de
    /// addCoverCandidate(select:) mas sem inserir URL nova.
    public func selectEditionCover(_ editionId: Int64, url: String) throws {
        _ = try addCoverCandidate(editionId, url: url, select: true)
        // escolha SUA: marcada como manual — a capa do arquivo (e qualquer
        // troca automatica) nao passa por cima dela
        try db.write { d in
            try d.execute(sql: """
                INSERT INTO field_sources(subject, subject_id, field, source, at)
                VALUES('edition', ?, 'capa', 'manual', datetime('now'))
                ON CONFLICT(subject, subject_id, field) DO UPDATE SET source = 'manual', at = excluded.at
                """, arguments: [editionId])
        }
    }

    /// Baixa em massa as capas faltantes (editions.extras.cover) pro cache —
    /// a view não depende de rede pra exibir. Re-rodável.
    @discardableResult
    public func prefetchCovers() async -> Int {
        // capa que falhou (404, branco do OL) espera como as outras buscas
        // (7→30→90 dias): imagem nao entra no arquivo de respostas, entao
        // antes cada capa morta era baixada de novo em toda rodada e a cada
        // "Tentar de novo" — gastando a cota do OpenLibrary
        let rows: [(Int64, URL)] = (try? await db.read { d in
            try Row.fetchAll(d, sql: """
                SELECT e.id, json_extract(e.extras,'$.cover') AS c FROM editions e
                WHERE c IS NOT NULL AND c != ''
                  AND \(LibraryDatabase.dueSQL(subject: "edition", id: "e.id", step: .cover))
                """).compactMap { r in URL(string: r["c"] as String).map { (r["id"] as Int64, $0) } }
        }) ?? []
        var fetched = 0
        var tried = Set<URL>()
        for (eid, url) in rows where url.scheme == "https" {
            if Task.isCancelled { break }
            guard tried.insert(url).inserted else { continue }
            if (try? await db.read({ try CoverStore.exists($0, url) })) == true {
                continue
            }
            // pelo RateGate: antes saía em rajada sem pausa — 287 capas do
            // covers.openlibrary.org (limite ~100/5 min por IP) de uma vez.
            // Host barrado recusa sem rede, o laço segue pros outros hosts
            let data: Data
            do { (data, _) = try await RateGate.shared.data(from: url) } catch is RateGate.Blocked {
                continue // host barrado: nao e falha da capa
            } catch is SourceDisabled {
                continue // fonte desligada em Ajustes: nao registra "nao achei"
            } catch {
                try? await db.write { try LibraryDatabase.noteMiss($0, subject: "edition", id: eid, step: .cover) }
                continue
            }
            // OL /b/isbn/ devolve JPEG em branco de 43B quando o ISBN
            // não tem capa — abaixo de ~500B não é capa de verdade
            guard data.count > 500 else {
                try? await db.write { try LibraryDatabase.noteMiss($0, subject: "edition", id: eid, step: .cover) }
                continue
            }
            do {
                try await db.write { try CoverStore.put($0, data, url) }
                fetched += 1
            } catch {
                // nao e imagem (pagina HTML de erro, lixo): espera como as
                // outras falhas, sem rebaixar a cada rodada
                Log.write("covers", "falha ao guardar \(url.host ?? "?"): \(error)")
                try? await db.write { try LibraryDatabase.noteMiss($0, subject: "edition", id: eid, step: .cover) }
            }
        }
        return fetched
    }

    /// Capa escolhida pelo usuário: bytes vão pro banco sob um pseudo-URL
    /// `custom://cover/<md5>` — exibe offline e o prefetch ignora (não é
    /// http). Bytes e selecao na MESMA transacao: tudo ou nada.
    public func setEditionCover(_ editionId: Int64, imageData: Data) throws {
        // valida ANTES de trocar: arquivo que nao decodifica (SVG, corrompido)
        // ou enorme virava a capa selecionada no lugar da boa
        guard CoverStore.isImageFully(imageData) else {
            throw CocoaError(.fileReadCorruptFile, userInfo: [NSLocalizedDescriptionKey:
                "A imagem escolhida não pôde ser lida (ou passa de 20 MB); a capa não foi trocada."])
        }
        let hash = Insecure.MD5.hash(data: imageData)
            .map { String(format: "%02x", $0) }.joined()
        let url = URL(string: "custom://cover/\(hash)")! // md5 hex = path sempre valido
        try db.write { d in
            try Self.setSource(d, "manual")
            try CoverStore.put(d, imageData, url)
            try d.execute(sql: """
                UPDATE editions SET extras =
                    json_set(COALESCE(extras,'{}'),'$.cover',?)
                WHERE id=?
                """, arguments: [url.absoluteString, editionId])
            // escolha do usuario sempre vira a versao selecionada
            try CoverStore.registerCover(d, editionId: editionId,
                                         source: "custom",
                                         url: url.absoluteString,
                                         selected: true)
        }
    }
}
