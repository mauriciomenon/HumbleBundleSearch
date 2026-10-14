import Foundation

/// Sinopses chegam com entidades HTML cruas ("commit&#xa0;to", "&amp;")
/// de varias fontes; decodifica na exibicao (cobre o que ja esta gravado).
public enum HTMLEntities {
    static let named: [String: String] = [
        "amp": "&", "quot": "\"", "apos": "'", "lt": "<", "gt": ">",
        "nbsp": " ", "ndash": "–", "mdash": "—", "hellip": "…",
        "rsquo": "’", "lsquo": "‘", "rdquo": "”", "ldquo": "“",
    ]

    public static func decode(_ s: String) -> String {
        guard s.contains("&") else { return s }
        var out = ""
        var rest = Substring(s)
        while let amp = rest.firstIndex(of: "&") {
            out += rest[..<amp]
            let after = rest[rest.index(after: amp)...]
            guard let semi = after.prefix(10).firstIndex(of: ";") else {
                out += "&"; rest = after; continue
            }
            let name = after[..<semi]
            var rep: String?
            if name.hasPrefix("#x") || name.hasPrefix("#X") {
                rep = UInt32(name.dropFirst(2), radix: 16).flatMap(Unicode.Scalar.init).map { String($0) }
            } else if name.hasPrefix("#") {
                rep = UInt32(name.dropFirst()).flatMap(Unicode.Scalar.init).map { String($0) }
            } else {
                rep = named[String(name)]
            }
            if let rep {
                out += rep == "\u{a0}" ? " " : rep
                rest = after[after.index(after: semi)...]
            } else {
                out += "&"; rest = after
            }
        }
        return out + rest
    }
}
