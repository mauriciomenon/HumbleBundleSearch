import Foundation
import GRDB

extension LocalMetadata {
    /// Candidatos do arquivo que sao DESTE livro: so com escolha rotulada
    /// (conflito, invalido ou numero solto = nada), validos, rotulados e no
    /// mesmo bloco de ISBN do escolhido — o ISBN de outro titulo no anuncio
    /// das ultimas paginas fica de fora. Metadado do arquivo (posicao < 0)
    /// e sempre deste livro.
    public static func bookISBNs(_ ch: ISBNChoice) -> [ISBNCandidate] {
        guard ch.verdict == .chosen, ch.confidence > .low, let chosen = ch.isbn13 else { return [] }
        let ok = ch.candidates.filter { $0.valid && ($0.labeled || $0.isbn13 == chosen) }
        // blocos: posicoes a menos de 300 caracteres uma da outra
        var blocks: [[ISBNCandidate]] = []
        for c in ok.filter({ $0.position >= 0 }).sorted(by: { $0.position < $1.position }) {
            if let last = blocks.last?.last, c.position - last.position <= 300 { blocks[blocks.count - 1].append(c) }
            else { blocks.append([c]) }
        }
        let meta = ok.filter { $0.position < 0 }
        let anchors = Set([chosen] + meta.map(\.isbn13))
        let picked = meta + blocks.filter { $0.contains { anchors.contains($0.isbn13) } }.flatMap { $0 }
        // um por ISBN; o que tem rotulo diz o tipo
        var out: [ISBNCandidate] = []
        for c in picked {
            if let i = out.firstIndex(where: { $0.isbn13 == c.isbn13 }) {
                if out[i].label == nil, c.label != nil { out[i] = c }
            } else { out.append(c) }
        }
        return out
    }
}

extension LibraryDatabase {
    /// Normaliza e devolve sempre o ISBN-13 (10 convertido).
    static func isbn13Normalized(_ s: String) -> String? {
        normalizeISBN(s).flatMap { $0.count == 13 ? $0 : isbn13Of10($0) }
    }

    /// Todos os ISBN-13 que a edicao ja tem: par principal + lista.
    static func editionISBNSet(_ d: Database, _ eid: Int64) throws -> Set<String> {
        let raw = try String.fetchAll(d, sql: """
            SELECT isbn13 FROM edition_isbns WHERE edition_id = ?
            UNION SELECT isbn13 FROM editions WHERE id = ? AND COALESCE(isbn13,'') <> ''
            UNION SELECT isbn10 FROM editions WHERE id = ? AND COALESCE(isbn10,'') <> ''
            """, arguments: [eid, eid, eid])
        return Set(raw.compactMap(isbn13Normalized))
    }

    /// Grava ISBNs de uma fonte na edicao. Ancora: registro que nao cita
    /// nenhum ISBN que a edicao ja tem fala de outro livro — nada entra.
    @discardableResult
    static func addEditionISBNs(_ d: Database, editionId: Int64,
                                _ list: [(isbn: String, kind: ISBNCandidate.Kind, label: String?)],
                                source: String) throws -> Int {
        let norm = list.compactMap { x in isbn13Normalized(x.isbn).map { ($0, x.kind, x.label) } }
        let have = try editionISBNSet(d, editionId)
        guard norm.contains(where: { have.contains($0.0) }) else { return 0 }
        var n = 0
        for (i13, kind, label) in norm {
            try d.execute(sql: """
                INSERT OR IGNORE INTO edition_isbns(edition_id, isbn13, isbn10, kind, label, source)
                VALUES(?, ?, ?, ?, ?, ?)
                """, arguments: [editionId, i13, isbn10Of13(i13), kind.rawValue, label,
                                 source.isEmpty ? "desconhecida" : source])
            n += d.changesCount
        }
        return n
    }

    /// Os ISBNs que um rascunho de fonte traz (principal + os outros).
    @discardableResult
    static func addDraftISBNs(_ d: Database, editionId: Int64, _ raw: EditionDraft) throws -> Int {
        var draft = raw
        draft.normalizeISBNs()   // 10 que nao e par do 13 vira "outro" (impresso)
        let list = [draft.isbn13, draft.isbn10].compactMap { $0 }.map { (isbn: $0, kind: ISBNCandidate.Kind.unknown, label: String?.none) }
            + draft.isbns.map { (isbn: $0.isbn, kind: $0.kind, label: String?.none) }
        return try addEditionISBNs(d, editionId: editionId, list, source: draft.source)
    }

    /// ISBNs do arquivo desta edicao. Edicao sem ISBN ganha o par principal
    /// do escolhido (fonte "arquivo"); arquivo que nao cita nenhum ISBN da
    /// edicao aponta outro livro — fica so na conferencia.
    static func storeFileISBNs(_ d: Database, editionId: Int64,
                               choice: ISBNChoice) throws -> (added: Int, primary: Bool) {
        let mine = LocalMetadata.bookISBNs(choice)
        guard let chosen = choice.isbn13, !mine.isEmpty else { return (0, false) }
        var primary = false
        if try editionISBNSet(d, editionId).isEmpty {
            try setSource(d, "arquivo")
            try d.execute(sql: "UPDATE editions SET isbn13 = ?, isbn10 = ? WHERE id = ?",
                          arguments: [chosen, isbn10Of13(chosen), editionId])
            primary = d.changesCount > 0
        }
        let n = try addEditionISBNs(d, editionId: editionId,
                                    mine.map { ($0.isbn13, $0.kind, $0.label) }, source: "arquivo")
        return (n, primary)
    }

    /// Le todos os arquivos baixados e grava os ISBNs deles (ver
    /// storeFileISBNs). Fora do actor, como a conferencia.
    public nonisolated func collectFileISBNs() throws -> (files: Int, added: Int, primaries: Int) {
        let checks = try fileISBNChecks(filter: "")
        let (added, primaries) = try db.write { d -> (Int, Int) in
            var a = 0, p = 0
            for c in checks {
                guard let eid = c.editionId else { continue }
                let r = try Self.storeFileISBNs(d, editionId: eid, choice: c.choice)
                a += r.added; p += r.primary ? 1 : 0
            }
            if a > 0 { try Self.rebuildFTS(d) }
            return (a, p)
        }
        Log.write("isbn", "ISBNs dos arquivos: \(checks.count) lidos, \(added) ISBNs novos, "
                  + "\(primaries) edições ganharam ISBN principal")
        return (checks.count, added, primaries)
    }

    /// Coluna SQL "978… (ebook), 978… (impresso)": os ISBNs da edicao `e`
    /// fora do par principal (detalhe do livro).
    static func otherISBNsSQL(_ e: String) -> String {
        """
        (SELECT GROUP_CONCAT(x.isbn13 || CASE x.kind WHEN 'ebook' THEN ' (ebook)'
                                                    WHEN 'print' THEN ' (impresso)' ELSE '' END, ', ')
           FROM edition_isbns x WHERE x.edition_id = \(e).id
            AND x.isbn13 <> COALESCE(\(e).isbn13,'') AND COALESCE(x.isbn10,'-') <> COALESCE(\(e).isbn10,''))
        """
    }
}
