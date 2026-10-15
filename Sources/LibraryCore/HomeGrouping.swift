import Foundation

/// Como a Home separa as capas em blocos com titulo (Ajustes → Home).
public enum HomeGroup: String, CaseIterable, Sendable {
    case none, store, publisher, year, rating

    public var title: String {
        switch self {
        case .none: "Sem grupos"
        case .store: "Loja"
        case .publisher: "Editora"
        case .year: "Ano de compra"
        case .rating: "Avaliação"
        }
    }
}

/// Um bloco da Home: titulo e as capas, na ordem escolhida.
public struct HomeSection: Identifiable, Sendable {
    public let id: String
    public let rows: [ItemRow]
}

public enum HomeGrouping {
    /// Separa mantendo a ordem das capas dentro de cada bloco. Blocos: ano
    /// e avaliacao do maior para o menor; loja e editora em ordem alfabetica;
    /// "sem …" sempre no fim. `storeName`/`publisherName` traduzem o nome
    /// cru para o que a tela mostra.
    public static func sections(_ rows: [ItemRow], by group: HomeGroup,
                                storeName: (String) -> String = { $0 },
                                publisherName: (String) -> String = { $0 }) -> [HomeSection] {
        guard group != .none else { return [HomeSection(id: "", rows: rows)] }
        func key(_ r: ItemRow) -> String? {
            switch group {
            case .none: nil
            case .store: r.store.map(storeName)
            case .publisher: r.publisher.map(publisherName)
            case .year: r.purchasedAt.map { String($0.prefix(4)) }
            case .rating: r.rating.map { String(repeating: "★", count: $0) }
            }
        }
        var order: [String] = []
        var buckets: [String: [ItemRow]] = [:]
        var missing: [ItemRow] = []
        for r in rows {
            guard let k = key(r), !k.isEmpty else { missing.append(r); continue }
            if buckets[k] == nil { order.append(k) }
            buckets[k, default: []].append(r)
        }
        switch group {
        case .year, .rating: order.sort(by: >)
        default: order.sort { $0.localizedStandardCompare($1) == .orderedAscending }
        }
        var out = order.map { HomeSection(id: $0, rows: buckets[$0]!) }
        if !missing.isEmpty {
            let label = switch group {
            case .store: "Sem loja"
            case .publisher: "Sem editora"
            case .year: "Sem data"
            default: "Sem avaliação"
            }
            out.append(HomeSection(id: label, rows: missing))
        }
        return out
    }
}
