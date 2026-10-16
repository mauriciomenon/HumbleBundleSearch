import Foundation
import CryptoKit
import GRDB

/// Importador CSV genérico para compras de outras lojas.
/// Cabeçalho obrigatório: `title`. Opcionais:
/// store, bundle, date, total, currency, format, url, size,
/// isbn10, isbn13, publisher, pubdate, pages, author, language
/// (colunas bibliográficas criam work/edition direto → dedup de graça).
extension LibraryDatabase {
    /// Zero ou mais ' e depois = + - @ ou tab: o que o Excel leria como
    /// formula (e o que o export protege com um ' a mais).
    static func looksLikeFormula(_ s: String) -> Bool {
        guard let f = s.drop(while: { $0 == "'" }).first else { return false }
        return "=+-@\t".contains(f)
    }

    /// Valor em centavos; inf/nan/1e400 (Double aceita) fariam o Int(...)
    /// derrubar o app — viram nil.
    static func cents(_ d: Double?) -> Int? {
        guard let d, d.isFinite, abs(d) < 1e13 else { return nil }
        return Int((d * 100).rounded())
    }

    @discardableResult
    public func importCSV(_ data: Data, source: String = "csv") throws -> ImportResult {
        guard var text = String(data: data, encoding: .utf8) else {
            throw ImportError.invalidExport
        }
        // BOM do Excel ("\u{FEFF}title") reprovava o header inteiro
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        let rows = Self.parseCSV(text)
        // header case-insensitive — Excel exporta "Title"/"ISBN13"
        guard let rawHeader = rows.first else { throw ImportError.invalidExport }
        let header = rawHeader.map { $0.lowercased() }
        guard header.contains("title") else {
            throw ImportError.invalidExport
        }
        // Dictionary(uniqueKeysWithValues:) faz TRAP em cabeçalho
        // duplicado — valida antes pra virar erro recuperável
        guard Set(header).count == header.count else {
            throw ImportError.duplicateHeader
        }
        let col = Dictionary(uniqueKeysWithValues: header.enumerated().map { ($1, $0) })
        func v(_ row: [String], _ name: String) -> String? {
            guard let i = col[name], i < row.count else { return nil }
            var s = row[i].trimmingCharacters(in: .whitespaces)
            // desfaz o escape de formula do export ("'+1 Guide" → "+1 Guide")
            if s.hasPrefix("'"), Self.looksLikeFormula(s) { s.removeFirst() }
            return s.isEmpty ? nil : s
        }

        var result = ImportResult()
        var purchaseIds: [String: Int64] = [:]
        // dois títulos que normalizam igual no mesmo bundle ("Java" e
        // "Java!") colidem no (purchase_id, machine_name). O sufixo por
        // ocorrência dependia da ORDEM do arquivo — reimport reordenado
        // trocava os livros entre si. Sufixo determinístico: hash do
        // remote_name, só quando o nome normalizado já tem outro dono.
        // purchaseId -> (machine_name -> remote_name)
        var machineOwners: [Int64: [String: String]] = [:]

        for row in rows.dropFirst() {
            guard let title = v(row, "title") else { continue }
            // loja canônica minúscula — "Amazon" e "amazon" em CSVs
            // diferentes viravam duas lojas e o filtro perdia metade
            let store = (v(row, "store") ?? "manual").lowercased()
            let bundle = v(row, "bundle") ?? "Importado"
            let date = v(row, "date")
            // CSV exportado por este app traz a chave real da compra (gamekey
            // do Humble): reimportar reencontra a compra em vez de criar outra
            let remoteKey = v(row, "remote_key") ?? "\(store)|\(bundle)|\(date ?? "")"

            let purchaseId: Int64
            if let cached = purchaseIds[remoteKey] {
                purchaseId = cached
            } else {
                let storeId = try upsertStore(name: store)
                purchaseId = try upsertPurchase(Purchase(
                    storeId: storeId, remoteKey: remoteKey, title: bundle,
                    purchasedAt: date,
                    // "19,99" (decimal BR) caia em Double("")→0→0 cents.
                    // export escapa formula com ' — "-9.90" vira "'-9.90"
                    // e o Double falhava (total sumia no reimport)
                    totalCents: v(row, "total").flatMap {
                        Self.cents(Double($0.replacingOccurrences(of: ",", with: "."))) },
                    currency: v(row, "currency")))
                purchaseIds[remoteKey] = purchaseId
                result.ordersSeen += 1
            }

            if machineOwners[purchaseId] == nil {
                machineOwners[purchaseId] = Dictionary(
                    // leitura que falha nao pode virar "bundle vazio": sem os
                    // donos, homonimos do mesmo bundle colidiam no machine_name
                    try items(purchaseId: purchaseId)
                        .map { ($0.machineName, $0.remoteName) },
                    uniquingKeysWith: { a, _ in a })
            }
            // idem o item: machine_name/remote_name originais (o "title" do
            // export e o da obra, pode diferir do nome no Humble)
            let remoteName = v(row, "remote_name") ?? title
            let machine = v(row, "machine_name") ?? Self.disambiguatedMachine(
                Self.normalizeTitle(title), remoteName: remoteName,
                owners: &machineOwners[purchaseId]!)
            let item = Item(purchaseId: purchaseId, remoteName: remoteName,
                            machineName: machine)
            let itemId = try upsertItem(item)
            result.itemsUpserted += 1

            // exportCSV escreve "pdf;epub" numa coluna — reimportar sem
            // separar criava um formato literal "pdf;epub" que quebrava
            // filtros e contagens
            for f in (v(row, "format") ?? "")
                .split(separator: ";").map({ $0.trimmingCharacters(in: .whitespaces) })
                .filter({ !$0.isEmpty }) {
                // link de CSV so preenche download SEM link: trocar o link
                // do Humble/Fanatical por outro servidor faria o download
                // seguinte trazer o arquivo que esse servidor quiser
                let hasURL = try db.read { d in
                    try Bool.fetchOne(d, sql: """
                        SELECT url IS NOT NULL FROM downloads WHERE item_id = ? AND format = ?
                        """, arguments: [itemId, f.lowercased()]) ?? false
                }
                _ = try upsertDownload(Download(
                    itemId: itemId, format: f.lowercased(),
                    sizeBytes: v(row, "size").flatMap { Int64($0) },
                    url: hasURL ? nil : v(row, "url")))
                result.downloadsUpserted += 1
            }

            // colunas bibliográficas → edição real + dedup por ISBN
            if v(row, "isbn13") != nil || v(row, "isbn10") != nil || v(row, "publisher") != nil {
                var d = EditionDraft()
                d.source = "csv"
                d.title = title
                // normalizeISBN devolve o que der (10 OU 13) — gravar o
                // resultado crú na coluna errada corrompia o dedup:
                // "0306406152" na coluna isbn13 ia como isbn13 de 10
                // dígitos. Roteia pelo tamanho normalizado.
                for raw in [v(row, "isbn10"), v(row, "isbn13")].compactMap({ $0 }) {
                    guard let n = Self.normalizeISBN(raw) else { continue }
                    if n.count == 13 { d.isbn13 = n } else { d.isbn10 = n }
                }
                d.publisher = v(row, "publisher")
                d.pubDate = v(row, "pubdate")
                d.pages = v(row, "pages").flatMap { Int($0) }
                d.language = v(row, "language")
                if let a = v(row, "author") {
                    // "A; B" (formato do exportCSV) vira dois autores
                    d.authors = a.split(separator: ";")
                        .map { $0.trimmingCharacters(in: .whitespaces) }
                        .filter { !$0.isEmpty }.map { String($0) }
                }
                var linked = item
                linked.id = itemId
                try apply(d, to: linked)
            }
        }
        // linha sem ISBN/edicao tambem entra em Obras ja (esqueleto)
        _ = try createSkeletalEditions()
        try rebuildFTS()
        try recordSync(source: source, purchasesSeen: result.ordersSeen)
        return result
    }

    /// machine_name determinístico: o mesmo remote_name sempre cai no
    /// mesmo slot, não importa a ordem do CSV — um nome normalizado já
    /// ocupado por outro título ganha sufixo estável (md5 do remoto).
    private static func disambiguatedMachine(
        _ base: String, remoteName: String,
        owners: inout [String: String]
    ) -> String {
        // remote já registrado sob QUALQUER machine (ex.: sufixo antigo
        // "-2" de import anterior) — reusa o slot em vez de duplicar
        if let old = owners.first(where: { $0.value == remoteName })?.key {
            return old
        }
        var m = base
        if owners[m] != nil { m = base + "-" + md5Prefix(remoteName) }
        var i = 2
        while owners[m] != nil {
            m = "\(base)-\(md5Prefix(remoteName))x\(i)"
            i += 1
        }
        owners[m] = remoteName
        return m
    }

    /// 6 hex do md5 — sufixo curto e estável entre execuções
    /// (String.hash é seeded por processo e não serviria).
    private static func md5Prefix(_ s: String) -> String {
        String(Insecure.MD5.hash(data: Data(s.utf8))
            .map { String(format: "%02x", $0) }.joined().prefix(6))
    }

    /// Exporta a biblioteca: uma linha por item, nas colunas que o
    /// importer aceita — round-trip preserva título, autores, editora,
    /// data de edição, ISBNs, páginas, idioma, loja, bundle, data de
    /// compra, total, moeda e formatos. Campos por-download (url, size,
    /// md5) não vão — um item com vários formatos viraria ambíguo.
    public func exportCSV() throws -> String {
        struct R: Decodable, FetchableRecord {
            var title, authors, publisher, pubDate, isbn10, isbn13, language,
                store, bundle, date, formats, currency, remoteKey, machineName, remoteName: String?
            var pages, totalCents: Int?
            static let databaseColumnDecodingStrategy =
                DatabaseColumnDecodingStrategy.convertFromSnakeCase
        }
        let rows = try db.read { d in
            try R.fetchAll(d, sql: """
                SELECT COALESCE(w.title, i.remote_name) AS title,
                  (SELECT GROUP_CONCAT(a.name, '; ') FROM work_authors wa
                     JOIN authors a ON a.id = wa.author_id
                     WHERE wa.work_id = e.work_id) AS authors,
                  e.publisher, e.pub_date, e.isbn10, e.isbn13, e.pages, e.language,
                  s.name AS store, p.title AS bundle,
                  substr(p.purchased_at,1,10) AS date,
                  p.total_cents, p.currency, p.remote_key, i.machine_name, i.remote_name,
                  (SELECT GROUP_CONCAT(dl.format) FROM downloads dl
                     WHERE dl.item_id = i.id) AS formats
                FROM items i
                JOIN purchases p ON p.id = i.purchase_id
                LEFT JOIN stores s ON s.id = p.store_id
                LEFT JOIN editions e ON e.id = i.edition_id
                LEFT JOIN works w ON w.id = e.work_id
                ORDER BY p.purchased_at, title
                """)
        }
        func esc(_ s: String?) -> String {
            guard var v = s, !v.isEmpty else { return "" }
            // =+-@ no inicio viram formula quando o CSV abre no Excel
            // (apostrofos + formula, como "'=x", ganham outro ': a importacao
            // tira um so — mesma regra nos dois lados, volta igual)
            if Self.looksLikeFormula(v) { v = "'" + v }
            return v.contains(where: { ",\"\n".contains($0) })
                ? "\"" + v.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : v
        }
        var out = "title,author,publisher,pubdate,isbn10,isbn13,pages,"
            + "language,store,bundle,date,total,currency,format,remote_key,machine_name,remote_name\n"
        for r in rows {
            // format multi-valor: coluna única com todos separados por ;
            let fields: [String?] = [r.title, r.authors, r.publisher, r.pubDate,
                r.isbn10, r.isbn13, r.pages.map { String($0) }, r.language,
                r.store, r.bundle, r.date,
                r.totalCents.map { String(format: "%.2f", Double($0) / 100) },
                r.currency,
                r.formats?.replacingOccurrences(of: ",", with: ";"),
                // chaves internas: reimportar na MESMA biblioteca reencontra
                // a compra e o item em vez de duplicar
                r.remoteKey, r.machineName, r.remoteName]
            out += fields.map { esc($0) }.joined(separator: ",") + "\n"
        }
        return out
    }

    /// Parser CSV mínimo RFC4180 (aspas, vírgula, \r\n).
    static func parseCSV(_ s: String) -> [[String]] {
        var rows: [[String]] = []
        var row: [String] = []
        var field = ""
        var inQuotes = false
        var i = s.startIndex
        func endRow() {
            row.append(field)
            field = ""
            if row.count > 1 || !(row.first?.isEmpty ?? true) { rows.append(row) }
            row = []
        }
        while i < s.endIndex {
            let ch = s[i]
            if inQuotes {
                if ch == "\"" {
                    let n = s.index(after: i)
                    if n < s.endIndex && s[n] == "\"" {
                        field.append("\"")
                        i = n
                    } else {
                        inQuotes = false
                    }
                } else {
                    field.append(ch)
                }
            } else {
                switch ch {
                case "\"": inQuotes = true
                case ",": row.append(field); field = ""
                case "\n": endRow()
                case "\r":
                    let n = s.index(after: i)
                    if n < s.endIndex && s[n] == "\n" { i = n }
                    endRow()
                default: field.append(ch)
                }
            }
            i = s.index(after: i)
        }
        if !field.isEmpty || !row.isEmpty { endRow() }
        return rows
    }
}
