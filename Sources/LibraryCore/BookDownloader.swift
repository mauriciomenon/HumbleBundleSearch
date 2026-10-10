import Foundation
import GRDB

/// Baixa os arquivos dos livros pra uma pasta (padrao ~/Downloads/LivrosComprados).
/// Cada arquivo passa primeiro pela pasta interna `.baixando/` (mesmo
/// volume do destino), tem o md5 conferido com o do Humble e so entao
/// ganha o nome final — arquivo pela metade ou corrompido nunca aparece
/// na pasta. O caminho fica em downloads.local_path: rodar de novo pula o
/// que ja esta em disco (retomavel), e o mesmo arquivo em dois bundles
/// (md5 igual) e baixado uma vez so.
public struct DownloadSettings: Codable, Sendable, Equatable {
    public var root: String
    public var formats: Set<String>

    public static let defaultRoot = FileManager.default
        .urls(for: .downloadsDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("LivrosComprados").path
    public static let bookFormats: Set<String> = ["pdf", "epub", "mobi"]
    /// Tudo que o Humble oferece fora livro: codigo, extras, instalador.
    public static let otherFormats: Set<String> = ["zip", "supplement", "download", "installer"]

    public init(root: String = defaultRoot, formats: Set<String> = bookFormats) {
        self.root = root; self.formats = formats
    }

    static let staging = ".baixando"
}

public struct PlannedFile: Sendable, Equatable {
    public var downloadId: Int64
    public var gamekey: String
    public var title: String
    public var format: String
    public var url: String?
    public var md5: String?
    public var sizeBytes: Int64?
    public var localPath: String?
}

public struct DownloadProgress: Sendable {
    public var done: Int
    public var total: Int
    public var bytesDone: Int64
    public var bytesTotal: Int64
    public var current: String
}

public struct DownloadReport: Sendable, Equatable {
    public var downloaded = 0
    /// Ja estava em disco (rodada anterior ou vinculo manual).
    public var alreadyHad = 0
    /// Mesmo arquivo (md5) de outro bundle — so vinculado, sem baixar.
    public var linked = 0
    public var bytes: Int64 = 0
    public var failures: [String] = []
    public var cancelled = false
}

public enum DownloadError: Error, LocalizedError, Equatable {
    case noSpace(needed: Int64, available: Int64)
    case noSession
    public var errorDescription: String? {
        switch self {
        case .noSpace(let n, let a):
            let f = { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }
            return "Espaço insuficiente: faltam \(f(n)), há \(f(a)) livres."
        case .noSession:
            return "Links do Humble expirados e nenhuma sessão do Humble disponível — entre no humblebundle.com no Safari ou cole o cookie em Ajustes."
        }
    }
}

public typealias FileFetch = @Sendable (URL) async throws -> (URL, URLResponse)
public typealias OrderRefresh = @Sendable (String) async throws -> Void

extension LibraryDatabase {
    /// Arquivos dos formatos pedidos, por bundle e titulo.
    public func downloadPlan(formats: Set<String>) throws -> [PlannedFile] {
        let fmts = formats.map { $0.lowercased() }
        guard !fmts.isEmpty else { return [] }
        return try db.read { d in
            try Row.fetchAll(d, sql: """
                SELECT dl.id, p.remote_key, dl.format, dl.url, dl.md5,
                       dl.size_bytes, dl.local_path,
                       COALESCE(NULLIF(TRIM(w.title),''), i.remote_name) AS title
                FROM downloads dl
                JOIN items i ON i.id = dl.item_id
                JOIN purchases p ON p.id = i.purchase_id
                LEFT JOIN editions e ON e.id = i.edition_id
                LEFT JOIN works w ON w.id = e.work_id
                WHERE lower(dl.format) IN (\(fmts.map { _ in "?" }.joined(separator: ",")))
                ORDER BY p.purchased_at, title, dl.format
                """, arguments: StatementArguments(fmts))
            .map {
                PlannedFile(downloadId: $0["id"], gamekey: $0["remote_key"],
                            title: $0["title"], format: $0["format"], url: $0["url"],
                            md5: $0["md5"], sizeBytes: $0["size_bytes"],
                            localPath: $0["local_path"])
            }
        }
    }

    /// Antes de baixar: arquivos no total, ja em disco, e bytes que faltam
    /// (sem contar de novo o mesmo arquivo em dois bundles).
    public func downloadSummary(formats: Set<String>) throws
        -> (files: Int, have: Int, bytesMissing: Int64) {
        let plan = try downloadPlan(formats: formats)
        let have = plan.filter { Self.onDisk($0.localPath) }
        let md5s = Set(have.compactMap { $0.md5?.lowercased() })
        let missing = plan.filter { !Self.onDisk($0.localPath) }
        return (plan.count, have.count, Self.uniqueBytes(missing, have: md5s))
    }

    func setLocalPath(_ downloadId: Int64, _ path: String?) throws {
        try db.write { d in
            try d.execute(sql: "UPDATE downloads SET local_path=? WHERE id=?",
                          arguments: [path, downloadId])
        }
    }

    func urlOf(_ downloadId: Int64) throws -> String? {
        try db.read { d in
            try String.fetchOne(d, sql: "SELECT url FROM downloads WHERE id=?",
                                arguments: [downloadId])
        }
    }

    /// Baixa o que falta. `fetch` e `refresh` injetaveis (testes); o padrao
    /// usa URLSession e rebusca o pedido no Humble quando o link expirou.
    public func downloadBooks(
        _ settings: DownloadSettings,
        fetch: FileFetch = { try await URLSession.shared.download(from: $0) },
        refresh: OrderRefresh? = nil,
        progress: (@Sendable (DownloadProgress) -> Void)? = nil
    ) async throws -> DownloadReport {
        let fm = FileManager.default
        let root = URL(fileURLWithPath: settings.root, isDirectory: true)
        let staging = root.appendingPathComponent(DownloadSettings.staging, isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        // .part de rodada interrompida (app fechado no meio) nao serve: o
        // download recomeca do zero e o md5 decide
        for name in try fm.contentsOfDirectory(atPath: staging.path) where name.hasSuffix(".part") {
            try fm.removeItem(at: staging.appendingPathComponent(name))
        }

        let plan = try downloadPlan(formats: settings.formats)
        let missing = plan.filter { !Self.onDisk($0.localPath) }
        // md5 → arquivo ja em disco (de qualquer formato/bundle)
        var byMD5: [String: String] = [:]
        for f in plan where Self.onDisk(f.localPath) {
            if let m = f.md5?.lowercased(), let p = f.localPath { byMD5[m] = p }
        }
        let needed = Self.uniqueBytes(missing, have: Set(byMD5.keys))
        let free = Self.freeSpace(at: root)
        // 500 MB de folga: encher o disco ate o ultimo byte trava o Mac
        if let free, needed + 500_000_000 > free {
            throw DownloadError.noSpace(needed: needed, available: free)
        }

        var r = DownloadReport()
        r.alreadyHad = plan.count - missing.count
        var refreshed = Set<String>()
        let refreshOrder = refresh ?? Self.humbleRefresh(self)
        var done = 0
        for f in missing {
            if Task.isCancelled { r.cancelled = true; break }
            progress?(DownloadProgress(done: done, total: missing.count,
                                       bytesDone: r.bytes, bytesTotal: needed,
                                       current: "\(f.title) (\(f.format.uppercased()))"))
            done += 1
            if let m = f.md5?.lowercased(), let path = byMD5[m] {
                try setLocalPath(f.downloadId, path)
                r.linked += 1
                continue
            }
            do {
                let path = try await downloadOne(f, root: root, staging: staging,
                                                 fetch: fetch, refreshed: &refreshed,
                                                 refresh: refreshOrder)
                try setLocalPath(f.downloadId, path.path)
                if let m = f.md5?.lowercased() { byMD5[m] = path.path }
                r.downloaded += 1
                r.bytes += f.sizeBytes ?? 0
            } catch is CancellationError {
                r.cancelled = true; break
            } catch let e as DownloadError {
                throw e // sem sessao: o resto falharia igual
            } catch {
                let msg = "\(f.title) (\(f.format)): \(error.localizedDescription)"
                r.failures.append(msg)
                Log.write("download", "falhou \(msg)")
            }
        }
        progress?(DownloadProgress(done: done, total: missing.count, bytesDone: r.bytes,
                                   bytesTotal: needed, current: ""))
        Log.write("download", "baixados \(r.downloaded), vinculados \(r.linked), "
                  + "ja havia \(r.alreadyHad), falhas \(r.failures.count)")
        return r
    }

    /// Um arquivo: link valido (rebusca o pedido se expirou ou 403/410),
    /// download pra `.baixando/`, md5 conferido, rename pro nome final.
    private func downloadOne(_ f: PlannedFile, root: URL, staging: URL,
                             fetch: FileFetch, refreshed: inout Set<String>,
                             refresh: OrderRefresh) async throws -> URL {
        let fm = FileManager.default
        var urlString = f.url
        if urlString == nil || Self.isExpired(urlString!), !refreshed.contains(f.gamekey) {
            try await refresh(f.gamekey)
            refreshed.insert(f.gamekey)
            urlString = try urlOf(f.downloadId)
        }
        guard let s = urlString, let url = URL(string: s) else {
            throw URLError(.badURL)
        }
        var (tmp, resp) = try await fetch(url)
        if let code = (resp as? HTTPURLResponse)?.statusCode, [403, 404, 410].contains(code),
           !refreshed.contains(f.gamekey) {
            // link vencido sem exp legivel: rebusca uma vez e tenta de novo
            try? fm.removeItem(at: tmp)
            try await refresh(f.gamekey)
            refreshed.insert(f.gamekey)
            guard let s2 = try urlOf(f.downloadId), let u2 = URL(string: s2) else {
                throw URLError(.badURL)
            }
            (tmp, resp) = try await fetch(u2)
        }
        if let code = (resp as? HTTPURLResponse)?.statusCode, !(200..<300).contains(code) {
            try? fm.removeItem(at: tmp)
            throw URLError(.badServerResponse,
                           userInfo: [NSLocalizedDescriptionKey: "HTTP \(code)"])
        }
        let part = staging.appendingPathComponent("\(f.downloadId).part")
        try? fm.removeItem(at: part)
        try fm.moveItem(at: tmp, to: part)
        if let want = f.md5?.lowercased(), LibraryDatabase.md5Hex(of: part) != want {
            try? fm.removeItem(at: part)
            throw URLError(.cannotDecodeContentData,
                           userInfo: [NSLocalizedDescriptionKey: "md5 não confere (arquivo corrompido)"])
        }
        let dest = Self.freeName(in: root, Self.fileName(for: f, url: url))
        try fm.moveItem(at: part, to: dest)
        // temporario do URLSession nasce 0600; arquivo de livro e 0644
        // como qualquer download (outro usuario/app de leitura abre)
        try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: dest.path)
        return dest
    }

    // MARK: - auxiliares

    static func onDisk(_ path: String?) -> Bool {
        path.map { FileManager.default.fileExists(atPath: $0) } ?? false
    }

    /// Bytes a baixar sem contar md5 repetido (mesmo arquivo em 2 bundles).
    static func uniqueBytes(_ files: [PlannedFile], have: Set<String>) -> Int64 {
        var seen = have
        var total: Int64 = 0
        for f in files {
            if let m = f.md5?.lowercased() {
                if seen.contains(m) { continue }
                seen.insert(m)
            }
            total += f.sizeBytes ?? 0
        }
        return total
    }

    static func freeSpace(at url: URL) -> Int64? {
        do {
            let v = try url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            return v.volumeAvailableCapacityForImportantUsage
        } catch {
            Log.write("download", "espaco livre ilegivel em \(url.path): \(error)")
            return nil
        }
    }

    /// Link do CDN do Humble: `t=st=…~exp=<epoch>~hmac=…`. Vence com
    /// 5 min de folga (um PDF grande pode levar minutos).
    static func isExpired(_ url: String, now: Date = Date()) -> Bool {
        guard let r = url.range(of: #"exp=(\d+)"#, options: .regularExpression),
              let exp = Double(url[r].dropFirst(4)) else { return false }
        return exp < now.timeIntervalSince1970 + 300
    }

    /// Nome do arquivo no Humble (ultimo pedaco do caminho do link), ou
    /// titulo + formato quando o link nao tem nome util.
    static func fileName(for f: PlannedFile, url: URL) -> String {
        let last = url.lastPathComponent.removingPercentEncoding ?? url.lastPathComponent
        let name = last.contains(".") ? last : "\(f.title).\(f.format.lowercased())"
        return sanitize(name)
    }

    /// Nome valido em qualquer volume: sem barra/dois-pontos/controle,
    /// sem ponto inicial (arquivo oculto), ate 200 caracteres.
    public static func sanitize(_ s: String) -> String {
        var t = s.replacingOccurrences(of: #"[/:\\\x00-\x1F]"#, with: "-",
                                       options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        while t.hasPrefix(".") { t.removeFirst() }
        if t.count > 200 {
            let ext = (t as NSString).pathExtension
            let base = String((t as NSString).deletingPathExtension.prefix(190))
            t = ext.isEmpty ? base : "\(base).\(ext)"
        }
        return t.isEmpty ? "sem nome" : t
    }

    /// `nome.ext`, ou `nome (2).ext`… se ja existe.
    static func freeName(in dir: URL, _ name: String) -> URL {
        let fm = FileManager.default
        var url = dir.appendingPathComponent(name)
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        var n = 2
        while fm.fileExists(atPath: url.path) {
            url = dir.appendingPathComponent(ext.isEmpty ? "\(base) (\(n))" : "\(base) (\(n)).\(ext)")
            n += 1
        }
        return url
    }

    /// Rebusca o pedido no Humble (links novos) e grava pelo pipeline normal.
    static func humbleRefresh(_ lib: LibraryDatabase) -> OrderRefresh {
        { [weak lib] key in
            guard let lib else { return }
            guard let cookie = SessionStore.resolveCookie() else { throw DownloadError.noSession }
            do {
                if let o = try await HumbleSync.fetchOrder(cookie: cookie, key: key) {
                    try await lib.importOrders([o], source: "download-refresh")
                }
            } catch ImportError.http(let code) where code == 401 || code == 403 {
                throw DownloadError.noSession
            }
        }
    }
}
