import Foundation
import GRDB

/// Organiza a pasta de livros baixados: nome por um padrao com os
/// metadados e, opcionalmente, uma pasta por editora — com editoras que
/// mantem o nome original. So mexe em arquivo DENTRO da pasta de livros
/// (vinculo manual de outro lugar fica onde o usuario pos). Toda
/// movimentacao fica em file_moves: "desfazer" devolve cada arquivo.
public struct OrganizeOptions: Codable, Sendable, Equatable {
    /// Tokens: {titulo} {autor} {autores} {editora} {ano} {isbn}
    /// {formato} {bundle} {original}. A extensao vem sempre do arquivo.
    public var pattern: String
    public var byPublisher: Bool
    /// Editoras (nome canonico) cujos arquivos mantem o nome original.
    public var keepName: Set<String>

    public static let defaultPattern = "{titulo} - {autor} ({ano})"
    public static let tokens = ["{titulo}", "{autor}", "{autores}", "{editora}", "{ano}",
                                "{isbn}", "{formato}", "{bundle}", "{original}"]

    public init(pattern: String = defaultPattern, byPublisher: Bool = true,
                keepName: Set<String> = []) {
        self.pattern = pattern; self.byPublisher = byPublisher; self.keepName = keepName
    }
}

public struct FileMove: Sendable, Equatable {
    public var from: String
    public var to: String
    /// Linhas de downloads que apontam pro arquivo (copias em 2 bundles).
    public var downloadIds: [Int64]
    /// Por que o arquivo NAO foi renomeado (metadado ausente ou pouco
    /// confiavel, ou editora marcada pra manter) — nil = renomeado pelo
    /// padrao. Arquivo com motivo fica com o nome original.
    public var kept: String? = nil
}

/// Metadados de um arquivo em disco — entrada pura do calculo do nome.
struct OrganizeSource: Sendable {
    var path: String
    var downloadIds: [Int64]
    var title: String
    var authors: [String]
    var publisher: String?
    var year: String?
    var isbn: String?
    var format: String
    var bundle: String
    /// Nome com que o arquivo chegou (downloads.original_name).
    var originalName: String? = nil
    /// Nome do item na Humble — confere o titulo achado pelo enriquecimento.
    var remoteName: String = ""
    var hasEdition = true
    var skeleton = false
}

public enum BookOrganizer {
    static let noPublisher = "Sem editora"

    /// Pasta da editora: nome canonico ("O'Reilly Media, Inc." e
    /// "O'Reilly" caem na mesma pasta).
    static func publisherFolder(_ p: String?) -> String {
        guard let p, !p.trimmingCharacters(in: .whitespaces).isEmpty else { return noPublisher }
        return LibraryDatabase.sanitize(canonicalPublisher(p))
    }

    /// Motivo pra NAO renomear (nil = pode). Renomear com metadado errado
    /// espalha o erro pela pasta toda — so com edicao confirmada por ISBN,
    /// titulo batendo com o da Humble e todo campo do padrao preenchido.
    static func renameBlock(_ s: OrganizeSource, pattern: String) -> String? {
        if !s.hasEdition { return "sem metadados" }
        if s.skeleton { return "só o título da Humble (nenhuma fonte identificou)" }
        if (s.isbn ?? "").isEmpty { return "confiança baixa: casado só pelo título, sem ISBN" }
        if !s.remoteName.isEmpty,
           !LibraryDatabase.titleMatches(s.remoteName, s.title),
           !LibraryDatabase.omitsSubtitle(s.remoteName, s.title) {
            return "confiança baixa: título \"\(s.title)\" difere do da Humble"
        }
        let missing: [(String, Bool)] = [
            ("{titulo}", s.title.trimmingCharacters(in: .whitespaces).isEmpty),
            ("{autor}", s.authors.isEmpty), ("{autores}", s.authors.isEmpty),
            ("{editora}", (s.publisher ?? "").isEmpty), ("{ano}", (s.year ?? "").isEmpty),
            ("{isbn}", (s.isbn ?? "").isEmpty),
        ]
        let absent = missing.filter { pattern.contains($0.0) && $0.1 }.map(\.0)
        return absent.isEmpty ? nil : "falta " + absent.joined(separator: ", ")
    }

    /// Nome final (sem diretorio) pelo padrao; token sem valor some e a
    /// pontuacao orfa ("()", " - " no fim) vai junto.
    static func name(for s: OrganizeSource, pattern: String) -> String {
        let url = URL(fileURLWithPath: s.path)
        let ext = url.pathExtension
        let original = ((s.originalName ?? url.lastPathComponent) as NSString)
            .deletingPathExtension
        let values: [String: String] = [
            "{titulo}": s.title,
            "{autor}": s.authors.first ?? "",
            "{autores}": s.authors.joined(separator: ", "),
            "{editora}": s.publisher.map(canonicalPublisher) ?? "",
            "{ano}": s.year ?? "",
            "{isbn}": s.isbn ?? "",
            "{formato}": s.format.uppercased(),
            "{bundle}": s.bundle,
            "{original}": original,
        ]
        var t = pattern
        for (k, v) in values { t = t.replacingOccurrences(of: k, with: v) }
        // pontuacao que sobrou de token vazio
        for (re, with) in [(#"\(\s*\)"#, ""), (#"\[\s*\]"#, ""), (#"\s{2,}"#, " "),
                           (#"^[\s\-–_.,]+"#, ""), (#"[\s\-–_,]+$"#, "")] {
            t = t.replacingOccurrences(of: re, with: with, options: .regularExpression)
        }
        // "/" do usuario nao vira subpasta escondida — pasta so por editora
        let base = LibraryDatabase.sanitize(t.isEmpty ? original : t)
        return ext.isEmpty ? base : "\(base).\(ext)"
    }

    /// Nome editado a mao na previa: mesma pasta de destino, nome
    /// higienizado e a extensao do arquivo preservada (digitar sem ".pdf"
    /// nao muda o tipo do arquivo).
    public static func renamed(_ m: FileMove, to name: String) -> FileMove {
        let to = URL(fileURLWithPath: m.to)
        let ext = to.pathExtension
        var base = name.trimmingCharacters(in: .whitespaces)
        if !ext.isEmpty, base.lowercased().hasSuffix("." + ext.lowercased()) {
            base = String(base.dropLast(ext.count + 1))
        }
        let clean = LibraryDatabase.sanitize(base.isEmpty ? to.deletingPathExtension().lastPathComponent : base)
        var out = m
        out.to = to.deletingLastPathComponent()
            .appendingPathComponent(ext.isEmpty ? clean : "\(clean).\(ext)").path
        return out
    }

    /// Problemas que impedem aplicar o plano (vazio = pode aplicar):
    /// dois arquivos pro mesmo destino, destino ja ocupado por arquivo que
    /// fica, ou fora da pasta de livros.
    public static func validate(_ plan: [FileMove], root: String) -> [String] {
        let moves = plan.filter { $0.from != $0.to }
        let fm = FileManager.default
        let prefix = URL(fileURLWithPath: root).standardizedFileURL.path + "/"
        let leaving = Set(moves.map(\.from))
        var seen: [String: Int] = [:]
        for m in moves { seen[m.to.lowercased(), default: 0] += 1 }
        var problems: [String] = []
        for m in moves {
            let name = URL(fileURLWithPath: m.to).lastPathComponent
            if !URL(fileURLWithPath: m.to).standardizedFileURL.path.hasPrefix(prefix) {
                problems.append("\(name): fora da pasta de livros")
            } else if seen[m.to.lowercased(), default: 0] > 1 {
                problems.append("\(name): dois arquivos com o mesmo nome")
            } else if m.to != m.from, fm.fileExists(atPath: m.to), !leaving.contains(m.to) {
                problems.append("\(name): já existe um arquivo com esse nome")
            }
        }
        return Array(Set(problems)).sorted()
    }

    /// Plano de movimentacoes. Nada e tocado; `apply` executa.
    static func plan(_ sources: [OrganizeSource], root: URL,
                     options: OrganizeOptions) -> [FileMove] {
        let fm = FileManager.default
        func target(_ s: OrganizeSource) -> (dir: URL, file: String, block: String?) {
            let folder = options.byPublisher ? publisherFolder(s.publisher) : nil
            let byChoice = options.keepName.contains(folder ?? "")
                || options.keepName.contains(canonicalPublisher(s.publisher ?? ""))
            let block = byChoice ? "editora marcada para manter o nome"
                                 : renameBlock(s, pattern: options.pattern)
            // mantido = o nome com que chegou (nao o atual, que pode ja ter
            // sido renomeado numa organizacao anterior)
            let file = block != nil
                ? LibraryDatabase.sanitize(s.originalName ?? URL(fileURLWithPath: s.path).lastPathComponent)
                : name(for: s, pattern: options.pattern)
            let dir = folder.map { root.appendingPathComponent($0, isDirectory: true) } ?? root
            return (dir, file, block)
        }
        // quem ja esta no lugar certo FICA: reserva o nome antes de tudo e
        // nao conta como "saindo" — senao outro arquivo (que vem antes na
        // ordem) pegava esse nome e o plano conflitava com ele mesmo
        let staying = Set(sources.filter { s in
            let t = target(s); return t.dir.appendingPathComponent(t.file).path == s.path }.map(\.path))
        var taken = Set(staying.map { $0.lowercased() }) // minusculo: APFS nao diferencia caixa
        let leaving = Set(sources.map(\.path)).subtracting(staying)
        var moves: [FileMove] = []
        for s in sources.sorted(by: { $0.path < $1.path }) {
            let (dir, file, block) = target(s)
            var dest = dir.appendingPathComponent(file)
            if dest.path == s.path {
                // fica onde esta, mas o motivo aparece na previa
                if let block { moves.append(FileMove(from: s.path, to: s.path,
                                                     downloadIds: s.downloadIds, kept: block)) }
                continue
            }
            let base = (file as NSString).deletingPathExtension
            let ext = (file as NSString).pathExtension
            var n = 2
            // ocupado: por outro destino do plano, ou por arquivo que fica
            while taken.contains(dest.path.lowercased())
                    || (fm.fileExists(atPath: dest.path) && !leaving.contains(dest.path)) {
                let alt = ext.isEmpty ? "\(base) (\(n))" : "\(base) (\(n)).\(ext)"
                dest = dir.appendingPathComponent(alt)
                n += 1
            }
            taken.insert(dest.path.lowercased())
            if dest.path != s.path {
                moves.append(FileMove(from: s.path, to: dest.path,
                                       downloadIds: s.downloadIds, kept: block))
            }
        }
        return moves
    }
}

extension LibraryDatabase {
    /// Arquivos dentro de `root` (fora da pasta interna) com metadados.
    func organizeSources(root: URL) throws -> [OrganizeSource] {
        let prefix = root.standardizedFileURL.path + "/"
        let staging = prefix + DownloadSettings.staging + "/"
        let rows = try db.read { d in
            try Row.fetchAll(d, sql: """
                SELECT dl.id, dl.local_path, dl.format, dl.original_name,
                       i.remote_name, e.id AS edition_id,
                       COALESCE(json_extract(e.extras,'$.skeleton'),0) AS skeleton,
                       COALESCE(NULLIF(TRIM(w.title),''), i.remote_name) AS title,
                       (SELECT GROUP_CONCAT(a.name, char(31)) FROM work_authors wa
                          JOIN authors a ON a.id = wa.author_id
                          WHERE wa.work_id = w.id ORDER BY wa.position) AS authors,
                       COALESCE(NULLIF(TRIM(e.publisher),''),
                                json_extract(i.extras,'$.payee')) AS publisher,
                       substr(e.pub_date,1,4) AS year,
                       COALESCE(NULLIF(e.isbn13,''), NULLIF(e.isbn10,'')) AS isbn, p.title AS bundle
                FROM downloads dl
                JOIN items i ON i.id = dl.item_id
                JOIN purchases p ON p.id = i.purchase_id
                LEFT JOIN editions e ON e.id = i.edition_id
                LEFT JOIN works w ON w.id = e.work_id
                WHERE dl.local_path IS NOT NULL
                ORDER BY dl.id
                """)
        }
        // um arquivo em disco pode servir duas linhas (copias) — junta
        var byPath: [String: OrganizeSource] = [:]
        var order: [String] = []
        for r in rows {
            let path = URL(fileURLWithPath: r["local_path"] as String).standardizedFileURL.path
            guard path.hasPrefix(prefix), !path.hasPrefix(staging),
                  FileManager.default.fileExists(atPath: path) else { continue }
            if byPath[path] != nil { byPath[path]!.downloadIds.append(r["id"]); continue }
            order.append(path)
            byPath[path] = OrganizeSource(
                path: path, downloadIds: [r["id"]], title: r["title"],
                authors: (r["authors"] as String?)?.split(separator: "\u{1F}").map(String.init) ?? [],
                publisher: r["publisher"], year: r["year"], isbn: r["isbn"],
                format: r["format"], bundle: r["bundle"],
                originalName: r["original_name"], remoteName: r["remote_name"],
                hasEdition: (r["edition_id"] as Int64?) != nil,
                skeleton: (r["skeleton"] as Int?) == 1)
        }
        return order.compactMap { byPath[$0] }
    }

    /// Editoras (pasta canonica) com arquivos na pasta — pra escolher
    /// quais mantem o nome original.
    public func organizePublishers(root: String) throws -> [(name: String, files: Int)] {
        var count: [String: Int] = [:]
        for s in try organizeSources(root: URL(fileURLWithPath: root)) {
            count[BookOrganizer.publisherFolder(s.publisher), default: 0] += 1
        }
        return count.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
            .map { ($0.key, $0.value) }
    }

    public func organizePlan(root: String, options: OrganizeOptions) throws -> [FileMove] {
        let r = URL(fileURLWithPath: root, isDirectory: true)
        return BookOrganizer.plan(try organizeSources(root: r), root: r, options: options)
    }

    /// Executa o plano: move, atualiza local_path e registra o lote. Um
    /// arquivo que falha nao derruba os outros; os ja movidos ficam
    /// registrados (desfazer devolve). Retorna (lote, falhas).
    public func applyOrganize(_ plan: [FileMove]) throws -> (batch: Int64, failures: [String]) {
        let moves = plan.filter { $0.from != $0.to }
        let fm = FileManager.default
        let batch = try db.read { d in
            try Int64.fetchOne(d, sql: "SELECT COALESCE(MAX(batch),0)+1 FROM file_moves") ?? 1
        }
        // origem e destino podem se cruzar (A→B enquanto B→C): move tudo
        // primeiro pra nomes temporarios na propria pasta, depois pro final
        var staged: [(FileMove, URL)] = []
        var failures: [String] = []
        for m in moves {
            let from = URL(fileURLWithPath: m.from)
            let tmp = from.deletingLastPathComponent()
                .appendingPathComponent(".org-\(UUID().uuidString)")
            // banco aponta pro nome temporario ANTES de mover (como o
            // desfazer): app fechado/queda entre as fases deixava o livro num
            // nome oculto que o banco nao conhecia — sumia e era baixado de novo
            do {
                try db.write { try Self.pointDownloads($0, m.downloadIds, to: tmp.path) }
            } catch {
                failures.append("\(from.lastPathComponent): \(error.localizedDescription)")
                continue
            }
            do {
                try fm.moveItem(at: from, to: tmp)
                staged.append((m, tmp))
            } catch {
                do { try db.write { try Self.pointDownloads($0, m.downloadIds, to: m.from) } } catch let e {
                    Log.write("organize", "caminho nao revertido (\(m.from)): \(e)")
                }
                failures.append("\(from.lastPathComponent): \(error.localizedDescription)")
            }
        }
        // fase 2, por arquivo: banco PRIMEIRO (local_path + registro do
        // lote), depois o disco; se o disco falhar, o registro e desfeito.
        // Nenhum erro (nem SQLITE_BUSY com o enriquecimento gravando) aborta
        // o laco — os arquivos seguintes nao ficam presos no nome oculto.
        for (m, tmp) in staged {
            let to = URL(fileURLWithPath: m.to)
            let moveId: Int64
            do {
                try fm.createDirectory(at: to.deletingLastPathComponent(),
                                       withIntermediateDirectories: true)
                moveId = try db.write { d in
                    try Self.pointDownloads(d, m.downloadIds, to: m.to)
                    try d.execute(sql: """
                        INSERT INTO file_moves(batch, from_path, to_path, moved_at)
                        VALUES(?,?,?,datetime('now'))
                        """, arguments: [batch, m.from, m.to])
                    return d.lastInsertedRowID
                }
            } catch {
                failures.append(putBack(tmp, m, because: error))
                continue
            }
            do {
                try fm.moveItem(at: tmp, to: to)
            } catch {
                do {
                    try db.write { d in
                        try Self.pointDownloads(d, m.downloadIds, to: m.from)
                        try d.execute(sql: "DELETE FROM file_moves WHERE id=?", arguments: [moveId])
                    }
                } catch let dbErr {
                    Log.write("organize", "registro do lote nao desfeito (\(m.to)): \(dbErr)")
                }
                failures.append(putBack(tmp, m, because: error))
            }
        }
        removeEmptyDirs(under: moves.map { URL(fileURLWithPath: $0.from).deletingLastPathComponent() })
        Log.write("organize", "lote \(batch): \(staged.count - failures.count) movidos, \(failures.count) falhas")
        return (batch, failures)
    }

    private static func pointDownloads(_ d: Database, _ ids: [Int64], to path: String) throws {
        for id in ids {
            try d.execute(sql: "UPDATE downloads SET local_path=? WHERE id=?", arguments: [path, id])
        }
    }

    /// Arquivo no nome temporario volta para a origem. Se nem isso der, o
    /// banco passa a apontar para o nome oculto (o livro nao "some") e a
    /// mensagem diz onde ele esta.
    private func putBack(_ tmp: URL, _ m: FileMove, because error: Error) -> String {
        let name = URL(fileURLWithPath: m.to).lastPathComponent
        do {
            try FileManager.default.moveItem(at: tmp, to: URL(fileURLWithPath: m.from))
            // a fase 1 deixou o banco no nome temporario
            do { try db.write { try Self.pointDownloads($0, m.downloadIds, to: m.from) } } catch let e {
                Log.write("organize", "local_path nao voltou pra origem (\(m.from)): \(e)")
            }
            return "\(name): \(error.localizedDescription)"
        } catch let back {
            do { try db.write { try Self.pointDownloads($0, m.downloadIds, to: tmp.path) } } catch {
                Log.write("organize", "local_path do arquivo preso nao gravado: \(error)")
            }
            let msg = "\(name): \(error.localizedDescription); não voltou ao lugar "
                + "(\(back.localizedDescription)) — está em \(tmp.path)"
            Log.write("organize", "ARQUIVO PRESO \(msg)")
            return msg
        }
    }

    private static func repoint(_ d: Database, from: String, to: String) throws {
        try d.execute(sql: "UPDATE downloads SET local_path=? WHERE local_path=?", arguments: [to, from])
    }

    /// Desfazer que nao deu: o arquivo volta ao lugar organizado (o banco
    /// aponta pro nome temporario ate la; se o arquivo ficar preso, continua
    /// apontando pra onde ele realmente esta).
    private func undoPutBack(_ tmp: URL, _ to: URL, because error: Error) -> String {
        do {
            try FileManager.default.moveItem(at: tmp, to: to)
            do { try db.write { try Self.repoint($0, from: tmp.path, to: to.path) } } catch {
                Log.write("organize", "desfazer: caminho nao revertido (\(to.path)): \(error)")
            }
            return "\(to.lastPathComponent): \(error.localizedDescription)"
        } catch let back {
            let msg = "\(to.lastPathComponent): \(error.localizedDescription); "
                + "não voltou (\(back.localizedDescription)) — está em \(tmp.path)"
            Log.write("organize", "ARQUIVO PRESO (desfazer) \(msg)")
            return msg
        }
    }

    /// Ultimo lote ainda nao desfeito: quantos arquivos.
    public func lastOrganizeBatch() throws -> (batch: Int64, files: Int)? {
        try db.read { d in
            guard let r = try Row.fetchOne(d, sql: """
                SELECT batch, COUNT(*) AS n FROM file_moves
                WHERE undone_at IS NULL GROUP BY batch ORDER BY batch DESC LIMIT 1
                """) else { return nil }
            return (r["batch"], r["n"])
        }
    }

    /// Devolve cada arquivo do ultimo lote ao caminho anterior.
    public func undoLastOrganize() throws -> (restored: Int, failures: [String]) {
        guard let last = try lastOrganizeBatch() else { return (0, []) }
        let moves = try db.read { d in
            try Row.fetchAll(d, sql: """
                SELECT id, from_path, to_path FROM file_moves
                WHERE batch=? AND undone_at IS NULL ORDER BY id DESC
                """, arguments: [last.batch])
        }
        let fm = FileManager.default
        var restored = 0
        var failures: [String] = []
        func markUndone(_ d: Database, _ id: Int64) throws {
            try d.execute(sql: "UPDATE file_moves SET undone_at=datetime('now') WHERE id=?", arguments: [id])
        }
        // fase 1: tudo para nomes temporarios — o lote pode ter trocas
        // (A→B e B→A) e cadeias (A→B, B→C); devolver direto esbarrava no
        // arquivo que ainda nao tinha saido
        var staged: [(id: Int64, from: URL, to: URL, tmp: URL)] = []
        for m in moves {
            let id: Int64 = m["id"]
            let from = URL(fileURLWithPath: m["from_path"] as String)
            let to = URL(fileURLWithPath: m["to_path"] as String)
            guard fm.fileExists(atPath: to.path) else {
                // apagado/movido por fora: nao ha o que devolver; sai da
                // pilha para nao travar o desfazer dos outros lotes
                do { try db.write { try markUndone($0, id) } } catch {
                    Log.write("organize", "marcar desfeito \(id): \(error)")
                }
                failures.append("\(to.lastPathComponent): não existe mais nesse lugar")
                continue
            }
            let tmp = to.deletingLastPathComponent().appendingPathComponent(".undo-\(UUID().uuidString)")
            // o banco tambem passa pelo nome temporario (unico): numa troca,
            // casar por caminho "to" pegaria as linhas do outro arquivo
            do {
                try db.write { try Self.repoint($0, from: to.path, to: tmp.path) }
            } catch {
                failures.append("\(to.lastPathComponent): \(error.localizedDescription)")
                continue
            }
            do {
                try fm.moveItem(at: to, to: tmp)
                staged.append((id, from, to, tmp))
            } catch {
                do { try db.write { try Self.repoint($0, from: tmp.path, to: to.path) } } catch let e {
                    Log.write("organize", "desfazer: caminho nao revertido (\(to.path)): \(e)")
                }
                failures.append("\(to.lastPathComponent): \(error.localizedDescription)")
            }
        }
        // fase 2: banco primeiro, depois o disco (como no aplicar)
        for s in staged {
            do {
                // arquivo que NAO e do lote ocupando a origem: nunca sobrescreve
                guard !fm.fileExists(atPath: s.from.path) else { throw CocoaError(.fileWriteFileExists) }
                try fm.createDirectory(at: s.from.deletingLastPathComponent(),
                                       withIntermediateDirectories: true)
                try db.write { d in
                    try Self.repoint(d, from: s.tmp.path, to: s.from.path)
                    try markUndone(d, s.id)
                }
            } catch {
                failures.append(undoPutBack(s.tmp, s.to, because: error))
                continue
            }
            do {
                try fm.moveItem(at: s.tmp, to: s.from)
                restored += 1
            } catch {
                do {
                    try db.write { d in
                        try Self.repoint(d, from: s.from.path, to: s.tmp.path)
                        try d.execute(sql: "UPDATE file_moves SET undone_at=NULL WHERE id=?", arguments: [s.id])
                    }
                } catch let dbErr {
                    Log.write("organize", "desfazer: registro nao revertido (\(s.from.path)): \(dbErr)")
                }
                failures.append(undoPutBack(s.tmp, s.to, because: error))
            }
        }
        removeEmptyDirs(under: moves.map {
            URL(fileURLWithPath: $0["to_path"] as String).deletingLastPathComponent()
        })
        Log.write("organize", "desfeito lote \(last.batch): \(restored), falhas \(failures.count)")
        return (restored, failures)
    }

    /// Pastas de editora que ficaram vazias saem (so as que o lote tocou).
    private func removeEmptyDirs(under dirs: [URL]) {
        let fm = FileManager.default
        for dir in Set(dirs.map(\.path)) {
            let items = (try? fm.contentsOfDirectory(atPath: dir)) ?? ["?"]
            if items.allSatisfy({ $0 == ".DS_Store" }) {
                do { try fm.removeItem(atPath: dir) } catch {
                    Log.write("organize", "pasta vazia nao removida \(dir): \(error)")
                }
            }
        }
    }
}
