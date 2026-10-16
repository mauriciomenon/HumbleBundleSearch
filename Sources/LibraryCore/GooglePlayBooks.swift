import Foundation

/// Biblioteca do Google Play Livros pela API oficial (Books API v1,
/// mylibrary). Livros da loja tem DRM; os enviados pelo usuario nao, mas o
/// link de download so funciona no app do Google — nenhum vira download.
public enum GooglePlayBooks {
    /// Estantes fixas (developers.google.com/books/docs/v1/using#ids,
    /// conferido em 15/10/2026): 7 = "My eBooks" (comprados + enviados),
    /// 1 = "Purchased". Mesmo volume nas duas = um livro so.
    static let shelves = [7, 1]
    /// books.googleapis.com (raiz oficial da API): host proprio no RateGate,
    /// entao um 403 aqui nao barra o enriquecimento (www.googleapis.com) e
    /// desligar o Google em Metadados nao desliga a sincronizacao.
    static let base = "https://books.googleapis.com/books/v1/mylibrary/bookshelves/"
    static let pageSize = 40 // maximo da API

    struct Page: Decodable {
        var totalItems: Int?
        var items: [Volume]?
    }

    struct Volume: Decodable {
        var id: String
        var volumeInfo: Info?
        var userInfo: UserInfo?

        struct Info: Decodable {
            var title: String?
            var subtitle: String?
            var authors: [String]?
            var publisher: String?
            var publishedDate: String?
            var description: String?
            var pageCount: Int?
            var language: String?
            var categories: [String]?
            var industryIdentifiers: [Identifier]?
            var imageLinks: [String: String]?
        }
        struct Identifier: Decodable { var type: String?; var identifier: String? }
        struct UserInfo: Decodable {
            var acquiredTime: String?
            var updated: String?
            var isUploaded: Bool?
        }
    }

    /// Capa do Google em https, maior (zoom=3) e sem "pagina dobrada".
    static func cover(_ s: String?) -> String? {
        s?.replacingOccurrences(of: "http://", with: "https://")
            .replacingOccurrences(of: "zoom=1", with: "zoom=3")
            .replacingOccurrences(of: "&edge=curl", with: "")
    }

    static func book(_ v: Volume) -> PlatformBook? {
        guard let info = v.volumeInfo, let title = info.title?.trimmingCharacters(in: .whitespaces),
              !title.isEmpty, !v.id.isEmpty else { return nil }
        var b = PlatformBook(key: "googleplay:" + v.id, title: title)
        b.subtitle = info.subtitle
        b.authors = info.authors ?? []
        b.publisher = info.publisher
        b.pubDate = info.publishedDate
        b.description = info.description
        b.pages = info.pageCount
        b.language = info.language
        b.genre = info.categories?.first
        let ids = info.industryIdentifiers ?? []
        b.isbns = ids.filter { $0.type == "ISBN_13" || $0.type == "ISBN_10" }.compactMap(\.identifier)
        b.isbn = ids.first { $0.type == "ISBN_13" }?.identifier ?? ids.first { $0.type == "ISBN_10" }?.identifier
        b.cover = cover(info.imageLinks?["thumbnail"] ?? info.imageLinks?["smallThumbnail"])
        b.purchasedAt = v.userInfo?.acquiredTime ?? v.userInfo?.updated
        return b
    }

    /// Uma pagina da resposta → livros + total anunciado.
    static func parsePage(_ data: Data) throws -> (books: [PlatformBook], count: Int, total: Int?) {
        let p = try JSONDecoder().decode(Page.self, from: data)
        let items = p.items ?? []
        return (items.compactMap(book), items.count, p.totalItems)
    }

    /// Le as estantes paginando; `fetch` devolve o corpo (testes trocam).
    /// Estante 1 ausente (erro HTTP) nao derruba a 7.
    static func fetchAll(_ fetch: (URL) async throws -> Data) async throws -> [PlatformBook] {
        var seen: [String: PlatformBook] = [:]
        var order: [String] = []
        for shelf in shelves {
            var start = 0
            do {
                // teto de paginas: API que nunca esvazia nao vira laco infinito
                var done = false
                for _ in 0..<250 {
                    let url = URL(string: "\(base)\(shelf)/volumes?maxResults=\(pageSize)&startIndex=\(start)")!
                    let page = try parsePage(try await fetch(url))
                    for b in page.books where seen[b.key] == nil { seen[b.key] = b; order.append(b.key) }
                    start += page.count
                    if page.count == 0 || start >= (page.total ?? .max) { done = true; break }
                }
                // biblioteca maior que o teto ficava truncada sem aviso
                if !done { Log.write("googleplay", "estante \(shelf): parou no teto de 250 páginas (\(start) livros)") }
            } catch let e as RateGate.HTTPStatus where shelf != shelves[0] && e.code != 401 {
                Log.write("googleplay", "estante \(shelf) indisponível (HTTP \(e.code))")
            }
        }
        return order.compactMap { seen[$0] }
    }

    /// Sincroniza com o refresh token guardado (app e --sync-googleplay).
    public static func sync(into db: LibraryDatabase) async throws -> LibraryDatabase.PlatformResult {
        let token = try await GoogleOAuth.accessToken()
        let books: [PlatformBook]
        do {
            books = try await fetchAll { url in
                var req = URLRequest(url: url)
                req.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
                // biblioteca pessoal nao vai pro arquivo de respostas (e mudaria)
                req.setValue("1", forHTTPHeaderField: RateGate.noArchiveHeader)
                return try await RateGate.shared.data(for: req).0
            }
        } catch let e as RateGate.HTTPStatus where e.code == 401 {
            throw GoogleOAuth.Failure.revoked
        } catch let e as RateGate.Blocked {
            throw GoogleOAuth.Failure.server("acesso recusado (cota, ou Books API não ativada no projeto). "
                + "Tente de novo depois de \(e.until.formatted(date: .omitted, time: .shortened)).")
        }
        return try await db.importPlatform(.googleplay, books)
    }
}
