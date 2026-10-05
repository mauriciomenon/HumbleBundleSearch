import Foundation
import CryptoKit
import GRDB

extension LibraryDatabase {
    /// Percorre a pasta recursivamente e vincula arquivos locais a downloads:
    /// casa por tamanho primeiro (barato), confirma por md5 (Humble fornece),
    /// grava local_path. Re-rodável; não sobrescreve vínculos existentes.
    @discardableResult
    public func linkLocalFiles(in directory: URL) async throws -> Int {
        let fm = FileManager.default
        guard let e = fm.enumerator(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }
        var matched = 0
        // NSEnumerator não itera em contexto async — coleta antes
        for case let url as URL in e.allObjects {
            let v = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard v?.isRegularFile == true, let size = v?.fileSize, size > 0
            else { continue }
            // só hasheia se algum download tem esse tamanho exato
            let hasCandidate = try await db.read { d in
                try Bool.fetchOne(d, sql: """
                    SELECT EXISTS(SELECT 1 FROM downloads
                                  WHERE size_bytes=? AND md5 IS NOT NULL)
                    """, arguments: [Int64(size)]) ?? false
            }
            guard hasCandidate, let md5 = Self.md5Hex(of: url) else { continue }
            matched += try await db.write { d in
                try d.execute(sql: """
                    UPDATE downloads SET local_path=?
                    WHERE md5=? AND local_path IS NULL
                    """, arguments: [url.path, md5])
                return Int(d.changesCount)
            }
        }
        return matched
    }

    /// md5 em streaming (chunks de 1 MB) — CryptoKit Insecure.MD5 basta
    /// porque o uso aqui é fingerprint de arquivo, não segurança.
    static func md5Hex(of url: URL) -> String? {
        guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        var md5 = Insecure.MD5()
        while autoreleasepool(invoking: {
            let chunk = h.readData(ofLength: 1 << 20)
            if !chunk.isEmpty { md5.update(data: chunk) }
            return !chunk.isEmpty
        }) {}
        return md5.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
