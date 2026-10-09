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
            // NULL nunca casa com tamanho de arquivo — e Int64.fetchAll
            // quebrava a varredura inteira se um download viesse sem
            // size_bytes (payload do Humble permite)
            var sql = """
                SELECT DISTINCT size_bytes FROM downloads
                WHERE md5 IS NOT NULL AND size_bytes IS NOT NULL
                """
            if itemId != nil { sql += " AND item_id=?" }
            let args: StatementArguments = itemId.map { [$0] } ?? []
            return try Set(Int64.fetchAll(d, sql: sql, arguments: args))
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
                var sql = """
                    SELECT id, local_path FROM downloads WHERE md5=?
                    """
                if itemId != nil { sql += " AND item_id=?" }
                let args: StatementArguments = itemId == nil
                    ? [md5] : [md5, itemId!]
                let rows = try Row.fetchAll(d, sql: sql, arguments: args)
                var n = 0
                for r in rows {
                    let cur = r["local_path"] as String?
                    // vínculo que ainda existe no disco fica — mesmo
                    // md5 em 2 pastas nao pode ficar trocando de copia
                    if let cur, FileManager.default.fileExists(atPath: cur) {
                        continue
                    }
                    try d.execute(
                        sql: "UPDATE downloads SET local_path=? WHERE id=?",
                        arguments: [url.path, r["id"] as Int64])
                    n += 1
                }
                return n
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

/// Um formato oferecido no pedido e o estado local dele.
public struct DownloadFormatState: Sendable {
    public let format: String
    public let sizeBytes: Int64?
    /// caminho vinculado — nil = nunca baixado/vinculado
    public let localPath: String?
    /// arquivo existe em disco AGORA (vínculo pode estar quebrado)
    public let onDisk: Bool

    /// label curto do estado pra chip da UI
    public var state: String {
        if localPath == nil { return "falta" }
        return onDisk ? "ok" : "sumiu"
    }
}

/// Um item do pedido com o estado de cada formato — "tudo baixado?".
public struct DownloadCheckRow: Sendable, Identifiable {
    public let itemId: Int64
    public let title: String
    public let formats: [DownloadFormatState]
    public var id: Int64 { itemId }

    /// formatos sem arquivo em disco — inclui vínculo quebrado
    public var pending: [String] {
        formats.filter { $0.state != "ok" }.map(\.format)
    }
}

extension LibraryDatabase {
    /// Garante que o pedido `gamekey` (o key= do link /downloads?key=…)
    /// existe no banco — se não existir, busca só esse pedido na API e
    /// importa. Sem sync full: a conferencia de downloads e imediata.
    /// Retorna false quando nem a API acha o pedido (link velho/typo).
    @discardableResult
    public func ensureOrder(_ gamekey: String) async throws -> Bool {
        let exists = try await db.read { d in
            try Int64.fetchOne(d, sql:
                "SELECT id FROM purchases WHERE remote_key=?",
                arguments: [gamekey]) != nil
        }
        if exists { return true }
        guard let cookie = SessionStore.resolveCookie() else {
            throw SyncAuthError.noSession
        }
        do {
            guard let order = try await HumbleSync.fetchOrder(
                      cookie: cookie, key: gamekey) else { return false }
            _ = try importOrders([order], source: "humble-order-check")
        } catch let e as ImportError {
            // 401/403: sessao expirada — uma recaptura como no sync
            guard case .http(let code) = e, code == 401 || code == 403
            else { throw e }
            SessionStore.clear()
            guard let fresh = SafariCookies.humbleSession()
                    ?? Keychain.get(account: "humble_session")
            else { throw SyncAuthError.noSession }
            // segunda tentativa pode voltar 401 de novo (cookie fresco
            // mas sessao ja morta) — mapear senao vira "Falhou:" generico
            let order = try await { () async throws -> [String: Any]? in
                do {
                    return try await HumbleSync.fetchOrder(
                        cookie: fresh, key: gamekey)
                } catch ImportError.http(let c) where c == 401 || c == 403 {
                    throw SyncAuthError.noSession
                }
            }()
            guard let order else { return false } // 404: nao existe
            try? SessionStore.save(fresh)
            _ = try importOrders([order], source: "humble-order-check")
        }
        return try await db.read { d in
            try Int64.fetchOne(d, sql:
                "SELECT id FROM purchases WHERE remote_key=?",
                arguments: [gamekey]) != nil
        }
    }

    /// "Baixei tudo do bundle?" — cada formato do pedido vs. arquivo em
    /// disco. Vínculo cujo arquivo sumiu conta como pendente (label
    /// "sumiu" na UI) — um download apagado/movido nao e sucesso.
    public func downloadCheck(gamekey: String) async throws -> [DownloadCheckRow] {
        struct Row: FetchableRecord, Decodable {
            var itemId: Int64; var title: String; var format: String
            var sizeBytes: Int64?; var localPath: String?
        }
        let rows: [Row] = try await db.read { d in
            try Row.fetchAll(d, sql: """
                SELECT i.id AS itemId, i.remote_name AS title,
                       d.format, d.size_bytes AS sizeBytes,
                       d.local_path AS localPath
                FROM items i
                JOIN downloads d ON d.item_id = i.id
                JOIN purchases p ON p.id = i.purchase_id
                WHERE p.remote_key = ?
                ORDER BY i.remote_name, d.format
                """, arguments: [gamekey])
        }
        let fm = FileManager.default
        var byItem: [Int64: (title: String, fmts: [DownloadFormatState])] = [:]
        var order: [Int64] = []
        for r in rows {
            if byItem[r.itemId] == nil {
                byItem[r.itemId] = (r.title, []); order.append(r.itemId)
            }
            let onDisk = r.localPath.map { fm.fileExists(atPath: $0) } ?? false
            byItem[r.itemId]?.fmts.append(DownloadFormatState(
                format: r.format, sizeBytes: r.sizeBytes,
                localPath: r.localPath, onDisk: onDisk))
        }
        return order.map {
            DownloadCheckRow(itemId: $0,
                             title: byItem[$0]!.title,
                             formats: byItem[$0]!.fmts)
        }
    }
}

/// Pastas globais de busca de arquivos (máx. 3 — varredura recursiva por
/// md5 tem custo; acima disso o usuário perde mais tempo do que ganha).
/// Persistidas em UserDefaults como string array nativo.
public enum SearchFolders {
    public static let limit = 3
    private static let key = "searchFolders"

    public static var all: [String] {
        if let arr = UserDefaults.standard.stringArray(forKey: key) {
            return arr
        }
        // migra o formato antigo: string JSON '["a","b"]' na mesma chave
        guard let s = UserDefaults.standard.string(forKey: key),
              let data = s.data(using: .utf8),
              let arr = try? JSONDecoder().decode([String].self, from: data)
        else { return [] }
        UserDefaults.standard.set(arr, forKey: key)
        return arr
    }

    /// Migra a pasta única antiga ("localFolder") pra lista se houver.
    public static func seedLegacy(_ path: String) {
        guard all.isEmpty, !path.isEmpty else { return }
        UserDefaults.standard.set([path], forKey: key)
    }

    @discardableResult
    public static func add(_ path: String) -> Bool {
        var list = all
        guard !list.contains(path), list.count < limit else { return false }
        list.append(path)
        UserDefaults.standard.set(list, forKey: key)
        return true
    }

    public static func remove(_ path: String) {
        UserDefaults.standard.set(all.filter { $0 != path }, forKey: key)
    }
}

/// Estado de um arquivo vinculado. Separa "disco externo desconectado"
/// (o arquivo existe, so nao esta acessivel agora — nada a fazer alem de
/// plugar) de "arquivo sumiu" (movido/apagado — precisa re-vincular).
/// Antes os dois viravam o mesmo botao "Abrir" que falhava calado.
public enum LocalFileStatus: Equatable, Sendable {
    case present
    case volumeOffline(String)   // nome do volume em /Volumes
    case missing

    public static func of(_ path: String,
                          exists: (String) -> Bool = {
                              FileManager.default.fileExists(atPath: $0)
                          }) -> LocalFileStatus {
        if exists(path) { return .present }
        let parts = path.split(separator: "/", omittingEmptySubsequences: true)
        if parts.count >= 2, parts[0] == "Volumes" {
            let root = "/Volumes/\(parts[1])"
            if !exists(root) { return .volumeOffline(String(parts[1])) }
        }
        return .missing
    }
}
