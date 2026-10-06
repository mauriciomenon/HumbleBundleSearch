import Foundation
import CryptoKit
import GRDB

extension LibraryDatabase {
    /// Percorre a pasta recursivamente e vincula arquivos locais a downloads:
    /// casa por tamanho primeiro (barato), confirma por md5 (Humble fornece),
    /// grava local_path. Re-rodável; um match por md5 repara também vínculo
    /// de arquivo movido (local_path apontando pra lugar errado).
    /// `onlyItem` restringe aos downloads de um livro (opção do menu "…" do
    /// card Arquivos) — a varredura global passa `nil` e cobre tudo.
    @discardableResult
    public func linkLocalFiles(in directory: URL,
                               onlyItem itemId: Int64? = nil) async throws -> Int {
        let fm = FileManager.default
        guard let e = fm.enumerator(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }
        var matched = 0
        // tamanhos candidatos carregados UMA vez — uma query por arquivo
        // varrido custava O(n) reads numa pasta grande
        let sizes = try await db.read { d in
            try Set(Int64.fetchAll(d, sql: """
                SELECT DISTINCT size_bytes FROM downloads
                WHERE md5 IS NOT NULL
                \(itemId == nil ? "" : "AND item_id=\(itemId!)")
                """))
        }
        // NSEnumerator não itera em contexto async — coleta antes
        for case let url as URL in e.allObjects {
            if Task.isCancelled { break }
            let v = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard v?.isRegularFile == true, let size = v?.fileSize, size > 0,
                  sizes.contains(Int64(size))
            else { continue }
            // só hasheia se algum download (do item, se escopado) tem esse tamanho
            guard let md5 = Self.md5Hex(of: url) else { continue }
            matched += try await db.write { d in
                // md5 casa → repara vínculo de arquivo movido também
                // (local_path IS NOT ? pega NULL e caminho diferente)
                try d.execute(sql: """
                    UPDATE downloads SET local_path=?
                    WHERE md5=? AND local_path IS NOT ?
                    \(itemId == nil ? "" : "AND item_id=\(itemId!)")
                    """, arguments: [url.path, md5, url.path])
                return Int(d.changesCount)
            }
        }
        Log.write("files", "vincular \(directory.path): \(matched) arquivos")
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

/// Pastas globais de busca de arquivos (máx. 3 — varredura recursiva por
/// md5 tem custo; acima disso o usuário perde mais tempo do que ganha).
/// Persistidas em UserDefaults como JSON de paths.
public enum SearchFolders {
    public static let limit = 3
    private static let key = "searchFolders"

    public static var all: [String] {
        guard let data = UserDefaults.standard.string(forKey: key)?
            .data(using: .utf8),
              let arr = try? JSONDecoder().decode([String].self, from: data)
        else { return [] }
        return arr
    }

    /// Migra a pasta única antiga ("localFolder") pra lista se houver.
    public static func seedLegacy(_ path: String) {
        guard all.isEmpty, !path.isEmpty else { return }
        save([path])
    }

    @discardableResult
    public static func add(_ path: String) -> Bool {
        var list = all
        guard !list.contains(path), list.count < limit else { return false }
        list.append(path); save(list); return true
    }

    public static func remove(_ path: String) {
        save(all.filter { $0 != path })
    }

    private static func save(_ list: [String]) {
        let data = (try? JSONEncoder().encode(list)) ?? Data()
        UserDefaults.standard.set(String(data: data, encoding: .utf8),
                                  forKey: key)
    }
}
