import Foundation
import GRDB

/// Livros comprados fora do Humble/Fanatical, soltos numa pasta (Casa do
/// Codigo, direto da editora, Kobo sem DRM): cada livro vira compra + item
/// + arquivos na loja que o usuario informa, como a Fanatical.
public enum FolderImport {
    public static let formats: Set<String> = ["pdf", "epub", "mobi", "azw3", "cbz"]
    /// Sugestoes da janela de importar (o usuario pode digitar outra).
    public static let storeSuggestions = ["Casa do Código", "Packt", "O'Reilly", "Manning",
                                          "No Starch", "Pragmatic", "Kobo"]

    /// "Casa do Código" → "casa do codigo": a mesma loja digitada com ou
    /// sem acento/maiuscula nao vira duas.
    public static func storeKey(_ name: String) -> String {
        name.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
            .lowercased()
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// Arquivos de livro da pasta (recursivo), agrupados pelo caminho sem
    /// extensao ("x.pdf" + "x.epub" = um livro). Pula ocultos, `.baixando` e
    /// as pastas de `skipping` abaixo da escolhida (a pasta de downloads do
    /// app: os arquivos dela ja sao dos livros da biblioteca).
    public static func scan(_ dir: URL, skipping: [String] = []) -> [[URL]] {
        let root = dir.resolvingSymlinksInPath().path
        let skip = Set(skipping.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path })
            .subtracting([root])
        guard let e = FileManager.default.enumerator(
            at: dir.resolvingSymlinksInPath(), includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        var groups: [String: [URL]] = [:]
        for case let url as URL in e {
            let v = try? url.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey])
            if v?.isDirectory == true {
                if url.lastPathComponent == DownloadSettings.staging
                    || skip.contains(url.resolvingSymlinksInPath().path) {
                    e.skipDescendants()
                }
                continue
            }
            guard v?.isRegularFile == true, formats.contains(url.pathExtension.lowercased()) else { continue }
            groups[url.deletingPathExtension().path, default: []].append(url)
        }
        return groups.keys.sorted().map { groups[$0]!.sorted { rank($0) < rank($1) } }
    }

    /// Ordem de leitura dos metadados: EPUB (OPF da editora) > MOBI > PDF.
    static func rank(_ u: URL) -> Int {
        ["epub": 0, "mobi": 1, "azw3": 1, "pdf": 2][u.pathExtension.lowercased()] ?? 3
    }

    /// Metadados do livro: o primeiro formato que trouxer cada campo;
    /// nome do arquivo so no fim (ultimo recurso).
    static func metadata(_ files: [URL]) -> LocalBookMeta {
        var m = LocalBookMeta()
        for f in files {
            guard let x = autoreleasepool(invoking: {
                LocalMetadata.read(path: f.path, format: f.pathExtension, filenameFallback: false)
            }) else { continue }
            m.title = m.title ?? x.title
            if m.authors.isEmpty { m.authors = x.authors }
            m.publisher = m.publisher ?? x.publisher
            m.language = m.language ?? x.language
            m.description = m.description ?? x.description
            if m.isbn == nil, x.isbn != nil { m.isbns = x.isbns; m.isbnChoice = x.isbnChoice }
        }
        return LocalMetadata.withFilename(m, files[0].path) ?? m
    }
}

extension LibraryDatabase {
    public struct FolderImportResult: Sendable, Equatable {
        /// livros novos (edicao criada), copias de edicao que ja existia
        /// (mesmo ISBN), livros ja na biblioteca, novos sem ISBN, arquivos gravados
        public var newBooks = 0, linkedCopies = 0, existing = 0, noISBN = 0, files = 0
    }

    /// Importa a pasta na loja `store`: uma compra e um item por livro
    /// (chave "folder:<loja>:<isbn ou titulo>"), um download por formato
    /// com local_path e md5. Arquivo que o app ja conhece (caminho ou md5
    /// de algum download) nao duplica: so preenche o vinculo que falta.
    /// Idempotente: rodar de novo encontra todos pelo caminho.
    @discardableResult
    public func importFolder(_ dir: URL, store: String, skipping: [String] = [],
                             progress: (@Sendable (Int, Int) -> Void)? = nil) async throws -> FolderImportResult {
        var r = FolderImportResult()
        let key = FolderImport.storeKey(store)
        guard !key.isEmpty else { return r }
        let groups = FolderImport.scan(dir, skipping: skipping)
        let (knownPaths, byMD5) = try await db.read { d -> (Set<String>, [String: [(Int64, String?)]]) in
            let paths = try Set(String.fetchAll(d, sql: "SELECT local_path FROM downloads WHERE local_path IS NOT NULL"))
            var md5s: [String: [(Int64, String?)]] = [:]
            for row in try Row.fetchAll(d, sql: """
                SELECT lower(h.md5) AS md5, dl.id, dl.local_path FROM download_md5s h
                JOIN downloads dl ON dl.id = h.download_id
                UNION SELECT lower(md5), id, local_path FROM downloads WHERE md5 IS NOT NULL
                """) {
                md5s[row["md5"], default: []].append((row["id"], row["local_path"]))
            }
            return (paths, md5s)
        }
        let storeId = try upsertStore(name: key)
        var touched = Set<Int64>(), seenItems = Set<Int64>()
        for (n, group) in groups.enumerated() {
            if Task.isCancelled { break }
            progress?(n, groups.count)
            // arquivo ja conhecido: pelo caminho, ou pelo md5 (vinculo quebrado
            // ou nunca baixado ganha este caminho, como no Vincular arquivos)
            var fresh: [(url: URL, md5: String?)] = []
            for f in group where !knownPaths.contains(f.path) {
                let md5 = Self.md5Hex(of: f)
                if let md5, let hits = byMD5[md5] {
                    for (id, cur) in hits where cur.map({ !FileManager.default.fileExists(atPath: $0) }) ?? true {
                        try await db.write { try $0.execute(sql: "UPDATE downloads SET local_path = ? WHERE id = ?",
                                                            arguments: [f.path, id]) }
                    }
                    continue
                }
                fresh.append((f, md5))
            }
            guard !fresh.isEmpty else { r.existing += 1; continue }
            let m = FolderImport.metadata(fresh.map(\.url))
            let isbn = m.isbn
            let title = m.title ?? fresh[0].url.deletingPathExtension().lastPathComponent
            let rk = "folder:\(key):\(isbn ?? Self.normalizeTitle(title))"
            let created = fresh.compactMap {
                try? $0.url.resourceValues(forKeys: [.creationDateKey]).creationDate
            }.min()
            // livro ja importado (outro nome de arquivo com o mesmo ISBN): so
            // ganha os arquivos — upsert trocaria o titulo pelo deste nome
            // o grupo ja tem arquivo importado (Learning Go.pdf sem ISBN, agora
            // chega o .epub com ISBN): os novos vao para o MESMO item — a
            // chave dos novos sozinhos (ISBN x titulo) criava outra compra
            let knownInGroup = group.map(\.path).filter(knownPaths.contains)
            let sibling: Int64? = knownInGroup.isEmpty ? nil : try await db.read { d in
                try Int64.fetchOne(d, sql: """
                    SELECT dl.item_id FROM downloads dl
                    JOIN items i ON i.id = dl.item_id JOIN purchases p ON p.id = i.purchase_id
                    WHERE p.store_id = ? AND dl.local_path IN (\(knownInGroup.map { _ in "?" }.joined(separator: ",")))
                    LIMIT 1
                    """, arguments: StatementArguments([storeId] as [any DatabaseValueConvertible])
                        + StatementArguments(knownInGroup))
            }
            let iid: Int64
            if let sibling {
                iid = sibling
            } else if let known = try await db.read({ d in
                try Int64.fetchOne(d, sql: """
                    SELECT i.id FROM items i JOIN purchases p ON p.id = i.purchase_id
                    WHERE p.store_id = ? AND i.machine_name = ?
                    """, arguments: [storeId, rk])
            }) {
                iid = known
            } else {
                let pid = try upsertPurchase(Purchase(
                    storeId: storeId, remoteKey: rk, title: title,
                    purchasedAt: created.map { String(ISO8601DateFormatter().string(from: $0).prefix(10)) }))
                iid = try upsertItem(Item(purchaseId: pid, remoteName: title, machineName: rk))
            }
            func editionOf() throws -> Int64? {
                try db.read { try Int64.fetchOne($0, sql: "SELECT edition_id FROM items WHERE id = ?", arguments: [iid]) }
            }
            // 2o arquivo do mesmo formato (mesmo ISBN em outra subpasta) vira
            // "pdf 2", como no Humble, em vez de sobrescrever o 1o
            var taken = Set(try await db.read { d in
                try String.fetchAll(d, sql: "SELECT format FROM downloads WHERE item_id = ?", arguments: [iid])
            })
            for (url, md5) in fresh {
                let base = url.pathExtension.lowercased()
                var fmt = base, i = 1
                while taken.contains(fmt) { i += 1; fmt = "\(base) \(i)" }
                taken.insert(fmt)
                let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).flatMap { $0 }.map(Int64.init)
                _ = try upsertDownload(Download(itemId: iid, format: fmt, sizeBytes: size,
                                                localPath: url.path, md5: md5))
                r.files += 1
            }
            // mesmo ISBN em outro nome de arquivo (desta rodada) caiu no mesmo
            // item: ja contado. Formato novo de livro de outra rodada: existente
            guard seenItems.insert(iid).inserted else { continue }
            if let eid = try editionOf() {
                touched.insert(eid)
                r.existing += 1
                continue
            }
            // mesmo ISBN de edicao que ja existe: outra copia do mesmo livro
            if let isbn, let eid = try editionIdByISBN(isbn13: isbn, isbn10: Self.isbn10Of13(isbn)) {
                try linkItem(iid, toEdition: eid)
                touched.insert(eid)
                r.linkedCopies += 1
                continue
            }
            var draft = EditionDraft()
            draft.title = title
            draft.authors = m.authors
            draft.publisher = m.publisher
            draft.language = m.language
            draft.description = m.description
            draft.isbn13 = isbn
            draft.source = "arquivo"
            try apply(draft, to: Item(id: iid, purchaseId: 0, remoteName: title, machineName: rk))
            if let eid = try editionOf() { touched.insert(eid) }
            r.newBooks += 1
            if isbn == nil { r.noISBN += 1 }
        }
        progress?(groups.count, groups.count)
        try rebuildFTS()
        // votos do arquivo e capa, como o Completar dados faz com os baixados
        if !touched.isEmpty { _ = try await enrichFromLocalFiles(editionIds: touched.sorted()) }
        Log.write("import", "pasta \(dir.path) → \(key): \(r.newBooks) novos, \(r.linkedCopies) cópias ligadas, "
                  + "\(r.existing) já existentes, \(r.noISBN) sem ISBN, \(r.files) arquivos")
        return r
    }
}
