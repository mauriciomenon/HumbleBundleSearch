import Foundation
import CryptoKit
import GRDB

/// Cache em disco de capas — ~/Library/Caches/HumbleBundleSearch/covers.
/// Nome do arquivo = md5 da URL (estável entre execuções).
public enum CoverStore {
    public static var dir: URL {
        let url = FileManager.default.urls(for: .cachesDirectory,
                                           in: .userDomainMask)[0]
            .appendingPathComponent("HumbleBundleSearch/covers", isDirectory: true)
        try? FileManager.default.createDirectory(at: url,
                                                 withIntermediateDirectories: true)
        return url
    }

    public static func file(for url: URL) -> URL {
        let name = Insecure.MD5.hash(data: Data(url.absoluteString.utf8))
            .map { String(format: "%02x", $0) }.joined()
        return dir.appendingPathComponent(name)
    }

    public static func cached(_ url: URL) -> Data? {
        try? Data(contentsOf: file(for: url))
    }

    public static func isCached(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: file(for: url).path)
    }

    public static func store(_ data: Data, for url: URL) {
        try? data.write(to: file(for: url))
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
        for url in urls where !CoverStore.isCached(url) {
            guard let (data, resp) = try? await URLSession.shared.data(from: url),
                  (resp as? HTTPURLResponse)?.statusCode == 200,
                  !data.isEmpty else { continue }
            CoverStore.store(data, for: url)
            fetched += 1
        }
        return fetched
    }
}
