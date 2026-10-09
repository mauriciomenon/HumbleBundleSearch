import Foundation
import CryptoKit
import GRDB

/// Capas em disco — ~/Library/Application Support/HumbleBundleSearch/covers.
/// Nome do arquivo = md5 da URL (estável entre execuções).
/// ANTES ficava em ~/Library/Caches — o macOS purga Caches quando falta
/// espaço e ~700 capas iam embora: re-download, quota de API e trabalho
/// perdido. Application Support sobrevive a update e ate a remocao do app.
/// Na primeira execucao migra os arquivos do diretorio antigo.
public enum CoverStore {
    public static var dir: URL {
        let url = FileManager.default.urls(for: .applicationSupportDirectory,
                                           in: .userDomainMask)[0]
            .appendingPathComponent("HumbleBundleSearch/covers", isDirectory: true)
        try? FileManager.default.createDirectory(at: url,
                                                 withIntermediateDirectories: true)
        migrateFromCaches(to: url)
        return url
    }

    /// Diretorio antigo (purgavel). Mantido so pra migração.
    private static var legacyDir: URL {
        FileManager.default.urls(for: .cachesDirectory,
                                 in: .userDomainMask)[0]
            .appendingPathComponent("HumbleBundleSearch/covers", isDirectory: true)
    }

    /// Move as capas do Caches pro Application Support uma vez (marcador
    /// evita re-varrer a cada acesso). Best-effort: arquivo que falhar e
    /// re-baixado pelo prefetch.
    private static func migrateFromCaches(to dir: URL) {
        let marker = dir.appendingPathComponent(".migrated")
        let fm = FileManager.default
        guard !fm.fileExists(atPath: marker.path),
              fm.fileExists(atPath: legacyDir.path),
              let files = try? fm.contentsOfDirectory(atPath: legacyDir.path)
        else { return }
        for f in files where !f.hasPrefix(".") {
            try? fm.moveItem(at: legacyDir.appendingPathComponent(f),
                             to: dir.appendingPathComponent(f))
        }
        fm.createFile(atPath: marker.path, contents: nil)
        Log.write("covers", "migradas do Caches: \(files.count) arquivo(s)")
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
        default:
            // icones do payload Humble vem do imgix da loja
            guard let h = url.host else { return "publisher" }
            return h.contains("humble") || h.contains("imgix")
                ? "humble" : "publisher"
        }
    }

    public static func file(for url: URL) -> URL {
        let name = Insecure.MD5.hash(data: Data(url.absoluteString.utf8))
            .map { String(format: "%02x", $0) }.joined()
        return dir.appendingPathComponent(name)
    }

    public static func cached(_ url: URL) -> Data? {
        if url.scheme == "custom" || url.scheme == "book" {
            return try? Data(contentsOf: file(for: url))
        }
        guard let d = try? Data(contentsOf: file(for: url)),
              d.count > 500 else { return nil } // placeholder em branco do OL
        return d
    }

    public static func isCached(_ url: URL) -> Bool {
        guard let a = try? FileManager.default
                .attributesOfItem(atPath: file(for: url).path),
              let size = a[.size] as? Int else { return false }
        return url.scheme == "custom" || url.scheme == "book" || size > 500
    }

    public static func store(_ data: Data, for url: URL) throws {
        try data.write(to: file(for: url))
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
        }.compactMap { r in
            guard let id = r["id"] as Int64?,
                  let url = r["url"] as String?,
                  let u = URL(string: url) else { return nil }
            return EditionCover(id: id, source: r["source"] as String,
                                url: url,
                                selected: r["selected"] as Bool,
                                cached: CoverStore.isCached(u))
        }
    }

    /// Escolhe uma das versoes registradas (seletor) — mesma regra de
    /// addCoverCandidate(select:) mas sem inserir URL nova.
    public func selectEditionCover(_ editionId: Int64, url: String) throws {
        _ = try addCoverCandidate(editionId, url: url, select: true)
    }

    /// Baixa em massa as capas faltantes (editions.extras.cover) pro cache —
    /// a view não depende de rede pra exibir. Re-rodável.
    @discardableResult
    public func prefetchCovers() async -> Int {
        let urls: [URL] = (try? await db.read { d in
            try Row.fetchAll(d, sql: """
                SELECT DISTINCT json_extract(extras,'$.cover') AS c
                FROM editions WHERE c IS NOT NULL AND c != ''
                """).compactMap { URL(string: $0["c"] as String) }
        }) ?? []
        var fetched = 0
        for url in urls where url.scheme == "https"
            && !CoverStore.isCached(url) {
            if Task.isCancelled { break }
            // pelo RateGate: antes saía em rajada sem pausa — 287 capas do
            // covers.openlibrary.org (limite ~100/5 min por IP) de uma vez.
            // Host barrado recusa sem rede, o laço segue pros outros hosts
            guard let (data, _) = try? await RateGate.shared.data(from: url),
                  // OL /b/isbn/ devolve JPEG em branco de 43B quando o ISBN
                  // não tem capa — abaixo de ~500B não é capa de verdade
                  data.count > 500 else { continue }
            try? CoverStore.store(data, for: url)
            fetched += 1
        }
        return fetched
    }

    /// Capa escolhida pelo usuário: bytes vão pro Application Support sob um
    /// pseudo-URL `custom://cover/<md5>` — exibe offline e o prefetch ignora
    /// (não é http). Se a escrita falhar, o banco não é tocado.
    public func setEditionCover(_ editionId: Int64, imageData: Data) throws {
        let hash = Insecure.MD5.hash(data: imageData)
            .map { String(format: "%02x", $0) }.joined()
        let url = URL(string: "custom://cover/\(hash)")! // md5 hex = path sempre valido
        try CoverStore.store(imageData, for: url)
        try db.write { d in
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
