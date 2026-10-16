import Foundation
import CryptoKit
import GRDB
import ImageIO
#if canImport(PDFKit)
import PDFKit
#endif

/// Extrai a capa embutida do arquivo local do livro — ultima fonte do
/// pipeline quando nenhum backend externo tem capa decente.
/// EPUB/CBZ: container zip resolvido com o `unzip` do sistema (sempre
/// presente no macOS; o app nao e sandboxed, entao /usr/bin e alcancavel).
/// PDF: primeira pagina renderizada via PDFKit.
public enum BookCoverExtractor {

    /// Capa do arquivo local. `format` vem de downloads.format
    /// ("EPUB","PDF","CBZ"...). Retorna nil se nao extrair — o chamador
    /// mostra a opcao so quando ha arquivo vinculado.
    public static func extract(from path: String, format: String) -> Data? {
        let found: Data?
        switch format.uppercased() {
        case "EPUB": found = epubCover(path)
        case "CBZ": found = cbzCover(path)
        case "PDF": found = pdfCover(path) // pagina 1 renderizada: e a capa
        case "MOBI", "AZW", "AZW3", "PRC": found = mobiCover(path)
        default: return nil
        }
        // imagem marcada como capa no EPUB/MOBI as vezes e o logo da
        // editora (O'Reilly: 400x79) — recusada, o chamador tenta o
        // proximo arquivo (o PDF da mesma edicao, por ex.)
        return found.flatMap { looksLikeCover($0) ? $0 : nil }
    }

    /// Tem forma de capa: retrato ou quase quadrada, e nao minuscula.
    /// Faixa larga (logo, banner) ou icone nao e capa.
    public static func looksLikeCover(_ d: Data) -> Bool { coverShape(d) ?? false }

    /// true/false pela forma; nil quando os bytes (ex.: so o cabecalho) nao
    /// bastam para ler as dimensoes.
    static func coverShape(_ d: Data) -> Bool? {
        guard let src = CGImageSourceCreateWithData(d as CFData, nil),
              let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = p[kCGImagePropertyPixelWidth] as? Int,
              let h = p[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return min(w, h) >= 100 && Double(h) >= Double(w) * 0.9
    }

    // MARK: - EPUB

    /// META-INF/container.xml -> OPF -> item de capa (EPUB3
    /// `properties="cover-image"` ou EPUB2 `<meta name="cover">`).
    static func epubCover(_ path: String) -> Data? {
        guard let container = unzipRead(path, "META-INF/container.xml"),
              let opf = rootfilePath(from: container) else { return nil }
        guard let opfData = unzipRead(path, opf),
              let coverRel = coverHref(from: opfData) else { return nil }
        // href do manifest e relativo ao diretorio do OPF; URI-encoded
        // e comum ("cover%20art.jpg") — unzip quer o nome literal
        let rel = coverRel.removingPercentEncoding ?? coverRel
        let dir = (opf as NSString).deletingLastPathComponent
        // href pode ter ".." ("../Images/cover.jpg") — unzip nao resolve
        // segmentos, entao normaliza antes; o que escapar da raiz e lixo
        let raw = dir.isEmpty ? rel : dir + "/" + rel
        let entry = (raw as NSString).standardizingPath
        guard !entry.hasPrefix("/"), !entry.hasPrefix("..") else { return nil }
        return unzipRead(path, entry)
    }

    /// Assinatura JPEG/PNG/GIF — extensão de zip não garante nada.
    private static func isImage(_ d: Data) -> Bool {
        d.count > 4 && (d.starts(with: [0xFF, 0xD8])
            || d.starts(with: [0x89, 0x50, 0x4E, 0x47])
            || d.starts(with: [0x47, 0x49, 0x46, 0x38]))
    }

    /// CBZ = zip com imagens em ordem — a primeira imagem e a capa.
    static func cbzCover(_ path: String) -> Data? {
        guard let list = unzipList(path) else { return nil }
        let imgs = list.filter {
            // __MACOSX/._*.jpg do zip do Finder ordena antes e nao e imagem
            !$0.contains("__MACOSX/")
                && !($0 as NSString).lastPathComponent.hasPrefix("._")
                && ["jpg", "jpeg", "png", "webp"].contains(
                    ($0 as NSString).pathExtension.lowercased())
        }.sorted()
        // confere a assinatura — extensao nao garante bytes de imagem
        for img in imgs.prefix(5) {
            if let d = unzipRead(path, img), isImage(d) { return d }
        }
        return nil
    }

    /// `unzip -Z1` lista entradas; `unzip -p` extrai pro stdout.
    private static func unzipList(_ path: String) -> [String]? {
        guard let out = runUnzip(["-Z1", path]) else { return nil }
        return String(data: out, encoding: .utf8)?
            .components(separatedBy: "\n").filter { !$0.isEmpty }
    }

    static func unzipRead(_ path: String, _ entry: String) -> Data? {
        // unzip trata o arg como glob — "*" despeja o arquivo inteiro;
        // entry com "-" inicial vira opcao. Ambos vao embora do XML.
        guard !entry.hasPrefix("-"),
              !entry.contains(where: { "*?[".contains($0) })
        else { return nil }
        let d = runUnzip(["-p", path, entry])
        return (d?.isEmpty == false) ? d : nil
    }

    private static func runUnzip(_ args: [String]) -> Data? {
        let p = Process()
        let pipe = Pipe()
        p.executableURL = URL(filePath: "/usr/bin/unzip")
        p.arguments = args
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch {
            Log.write("covers", "unzip falhou ao iniciar: \(error)")
            return nil
        }
        // cap de 64MB — uma capa e poucos MB; o resto e zip-bomb
        let h = pipe.fileHandleForReading
        var data = Data()
        while data.count <= 64 << 20 {
            let chunk = h.readData(ofLength: 1 << 20)
            if chunk.isEmpty { break }
            data.append(chunk)
        }
        // passou do cap: o pipe cheio bloqueia o unzip no write e o
        // waitUntilExit nunca voltava (deadlock no actor do banco)
        if data.count > 64 << 20 { p.terminate() }
        p.waitUntilExit()
        return p.terminationStatus == 0 ? data : nil
    }

    // MARK: - XML

    /// Extrai `full-path` do `<rootfile>` no container.xml.
    static func rootfilePath(from xml: Data) -> String? {
        var found: String?
        let d = AttrParser { name, attrs in
            if name == "rootfile", found == nil {
                found = attrs["full-path"]
            }
        }
        let p = XMLParser(data: xml); p.delegate = d; p.parse()
        return found
    }

    /// OPF: EPUB3 `<item properties="cover-image" href=...>` tem
    /// prioridade; EPUB2 guarda o id em `<meta name="cover" content=id>`
    /// e o item de mesmo id tem o href.
    private static func coverHref(from opf: Data) -> String? {
        var coverId: String?
        var byId: [String: String] = [:]
        var epub3: String?
        let d = AttrParser { name, attrs in
            if name == "meta", attrs["name"] == "cover" {
                coverId = attrs["content"]
            }
            if name == "item", let id = attrs["id"], let href = attrs["href"] {
                byId[id] = href
                if (attrs["properties"] ?? "").contains("cover-image") {
                    epub3 = href
                }
            }
        }
        let p = XMLParser(data: opf); p.delegate = d; p.parse()
        if let epub3 { return epub3 }
        return coverId.flatMap { byId[$0] }
    }

    /// Coleta atributos de tags por nome — basta pra container/OPF.
    private final class AttrParser: NSObject, XMLParserDelegate {
        let onElement: (String, [String: String]) -> Void
        init(_ onElement: @escaping (String, [String: String]) -> Void) {
            self.onElement = onElement
        }
        func parser(_ p: XMLParser, didStartElement name: String,
                    namespaceURI: String?, qualifiedName: String?,
                    attributes: [String: String]) {
            onElement(name, attributes)
        }
    }

    // MARK: - MOBI (PalmDB)

    /// Capa de MOBI/AZW3 — container PalmDB: header de 78 bytes, tabela
    /// de offsets de registros; record 0 traz o header MOBI (magic aos
    /// 16 bytes) e opcionalmente EXTH com CoverOffset (tipo 201, relativo
    /// ao firstImageIndex do MOBI header, offset 108). Sem EXTH, cai na
    /// heurística usual: a última imagem do arquivo é a capa.
    static func mobiCover(_ path: String) -> Data? {
        // mapeado: o MOBI inteiro (dezenas de MB) nao entra na RAM —
        // so as paginas dos registros lidos sao carregadas do disco
        guard let raw = try? Data(contentsOf: URL(filePath: path),
                                  options: .alwaysMapped),
              let m = MobiFile(raw) else { return nil }
        // CoverOffset e relativo ao primeiro registro de imagem
        if let v = m.exth.first(where: { $0.tag == 201 && $0.value.count >= 4 })?.value,
           let img = m.rec(m.firstImage + MobiFile.u32(v, v.startIndex)), isImage(img) {
            return img
        }
        // sem EXTH: varre do fim — a capa costuma ser a ultima imagem
        for i in stride(from: m.offs.count - 1, through: max(m.firstImage, 1), by: -1) {
            // assinatura pelos 8 primeiros bytes; so a imagem e copiada
            if let h = m.head(i), isImage(h), let d = m.rec(i), isImage(d) { return d }
        }
        return nil
    }

    /// PalmDB/MOBI: registros e EXTH do record 0 (capa, titulo, ISBN...).
    struct MobiFile {
        let raw: Data, offs: [Int], r0: Data, firstImage: Int, utf8: Bool
        var exth: [(tag: Int, value: Data)] = []

        static func u16(_ d: Data, _ o: Int) -> Int { Int(d[o]) << 8 | Int(d[o + 1]) }
        static func u32(_ d: Data, _ o: Int) -> Int {
            Int(d[o]) << 24 | Int(d[o + 1]) << 16 | Int(d[o + 2]) << 8 | Int(d[o + 3])
        }

        init?(_ raw: Data) {
            // offsets relativos: Data vinda de subdata/slice nao comeca em 0
            let raw = raw.startIndex == 0 ? raw : Data(raw)
            guard raw.count > 78 else { return nil }
            let nRec = Self.u16(raw, 76)
            guard nRec > 0, 78 + nRec * 8 <= raw.count else { return nil }
            self.raw = raw
            offs = (0 ..< nRec).map { Self.u32(raw, 78 + $0 * 8) }
            let end0 = nRec > 1 ? offs[1] : raw.count
            guard offs[0] < end0, end0 <= raw.count else { return nil }
            // record 0 real tem poucos KB; arquivo forjado podia declarar o
            // arquivo inteiro e milhoes de tags EXTH — teto de 1 MB
            let r0 = raw.subdata(in: offs[0] ..< min(end0, offs[0] + (1 << 20)))
            guard r0.count > 132, r0[16 ..< 20].elementsEqual("MOBI".utf8) else { return nil }
            self.r0 = r0
            firstImage = Self.u32(r0, 108)
            utf8 = Self.u32(r0, 28) == 65001
            // EXTH vem logo apos o header MOBI (alinhado a 4 bytes).
            // mlen conta desde o magic "MOBI" na maioria dos arquivos;
            // alguns geradores excluem os 4 bytes — testa as duas bases.
            guard Self.u32(r0, 128) & 0x40 != 0 else { return }
            let mlen = Self.u32(r0, 20)
            guard var ex = [16 + ((mlen + 3) & ~3), 16 + 4 + ((mlen + 3) & ~3)].first(where: {
                $0 + 12 <= r0.count && r0[$0 ..< $0 + 4].elementsEqual("EXTH".utf8)
            }) else { return }
            let nTags = Self.u32(r0, ex + 8)
            ex += 12
            for _ in 0 ..< min(nTags, 4096) {
                // len>=8 garante progresso (len==0 travava) e
                // ex+len<=count evita leitura fora do record
                guard ex + 8 <= r0.count else { break }
                let tag = Self.u32(r0, ex), len = Self.u32(r0, ex + 4)
                guard len >= 8, ex + len <= r0.count else { break }
                exth.append((tag, r0.subdata(in: ex + 8 ..< ex + len)))
                ex += len
            }
        }

        func rec(_ i: Int) -> Data? {
            guard i >= 0, i < offs.count else { return nil }
            let end = i + 1 < offs.count ? offs[i + 1] : raw.count
            // registro de imagem tem poucos MB: offsets forjados (0,N,0,N…)
            // faziam cada registro valer o arquivo inteiro
            guard offs[i] < end, end <= raw.count, end - offs[i] <= 20 << 20 else { return nil }
            return raw.subdata(in: offs[i] ..< end)
        }

        /// Primeiros bytes do registro, sem copiar o resto — basta para a
        /// assinatura de imagem.
        func head(_ i: Int) -> Data? {
            guard i >= 0, i < offs.count, offs[i] + 8 <= raw.count else { return nil }
            return raw.subdata(in: offs[i] ..< offs[i] + 8)
        }

        func text(_ d: Data) -> String? {
            String(data: d, encoding: utf8 ? .utf8 : .windowsCP1252) ?? String(data: d, encoding: .utf8)
        }
        /// Valores texto de um tipo EXTH (100 autor, 101 editora, 104 ISBN,
        /// 113 ASIN, 503 titulo...).
        /// Cada valor limitado a 4 KB: metadado nao passa disso, e o tamanho vem do arquivo.
        func strings(_ tag: Int) -> [String] {
            exth.filter { $0.tag == tag }.compactMap { text(Data($0.value.prefix(4096))) }
        }
        /// Titulo do header MOBI (offset/tamanho em 84/88 do record 0).
        var fullName: String? {
            let o = Self.u32(r0, 84), n = Self.u32(r0, 88)
            guard n > 0, o + n <= r0.count else { return nil }
            return text(r0.subdata(in: o ..< o + min(n, 4096)))
        }
    }

    // MARK: - PDF

    /// Primeira pagina em ~900px de largura — capa do PDF. Pagina em
    /// paisagem e a capa aberta da grafica (contracapa + lombada + capa):
    /// fica so a capa, na faixa direita em proporcao 3:4.
    static func pdfCover(_ path: String) -> Data? {
        #if canImport(PDFKit)
        guard let doc = PDFDocument(url: URL(filePath: path)),
              let page = doc.page(at: 0) else { return nil }
        let bounds = page.bounds(for: .mediaBox)
        guard bounds.width > 0, bounds.height > 0 else { return nil }
        // dimensoes como a pagina aparece: rotacao de 90/270 troca os lados
        // (media box deitada + rotacao 90 = pagina em pe, nao capa aberta)
        let turned = page.rotation % 180 != 0
        let pw = turned ? bounds.height : bounds.width
        let ph = turned ? bounds.width : bounds.height
        // so a capa aberta (contracapa + lombada + capa, ~1,5:1) e recortada;
        // pagina so um pouco mais larga que alta fica inteira
        let landscape = pw >= ph * 1.3
        // paisagem renderiza o dobro: a capa recortada sai com ~800px
        let w: CGFloat = landscape ? 1800 : 900
        // aspecto absurdo (media box estreita e alta) pedia bitmap
        // gigante — teto de altura e de proporcao
        let h = w * ph / pw
        guard h <= w * 4 else { return nil }
        let img = page.thumbnail(of: CGSize(
            width: w, height: min(h, 1600)), for: .mediaBox)
        var rep = img.tiffRepresentation.flatMap { NSBitmapImageRep(data: $0) }
        // ponytail: recorte fixo 3:4 a direita; lombada larga ou capa com
        // outra proporcao fica com uma sobra — detectar a lombada se incomodar
        if landscape, let cg = rep?.cgImage {
            let cw = min(cg.width / 2, cg.height * 3 / 4)
            if let front = cg.cropping(to: CGRect(
                x: cg.width - cw, y: 0, width: cw, height: cg.height)) {
                rep = NSBitmapImageRep(cgImage: front)
            }
        }
        return rep?.representation(using: .png, properties: [:])
        #else
        return nil
        #endif
    }
}

extension LibraryDatabase {
    /// Extrai a capa do arquivo vinculado e registra como versao `book`
    /// na edicao — selecionada automaticamente so se nao houver outra.
    /// Retorna a URL `book://` registrada, ou nil quando nao extrai.
    @discardableResult
    public func extractEditionCover(editionId: Int64) throws -> String? {
        struct Row: FetchableRecord, Decodable {
            var localPath: String; var format: String
        }
        let rows: [Row] = try db.read { d in
            try Row.fetchAll(d, sql: """
                SELECT d.local_path AS localPath, d.format
                FROM downloads d JOIN items i ON i.id = d.item_id
                WHERE i.edition_id = ? AND d.local_path IS NOT NULL
                ORDER BY upper(d.format) = 'PDF', d.id
                """, arguments: [editionId])
            // EPUB/MOBI/CBZ antes do PDF: a imagem de capa do container e a
            // capa; a pagina 1 do PDF pode ser capa aberta ou folha de rosto
        }
        for r in rows {
            guard FileManager.default.fileExists(atPath: r.localPath),
                  let data = BookCoverExtractor.extract(
                      from: r.localPath, format: r.format) else { continue }
            let hash = Insecure.MD5.hash(data: data)
                .map { String(format: "%02x", $0) }.joined()
            let url = "book://cover/\(hash)"
            guard let coverURL = URL(string: url) else { continue }
            try db.write { try CoverStore.put($0, data, coverURL) }
            try addCoverCandidate(editionId, url: url, source: "book")
            return url
        }
        return nil
    }

    /// Capas `book` sem forma de capa (fora as escolhidas a mao). Le so os
    /// primeiros 64 KB de cada blob (as dimensoes ficam no cabecalho): ler
    /// os ~540 MB inteiros segurava a fila do banco e travava as capas da
    /// tela. Cabecalho que nao basta para decidir → confere o blob inteiro,
    /// para nunca marcar uma capa boa como ruim.
    func badBookCovers() throws -> [(editionId: Int64, url: String)] {
        try db.read { d in
            var out: [(editionId: Int64, url: String)] = []
            let rows = try Row.fetchCursor(d, sql: """
                SELECT c.edition_id AS editionId, c.url, substr(b.data, 1, 65536) AS head
                FROM edition_covers c JOIN cover_blobs b ON b.url = c.url
                WHERE c.source = 'book'
                  AND NOT EXISTS (SELECT 1 FROM field_sources fs WHERE fs.subject = 'edition'
                                  AND fs.subject_id = c.edition_id AND fs.field = 'capa'
                                  AND fs.source LIKE '%manual%')
                """)
            // capa escolhida a mao nunca sai, mesmo larga: a escolha e sua
            while let r = try rows.next() {
                let head: Data = r["head"]
                let url: String = r["url"]
                switch BookCoverExtractor.coverShape(head) {
                case .some(true): continue
                case .some(false): out.append((r["editionId"], url))
                case .none:
                    let full = try Data.fetchOne(d, sql: "SELECT data FROM cover_blobs WHERE url = ?", arguments: [url])
                    if !(full.map(BookCoverExtractor.looksLikeCover) ?? true) { out.append((r["editionId"], url)) }
                }
            }
            return out
        }
    }

    /// Remove capas `book` sem forma de capa (logo 400x79, capa aberta)
    /// SO quando a edicao tem outra versao que passa na mesma checagem
    /// (capa do arquivo primeiro). Sem substituta valida a atual fica:
    /// antes saia e a edicao caia num icone 70x70 da loja quando o arquivo
    /// estava ilegivel naquela rodada. Retorna quantas sairam.
    @discardableResult
    public func dropBadBookCovers(_ known: [(editionId: Int64, url: String)]? = nil) throws -> Int {
        let bad = try known ?? badBookCovers()
        guard !bad.isEmpty else { return 0 }
        return try db.write { d in
            var n = 0
            for b in bad {
                let others = try String.fetchAll(d, sql: """
                    SELECT url FROM edition_covers WHERE edition_id=? AND url<>?
                    ORDER BY source = 'book' DESC, selected DESC, rowid
                    """, arguments: [b.editionId, b.url])
                guard let other = try others.first(where: { u in
                    guard let url = URL(string: u), let data = try CoverStore.data(d, url) else { return false }
                    // substituta tem de decodificar de verdade: PNG so com
                    // cabecalho (dimensoes, sem pixels) passava pela forma
                    return BookCoverExtractor.looksLikeCover(data) && CoverStore.isImageFully(data)
                }) else { continue }
                try d.execute(sql: "DELETE FROM edition_covers WHERE edition_id=? AND url=?",
                              arguments: [b.editionId, b.url])
                try d.execute(sql: "DELETE FROM cover_blobs WHERE url=? AND NOT EXISTS (SELECT 1 FROM edition_covers WHERE url=?)",
                              arguments: [b.url, b.url])
                n += 1
                let current = try String.fetchOne(d, sql:
                    "SELECT json_extract(extras,'$.cover') FROM editions WHERE id=?",
                    arguments: [b.editionId])
                guard current == b.url else { continue }
                try d.execute(sql: "UPDATE edition_covers SET selected = (url = ?) WHERE edition_id=?",
                              arguments: [other, b.editionId])
                try d.execute(sql: "UPDATE editions SET extras = json_set(COALESCE(extras,'{}'),'$.cover',?) WHERE id=?",
                              arguments: [other, b.editionId])
            }
            return n
        }
    }

    /// Versao da regra de capa de arquivo (forma de capa, capa aberta de
    /// PDF). Subir quando a regra mudar: o app refaz as capas ruins de novo.
    public static let bookCoverRuleVersion = 2

    /// Conserto automatico, uma vez por versao da regra: capas de arquivo
    /// gravadas pelas regras antigas (logo, capa aberta) sao extraidas de
    /// novo e trocadas SO quando ha substituta valida. Sem rede; copia do
    /// banco antes de mexer. Retorna quantas trocou (nil = ja feito).
    public func repairBookCoversIfNeeded(backupDir: URL) throws -> Int? {
        let key = "repair.bookCovers"
        if (try pref(key, as: Int.self)) ?? 0 >= Self.bookCoverRuleVersion { return nil }
        // uma varredura so: a lista vai pronta para a limpeza
        let badRows = try badBookCovers()
        let bad = Set(badRows.map(\.editionId))
        var n = 0
        if !bad.isEmpty {
            let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "")
            try snapshot(to: backupDir.appendingPathComponent("pre-capas-\(stamp).sqlite"))
            for eid in bad { _ = try autoreleasepool { try extractEditionCover(editionId: eid) } }
            n = try dropBadBookCovers(badRows)
        }
        // marcada mesmo com sobra: o "Completar dados" segue tentando as que
        // nao tinham arquivo legivel agora
        try setPref(key, Self.bookCoverRuleVersion)
        Log.write("covers", "conserto automatico das capas de arquivo: \(bad.count) ruins, \(n) trocadas")
        return n
    }

    /// Extrai capa de TODAS as edições com arquivo vinculado que ainda
    /// não têm candidato `book` — fase do enrichAll. Idempotente: a
    /// query exclui edições já cobertas, então re-rodar não re-renderiza
    /// PDFs nem duplica candidatos. Commit por edição, como o resto do
    /// enrich — um kill no meio não perde o que já saiu.
    public func extractLocalCovers() async throws -> Int {
        // capas de arquivo ruins gravadas antes (logo, capa aberta): extrai
        // de novo PRIMEIRO e so entao troca — a ruim so sai com substituta
        let badRows = try badBookCovers()
        for eid in Set(badRows.map(\.editionId)) {
            _ = try autoreleasepool { try extractEditionCover(editionId: eid) }
            await Task.yield() // nao segura o actor do banco a passada inteira
        }
        let dropped = badRows.isEmpty ? 0 : try dropBadBookCovers(badRows)
        if dropped > 0 { Log.write("enrich", "capas de arquivo sem forma de capa removidas: \(dropped)") }
        let ids: [Int64] = try await db.read { d in
            try Int64.fetchAll(d, sql: """
                SELECT DISTINCT i.edition_id
                FROM items i
                JOIN downloads dn ON dn.item_id = i.id
                WHERE i.edition_id IS NOT NULL
                  AND dn.local_path IS NOT NULL
                  AND NOT EXISTS (SELECT 1 FROM edition_covers c
                                  WHERE c.edition_id = i.edition_id
                                    AND c.source = 'book')
                ORDER BY i.edition_id
                """)
        }
        var n = 0
        for id in ids {
            if Task.isCancelled { break }
            // PDFDocument/thumbnail/TIFF sao autoreleased: sem pool por
            // iteracao, num Task sem runloop, tudo so era solto no FIM
            // do loop — centenas de bitmaps de ~6MB acumulados na RAM
            let got = try autoreleasepool {
                try extractEditionCover(editionId: id)
            }
            if got != nil { n += 1 }
        }
        Log.write("enrich", "extractLocalCovers: \(n)/\(ids.count) capas de arquivo")
        return n
    }
}
