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
    /// So estes livros (ids de items); nil = todos. Opcional: preferencia
    /// gravada antes deste campo continua decodificando.
    public var onlyItems: Set<Int64>?

    public static let defaultRoot = FileManager.default
        .urls(for: .downloadsDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("LivrosComprados").path
    public static let bookFormats: Set<String> = ["pdf", "epub", "mobi"]
    /// Tudo que o Humble oferece fora livro: codigo, extras, instalador.
    public static let otherFormats: Set<String> = ["zip", "supplement", "download", "installer"]

    /// Tamanho maximo por formato, em MB (nil/ausente = sem limite). Opcional
    /// pra preferencia antiga continuar decodificando.
    public var maxMB: [String: Int]?
    /// So uma loja ("humble", "fanatical"…); nil = todas. Opcional: preferencia
    /// antiga continua decodificando.
    public var store: String?

    public init(root: String = defaultRoot, formats: Set<String> = bookFormats,
                onlyItems: Set<Int64>? = nil, maxMB: [String: Int]? = nil) {
        self.root = root; self.formats = formats; self.onlyItems = onlyItems; self.maxMB = maxMB
    }

    /// Programas nunca sao baixados, marque o formato que for: o Humble
    /// poe jogo/instalador ao lado dos livros (BeamNG: 43 GB de .zip/.exe).
    public static let blockedExtensions: Set<String> = [
        "exe", "msi", "dmg", "pkg", "mpkg", "app", "apk", "deb", "rpm", "appimage",
        "sh", "bat", "cmd", "com", "scr", "jar", "run", "bin",
    ]

    /// Por que este arquivo fica de fora (nil = baixa).
    public func skipReason(_ f: PlannedFile) -> String? {
        let name = f.url.flatMap { URL(string: $0)?.lastPathComponent } ?? ""
        let ext = (name as NSString).pathExtension.lowercased()
        if Self.blockedExtensions.contains(ext) { return "programa (.\(ext)) não é baixado" }
        if let mb = maxMB?[f.format.lowercased().split(separator: " ").first.map(String.init) ?? f.format.lowercased()], mb > 0, let size = f.sizeBytes,
           size > Int64(mb) * 1_000_000 {
            let s = ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
            return "\(s), acima do limite de \(mb) MB para \(f.format.uppercased())"
        }
        return nil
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
    /// Fora por filtro (programa, acima do limite do formato) — nao e falha.
    public var skipped: [String] = []

    public init() {}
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
            return "Links do Humble expirados e nenhuma sessão do Humble disponível — entre na sua conta em Ajustes → Contas."
        }
    }
}

public typealias FileFetch = @Sendable (URL) async throws -> (URL, URLResponse)
public typealias OrderRefresh = @Sendable (String) async throws -> Void

extension LibraryDatabase {
    /// Arquivos dos formatos pedidos, por bundle e titulo.
    public func downloadPlan(formats: Set<String>, items: Set<Int64>? = nil,
                             store: String? = nil) throws -> [PlannedFile] {
        let fmts = formats.map { $0.lowercased() }
        guard !fmts.isEmpty, items?.isEmpty != true else { return [] }
        var args = (fmts + fmts).map { $0 as DatabaseValueConvertible } // base e exato
        var onlyItems = ""
        if let items {
            onlyItems = "AND i.id IN (\(items.map { _ in "?" }.joined(separator: ",")))"
            args += items.map { $0 as DatabaseValueConvertible }
        }
        if let store, !store.isEmpty {
            onlyItems += " AND p.store_id IN (SELECT id FROM stores WHERE name = ?)"
            args.append(store)
        }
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
                -- formato base: "pdf 2" (2o arquivo do mesmo formato no
                -- produto) e pdf — sem isso ficava fora de todo download
                WHERE ((CASE WHEN instr(dl.format, ' ') > 0
                             THEN lower(substr(dl.format, 1, instr(dl.format, ' ') - 1))
                             ELSE lower(dl.format) END)
                       IN (\(fmts.map { _ in "?" }.joined(separator: ",")))
                       -- formato exato ("pdf 2" do botao Baixar da ficha)
                       OR lower(dl.format) IN (\(fmts.map { _ in "?" }.joined(separator: ","))))
                \(onlyItems)
                ORDER BY p.purchased_at, title, dl.format
                """, arguments: StatementArguments(args))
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
    /// Plano com os filtros da janela: programas e arquivos acima do limite
    /// do formato saem, com o motivo ("titulo (FMT): motivo"). Arquivo ja
    /// no disco fica no plano (conta como "ja na pasta").
    public func downloadPlan(_ s: DownloadSettings) throws -> (files: [PlannedFile], skipped: [String]) {
        var files: [PlannedFile] = [], skipped: [String] = []
        for f in try downloadPlan(formats: s.formats, items: s.onlyItems, store: s.store) {
            if !Self.onDisk(f.localPath), let why = s.skipReason(f) {
                skipped.append("\(f.title) (\(f.format.uppercased())): \(why)")
            } else {
                files.append(f)
            }
        }
        return (files, skipped)
    }

    public func downloadSummary(_ s: DownloadSettings) throws
        -> (files: Int, have: Int, bytesMissing: Int64, skipped: [String]) {
        let (plan, skipped) = try downloadPlan(s)
        let have = plan.filter { Self.onDisk($0.localPath) }
        let md5s = Set(have.compactMap { $0.md5?.lowercased() })
        let missing = plan.filter { !Self.onDisk($0.localPath) }
        return (plan.count, have.count, Self.uniqueBytes(missing, have: md5s), skipped)
    }

    public func downloadSummary(formats: Set<String>, items: Set<Int64>? = nil) throws
        -> (files: Int, have: Int, bytesMissing: Int64) {
        let plan = try downloadPlan(formats: formats, items: items)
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

    /// Arquivo recem-chegado: caminho + nome com que chegou (o original,
    /// que a organizacao preserva pra "manter nome" e {original}).
    /// Onde o arquivo deste download esta AGORA (pode ter sido organizado
    /// ou vinculado de novo enquanto o download rodava).
    func currentLocalPath(_ downloadId: Int64) throws -> String? {
        try db.read { try String.fetchOne($0, sql: "SELECT local_path FROM downloads WHERE id=?",
                                          arguments: [downloadId]) }
    }

    func setDownloaded(_ downloadId: Int64, _ path: String) throws {
        let name = URL(fileURLWithPath: path).lastPathComponent
        try db.write { d in
            try d.execute(sql: "UPDATE downloads SET local_path=?, original_name=? WHERE id=?",
                          arguments: [path, name, downloadId])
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
        // redirecionamento so para https publico (o CDN podia mandar para a
        // rede local ou http, e o esquema so era conferido na 1a URL)
        fetch: @escaping FileFetch = {
            try await URLSession.shared.download(for: URLRequest(url: $0), delegate: RateGate.PublicRedirects.shared)
        },
        refresh: OrderRefresh? = nil,
        sign: (@Sendable (String, String) async throws -> URL)? = nil,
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

        let (plan, skipped) = try downloadPlan(settings)
        let missing = plan.filter { !Self.onDisk($0.localPath) }
        // md5 → arquivo ja em disco (de qualquer formato/bundle)
        // guarda QUEM tem o arquivo (id do download), nao o caminho: o caminho
        // e lido na hora de vincular — organizar/vincular durante o download
        // muda o local_path e o caminho guardado no inicio ficava velho
        var byMD5: [String: Int64] = [:]
        for f in plan where Self.onDisk(f.localPath) {
            if let m = f.md5?.lowercased() { byMD5[m] = f.downloadId }
        }
        let needed = Self.uniqueBytes(missing, have: Set(byMD5.keys))
        let free = Self.freeSpace(at: root)
        // 500 MB de folga: encher o disco ate o ultimo byte trava o Mac
        if let free, needed + 500_000_000 > free {
            throw DownloadError.noSpace(needed: needed, available: free)
        }

        var r = DownloadReport()
        r.skipped = skipped
        if !skipped.isEmpty { Log.write("download", "\(skipped.count) fora pelos filtros (programas/limite de tamanho)") }
        r.alreadyHad = plan.count - missing.count
        let refreshOrder = refresh ?? Self.humbleRefresh(self)

        // um download por md5: as outras copias (mesmo arquivo em outro
        // bundle/formato repetido) so vinculam no fim
        var primaries: [PlannedFile] = []
        var copies: [PlannedFile] = []
        var seen = Set(byMD5.keys)
        for f in missing {
            if let m = f.md5?.lowercased() {
                if seen.contains(m) { copies.append(f); continue }
                seen.insert(m)
            }
            primaries.append(f)
        }

        var done = 0
        let total = missing.count
        func tick(_ current: String) {
            progress?(DownloadProgress(done: done, total: total, bytesDone: r.bytes,
                                       bytesTotal: needed, current: current))
        }

        // links vencidos renovados ANTES, uma vez por pedido (os downloads
        // em paralelo nao disputam o refresh do mesmo pedido)
        var refreshed = Set<String>()
        var queue = primaries
        // renovacao que falha (sem sessao, pedido de CSV, HTTP 500) vale so
        // pro pedido: os arquivos dele caem em "sem link"/"recusado" e os
        // outros pedidos seguem (antes um erro parava o download inteiro)
        var noSession = false
        for key in Set(queue.filter { $0.url.map { Self.isExpired($0) } ?? true }.map(\.gamekey))
        where !key.hasPrefix(Fanatical.linkPrefix) {
            if Task.isCancelled || noSession { break }
            tick("Renovando links do pedido…")
            refreshed.insert(key)
            noSession = await Self.renew(key, with: refreshOrder)
        }
        if noSession { r.failures.append(DownloadError.noSession.errorDescription ?? "sem sessão") }
        queue = try queue.map { f in var f = f; f.url = try urlOf(f.downloadId); return f }

        // ate 2 rodadas: a 2a so com os que voltaram 403/410 e cujo pedido
        // ainda nao tinha sido renovado
        for round in 0..<2 where !queue.isEmpty && !r.cancelled {
            var retry: [PlannedFile] = []
            try await withThrowingTaskGroup(of: (PlannedFile, FetchOutcome).self) { group in
                var it = queue.makeIterator()
                func launch() {
                    guard !Task.isCancelled, let f = it.next() else { return }
                    group.addTask {
                        // link assinado da Fanatical vale minutos: pedido na
                        // hora de baixar ESTE arquivo, nao da fila toda no
                        // inicio (os ultimos venciam antes da vez — codex 14/10)
                        let f = await Self.resolveStoreLinks([f], sign: sign).first ?? f
                        return (f, await Self.fetchVerified(f, staging: staging, fetch: fetch))
                    }
                }
                for _ in 0..<Self.parallelDownloads { launch() }
                while let (f, outcome) = try await group.next() {
                    switch outcome {
                    case .ok(let part):
                        // nome final escolhido aqui, um por vez (o ator
                        // serializa): dois downloads nunca pegam o mesmo nome
                        let dest = Self.freeName(in: root, Self.fileName(for: f, url: part.url))
                        var moved = false
                        do {
                            try FileManager.default.moveItem(at: part.file, to: dest)
                            moved = true
                            try FileManager.default.setAttributes([.posixPermissions: 0o644],
                                                                  ofItemAtPath: dest.path)
                            try setDownloaded(f.downloadId, dest.path)
                            if let s = part.serverMD5 {
                                try rememberServerMD5(f.downloadId, s.md5, size: s.size)
                            }
                            if let m = f.md5?.lowercased() { byMD5[m] = f.downloadId }
                            r.downloaded += 1
                            r.bytes += f.sizeBytes ?? 0
                        } catch {
                            // um erro (ex.: banco ocupado) nao derruba os outros
                            // downloads, e arquivo que o banco nao conhece nao
                            // fica na pasta (a proxima rodada criaria "x (2)")
                            // so apaga `dest` se foi este download que o pôs
                            // la (move que falhou: o arquivo ali e de outro)
                            if moved { try? FileManager.default.removeItem(at: dest) }
                            try? FileManager.default.removeItem(at: part.file)
                            let msg = "\(f.title) (\(f.format)): \(error.localizedDescription)"
                            r.failures.append(msg)
                            Log.write("download", "falhou ao guardar \(msg)")
                        }
                        done += 1
                    case .expired where round == 0 && !refreshed.contains(f.gamekey):
                        retry.append(f)
                    case .expired:
                        // Fanatical nao "renova pedido": o link foi assinado de
                        // novo pra esta tentativa (revisao 4)
                        let why = f.gamekey.hasPrefix(Fanatical.linkPrefix)
                            ? "link recusado mesmo assinado de novo" : "link recusado mesmo renovado"
                        r.failures.append("\(f.title) (\(f.format)): \(why)")
                        done += 1
                    case .cancelled:
                        r.cancelled = true
                    case .failed(let why):
                        let msg = "\(f.title) (\(f.format)): \(why)"
                        r.failures.append(msg)
                        Log.write("download", "falhou \(msg)")
                        done += 1
                    }
                    progress?(DownloadProgress(done: done, total: total, bytesDone: r.bytes,
                                               bytesTotal: needed,
                                               current: "\(f.title) (\(f.format.uppercased()))"))
                    if Task.isCancelled { r.cancelled = true; group.cancelAll() } else { launch() }
                }
            }
            // Fanatical: o link e pedido de novo em resolveStoreLinks; nao ha
            // "renovar pedido" do Humble para ela
            for key in Set(retry.map(\.gamekey)) where !r.cancelled && !noSession
                && !key.hasPrefix(Fanatical.linkPrefix) {
                refreshed.insert(key)
                if await Self.renew(key, with: refreshOrder) {
                    noSession = true
                    r.failures.append(DownloadError.noSession.errorDescription ?? "sem sessão")
                }
            }
            queue = try retry.map { f in var f = f; f.url = try urlOf(f.downloadId); return f }
        }

        // copias: vinculam ao arquivo ja baixado do mesmo md5
        for f in copies {
            if let m = f.md5?.lowercased(), let owner = byMD5[m],
               let path = try currentLocalPath(owner), Self.onDisk(path) {
                try setDownloaded(f.downloadId, path)
                r.linked += 1
            } else if !r.cancelled {
                r.failures.append("\(f.title) (\(f.format)): o arquivo igual de outro bundle falhou")
            }
            done += 1
        }
        if Task.isCancelled { r.cancelled = true }
        tick("")
        Log.write("download", "baixados \(r.downloaded), vinculados \(r.linked), "
                  + "ja havia \(r.alreadyHad), falhas \(r.failures.count)"
                  + (r.cancelled ? " (parado)" : ""))
        return r
    }

    /// Um por arquivo em disco: caminho, md5 do Humble, link.
    func linkedWithMD5() throws -> [(Int64, String, String?)] {
        try db.read { d in
            try Row.fetchAll(d, sql: """
                SELECT id, local_path, url FROM downloads
                WHERE local_path IS NOT NULL AND md5 IS NOT NULL GROUP BY local_path
                """).map { ($0["id"], $0["local_path"], $0["url"]) }
        }
    }

    /// md5 real do arquivo, provado pelo ETag — fica ao lado do do Humble,
    /// neste download e nas copias (mesmo md5 do Humble em outro bundle).
    func rememberServerMD5(_ downloadId: Int64, _ md5: String, size: Int64) throws {
        try db.write { try $0.execute(sql: """
            INSERT OR IGNORE INTO download_md5s(download_id, md5, source, size_bytes)
            SELECT c.id, ?, 'servidor', ? FROM downloads d JOIN downloads c ON c.md5 = d.md5
            WHERE d.id = ?
            """, arguments: [md5.lowercased(), size, downloadId]) }
    }

    /// Todos os md5 ja vistos deste download (Humble + servidor).
    func knownMD5s(_ downloadId: Int64) throws -> Set<String> {
        try db.read { Set(try String.fetchAll($0, sql: "SELECT md5 FROM download_md5s WHERE download_id=?",
                                              arguments: [downloadId])) }
    }

    func unlinkPath(_ path: String) throws {
        try db.write { try $0.execute(sql: "UPDATE downloads SET local_path=NULL WHERE local_path=?",
                                      arguments: [path]) }
    }

    /// Reconfere os arquivos em disco cujo md5 difere do Humble: fica so o
    /// que reproduz o ETag do servidor; o resto vai pra `<raiz>/.nao-verificados/`
    /// e volta pra fila (local_path NULL). Sem ETag (rede/link vencido) so
    /// conta — com `strict`, tambem vai pra quarentena (nao provado = fora;
    /// o proximo download renova o link e confere). `etagOf` injetavel
    /// (testes); padrao: HEAD no link.
    public func quarantineUnverified(
        root: String,
        strict: Bool = false,
        etagOf: @escaping @Sendable (URL) async -> String? = { url in
            var req = URLRequest(url: url); req.httpMethod = "HEAD"
            let resp = try? await URLSession.shared.data(for: req, delegate: RateGate.PublicRedirects.shared).1 as? HTTPURLResponse
            return resp?.statusCode == 200 ? resp?.value(forHTTPHeaderField: "ETag") : nil
        }
    ) async throws -> (verified: Int, quarantined: [String], unchecked: [String]) {
        let quarantine = URL(fileURLWithPath: root).appendingPathComponent(".nao-verificados")
        var verified = 0, quarantined: [String] = [], unchecked: [String] = []
        for (id, path, link) in try linkedWithMD5() {
            let file = URL(fileURLWithPath: path)
            // md5 ja conhecido (do Humble ou ja provado pelo servidor): ok
            guard Self.onDisk(path), let got = Self.md5Hex(of: file),
                  !(try knownMD5s(id)).contains(got) else { continue }
            var etag: String?
            // ETag so prova algo vindo do CDN da Humble (link de CSV para um
            // servidor qualquer provaria o proprio arquivo)
            if let link, let url = URL(string: link),
               let h = url.host?.lowercased(), h == "humble.com" || h.hasSuffix(".humble.com") {
                etag = await etagOf(url)
            }
            if etag == nil, !strict { unchecked.append(path); continue }
            if let etag, Self.etagMatches(etag, file: file) {
                let size = (try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? Int64
                try rememberServerMD5(id, got, size: size ?? 0)
                verified += 1; continue
            }
            try FileManager.default.createDirectory(at: quarantine, withIntermediateDirectories: true)
            let dest = Self.freeName(in: quarantine, file.lastPathComponent)
            try FileManager.default.moveItem(at: file, to: dest)
            try unlinkPath(path)
            quarantined.append(path)
            Log.write("download", "nao verificado, movido pra quarentena: \(path) (ETag \(etag ?? "indisponível"))")
        }
        return (verified, quarantined, unchecked)
    }

    /// Renova um pedido; erro vale so pra ele. `true` = sem sessao do
    /// Humble (nao adianta tentar os outros pedidos).
    static func renew(_ key: String, with refresh: OrderRefresh) async -> Bool {
        do { try await refresh(key); return false }
        catch DownloadError.noSession { return true }
        catch {
            Log.write("download", "nao renovou o pedido \(Redact.gamekey(key)): \(error.localizedDescription)")
            return false
        }
    }

    /// Downloads simultaneos. ponytail: fixo; o CDN do Humble aguenta 3
    /// sem 429, configuravel se alguem precisar menos.
    static let parallelDownloads = 3

    enum FetchOutcome: Sendable {
        /// serverMD5: md5 real do arquivo quando difere do Humble (provado pelo ETag)
        case ok((file: URL, url: URL, serverMD5: (md5: String, size: Int64)?))
        /// 403/404/410: link vencido sem `exp` legivel — renova e tenta de novo
        case expired
        case cancelled
        case failed(String)
    }

    /// Fora do ator (roda em paralelo): baixa pra `.baixando/<id>.part` e
    /// confere o md5. Nao escolhe nome final nem toca no banco.
    static func fetchVerified(_ f: PlannedFile, staging: URL,
                              fetch: FileFetch) async -> FetchOutcome {
        let fm = FileManager.default
        guard let s = f.url, let url = URL(string: s) else { return .failed("sem link") }
        // so https: um CSV com url=file:///… copiaria arquivo local pra
        // pasta de livros como se fosse download
        guard url.scheme?.lowercased() == "https" else { return .failed("link não é https") }
        // nem rede local/proprio Mac (link de CSV): mesmo filtro das buscas
        guard RateGate.isPublicHTTPS(url) else { return .failed("link aponta para a rede local") }
        var fetched: (URL, URLResponse)?
        // conexao caiu/tempo esgotado no meio da fila: tenta de novo (3x)
        // em vez de deixar o livro de fora ate a proxima rodada
        for attempt in 1...3 where fetched == nil {
            do { fetched = try await fetch(url) }
            catch is CancellationError { return .cancelled }
            catch let e as URLError where e.code == .cancelled { return .cancelled }
            catch let e as URLError where attempt < 3 && [.networkConnectionLost, .timedOut,
                                                          .notConnectedToInternet].contains(e.code) {
                try? await Task.sleep(for: .seconds(2 * attempt))
            }
            catch { return .failed(error.localizedDescription) }
        }
        guard let fetched else { return .failed("sem resposta") }
        let (tmp, resp) = fetched
        guard let code = (resp as? HTTPURLResponse)?.statusCode else {
            try? fm.removeItem(at: tmp)
            return .failed("resposta sem HTTP")
        }
        if [403, 404, 410].contains(code) { try? fm.removeItem(at: tmp); return .expired }
        guard (200..<300).contains(code) else {
            try? fm.removeItem(at: tmp)
            return .failed("HTTP \(code)")
        }
        let part = staging.appendingPathComponent("\(f.downloadId).part")
        do {
            if fm.fileExists(atPath: part.path) { try fm.removeItem(at: part) }
            try fm.moveItem(at: tmp, to: part)
        } catch {
            try? fm.removeItem(at: tmp)
            return .failed(error.localizedDescription)
        }
        var serverMD5: (md5: String, size: Int64)?
        if let want = f.md5?.lowercased() {
            let got = LibraryDatabase.md5Hex(of: part)
            // editora atualizou o arquivo e o Humble ainda informa o md5
            // antigo: o ETag do CDN (md5 do objeto, sem "-N" de multipart)
            // e o md5 do arquivo servido — bater com ele = baixou inteiro
            let etag = (resp as? HTTPURLResponse)?.value(forHTTPHeaderField: "ETag")
            if got != want {
                let size = ((try? fm.attributesOfItem(atPath: part.path))?[.size] as? NSNumber)?.int64Value ?? 0
                // ETag so prova algo vindo do CDN da loja: um servidor
                // qualquer (link trocado por CSV) manda o ETag do proprio
                // arquivo e o md5 dele virava "conhecido bom"
                let host = url.host?.lowercased() ?? ""
                let storeCDN = host == "humble.com" || host.hasSuffix(".humble.com")
                    || f.gamekey.hasPrefix(Fanatical.linkPrefix)
                guard storeCDN, let got, let etag, LibraryDatabase.etagMatches(etag, file: part) else {
                    try? fm.removeItem(at: part)
                    return .failed("md5 não confere: veio \(got ?? "?") (\(size) bytes), "
                                   + "Humble diz \(want) (\(f.sizeBytes ?? 0) bytes), servidor diz \(etag ?? "nada")")
                }
                Log.write("download", "\(f.title) (\(f.format)): md5 do Humble desatualizado, "
                          + "conferido pelo ETag do servidor \(etag) (\(size) bytes)")
                serverMD5 = (got, size)
            }
        } else {
            // sem md5 do Humble: ao menos o tamanho e "nao e pagina HTML"
            // (CDN devolve 200 com pagina de erro/login; sem isso entrava
            // como livro baixado e nunca mais era tentado)
            let size = ((try? fm.attributesOfItem(atPath: part.path))?[.size] as? NSNumber)?.int64Value
            if let want = f.sizeBytes, want > 0, size != want {
                try? fm.removeItem(at: part)
                return .failed("tamanho não confere (\(size ?? 0) de \(want) bytes)")
            }
            if resp.mimeType == "text/html" {
                try? fm.removeItem(at: part)
                return .failed("o servidor devolveu uma página, não o arquivo")
            }
        }
        return .ok((part, url, serverMD5))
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
        var last = url.lastPathComponent.removingPercentEncoding ?? url.lastPathComponent
        // Fanatical: "cbd8…6685e.Hands-On Data….pdf" — md5 na frente do nome
        last = last.replacingOccurrences(of: #"^[0-9a-f]{32}\."#, with: "", options: .regularExpression)
        // so extensao PERMITIDA chega a pasta de livros (lista de bloqueio
        // sempre esquece uma: .webloc, .py...). Conferida no nome JA limpo:
        // o sanitize apara/corta e "x.command " passava antes da checagem
        let fromURL = sanitize(last)
        if Self.allowedExts.contains((fromURL as NSString).pathExtension.lowercased()) { return fromURL }
        // formato vem do servidor tambem: "pdf 2" → pdf; fora da lista → .bin
        let fmt = f.format.lowercased().split(separator: " ").first.map(String.init) ?? ""
        return sanitize("\(f.title).\(Self.allowedExts.contains(fmt) ? fmt : "bin")")
    }

    /// Extensoes que um download pode ter na pasta de livros.
    static let allowedExts: Set<String> = [
        "pdf", "epub", "mobi", "azw", "azw3", "prc", "cbz", "cbr", "djvu", "txt",
        "zip", "rar", "7z", "mp3", "m4a", "m4b", "flac", "ogg", "wav", "mp4", "m4v", "mkv",
        "jpg", "jpeg", "png", "bin"]

    /// Nome valido em qualquer volume: sem barra/dois-pontos/controle,
    /// sem ponto inicial (arquivo oculto), ate 200 caracteres.
    public static func sanitize(_ s: String) -> String {
        var t = s.replacingOccurrences(of: #"[/:\\\x00-\x1F]"#, with: "-",
                                       options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        while t.hasPrefix(".") { t.removeFirst() }
        // limite do APFS e 255 BYTES (UTF-8), nao caracteres: 200 letras
        // acentuadas/CJK passavam e o move falhava (ENAMETOOLONG) toda vez.
        // Extensao "longa" (titulo com "." no meio) nao e extensao.
        if t.utf8.count > 240 {
            var ext = (t as NSString).pathExtension
            var base = ext.count <= 10 ? (t as NSString).deletingPathExtension : t
            if ext.count > 10 { ext = "" }
            let room = 240 - (ext.isEmpty ? 0 : ext.utf8.count + 1)
            while base.utf8.count > room { base.removeLast() }
            t = ext.isEmpty ? base : "\(base).\(ext)"
        }
        return t.isEmpty ? "sem nome" : t
    }

    /// `nome.ext`, ou `nome2.ext`, `nome3.ext`… se ja existe (numero colado
    /// no fim do nome, antes da extensao).
    static func freeName(in dir: URL, _ name: String) -> URL {
        let fm = FileManager.default
        var url = dir.appendingPathComponent(name)
        var n = 2
        while fm.fileExists(atPath: url.path) {
            url = dir.appendingPathComponent(numbered(name, n))
            n += 1
        }
        return url
    }

    /// "livro.pdf", 2 → "livro2.pdf"; sem extensao → "livro2".
    static func numbered(_ name: String, _ n: Int) -> String {
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        return ext.isEmpty ? "\(base)\(n)" : "\(base)\(n).\(ext)"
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
