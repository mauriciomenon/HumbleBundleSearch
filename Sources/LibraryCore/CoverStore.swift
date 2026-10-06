import Foundation
import CryptoKit
import GRDB

/// Cache em disco de capas — ~/Library/Caches/HumbleBundleSearch/covers.
/// Nome do arquivo = md5 da URL (estável entre execuções).
/// Capas `custom://` (escolhidas pelo usuário) vão pra Application Support:
/// não são regeneráveis e Caches pode ser purgado pelo macOS.
public enum CoverStore {
    public static var dir: URL {
        let url = FileManager.default.urls(for: .cachesDirectory,
                                           in: .userDomainMask)[0]
            .appendingPathComponent("HumbleBundleSearch/covers", isDirectory: true)
        try? FileManager.default.createDirectory(at: url,
                                                 withIntermediateDirectories: true)
        return url
    }

    static var customDir: URL {
        let url = FileManager.default.urls(for: .applicationSupportDirectory,
                                           in: .userDomainMask)[0]
            .appendingPathComponent("HumbleBundleSearch/covers", isDirectory: true)
        try? FileManager.default.createDirectory(at: url,
                                                 withIntermediateDirectories: true)
        return url
    }

    public static func file(for url: URL) -> URL {
        let name = Insecure.MD5.hash(data: Data(url.absoluteString.utf8))
            .map { String(format: "%02x", $0) }.joined()
        return (url.scheme == "custom" ? customDir : dir)
            .appendingPathComponent(name)
    }

    public static func cached(_ url: URL) -> Data? {
        if url.scheme == "custom" { return try? Data(contentsOf: file(for: url)) }
        guard let d = try? Data(contentsOf: file(for: url)),
              d.count > 500 else { return nil } // placeholder em branco do OL
        return d
    }

    public static func isCached(_ url: URL) -> Bool {
        guard let a = try? FileManager.default
                .attributesOfItem(atPath: file(for: url).path),
              let size = a[.size] as? Int else { return false }
        return url.scheme == "custom" || size > 500
    }

    public static func store(_ data: Data, for url: URL) throws {
        try data.write(to: file(for: url))
    }
}

extension LibraryDatabase {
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
        for url in urls where url.scheme?.hasPrefix("http") == true
            && !CoverStore.isCached(url) {
            if Task.isCancelled { break }
            guard let (data, resp) = try? await URLSession.shared.data(from: url),
                  (resp as? HTTPURLResponse)?.statusCode == 200,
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
        }
    }
}
