import Foundation

/// "Local" da ficha. Uma cidade: mostra a cidade. Lista de cidades (a
/// O'Reilly imprime "Beijing; Boston; Farnham; Sebastopol; Tokyo") nao diz
/// de onde a edicao saiu: mostra o pais da sede da editora; sem editora
/// conhecida, o pais da primeira cidade reconhecida.
public enum PublicationPlace {
    /// Pais da sede (editoras comuns na biblioteca). Chave em minusculas,
    /// casada por "contem" contra o nome normalizado da editora.
    static let publisherHQ: [(String, String)] = [
        ("o'reilly", "EUA"), ("oreilly", "EUA"), ("packt", "Reino Unido"),
        ("no starch", "EUA"), ("manning", "EUA"), ("wiley", "EUA"),
        ("apress", "EUA"), ("pearson", "EUA"), ("addison", "EUA"),
        ("microsoft press", "EUA"), ("cisco press", "EUA"), ("pragmatic", "EUA"),
        ("sams", "EUA"), ("peachpit", "EUA"), ("make", "EUA"), ("crc", "EUA"),
        ("mit press", "EUA"), ("springer", "Alemanha"), ("bpb", "Índia"),
        ("cambridge", "Reino Unido"), ("oxford", "Reino Unido"),
        ("novatec", "Brasil"), ("casa do código", "Brasil"), ("alta books", "Brasil"),
    ]

    static let cityCountry: [String: String] = [
        "sebastopol": "EUA", "boston": "EUA", "new york": "EUA", "san francisco": "EUA",
        "shelter island": "EUA", "hoboken": "EUA", "indianapolis": "EUA",
        "upper saddle river": "EUA", "redmond": "EUA", "raleigh": "EUA",
        "birmingham": "Reino Unido", "farnham": "Reino Unido", "london": "Reino Unido",
        "mumbai": "Índia", "new delhi": "Índia", "berlin": "Alemanha", "heidelberg": "Alemanha",
        "são paulo": "Brasil", "sao paulo": "Brasil", "rio de janeiro": "Brasil",
        "beijing": "China", "tokyo": "Japão",
    ]

    public static func display(place: String?, publisher: String?) -> String? {
        guard let place = place?.trimmingCharacters(in: .whitespacesAndNewlines),
              !place.isEmpty else { return nil }
        let parts = place.split(whereSeparator: { $0 == ";" || $0 == "/" || $0 == "|" })
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let hq = publisher.map { $0.lowercased() }.flatMap { p in
            publisherHQ.first(where: { p.contains($0.0) })?.1 }
        guard parts.count > 1 else {
            // cidade guardada antes da lista inteira: "Beijing [China]" num
            // livro da O'Reilly e so a 1a da lista, nao a origem da edicao
            if let hq, let c = country(of: place), c != hq { return hq }
            return place
        }
        if let hq { return hq }
        return parts.lazy.compactMap(country(of:)).first ?? parts.first
    }

    /// "Sebastopol, CA" / "Beijing [China]" → pais, se a cidade e conhecida.
    static func country(of part: String) -> String? {
        let city = part.split(whereSeparator: { $0 == "," || $0 == "[" }).first
            .map { $0.trimmingCharacters(in: .whitespaces).lowercased() } ?? ""
        return cityCountry[city]
    }
}
