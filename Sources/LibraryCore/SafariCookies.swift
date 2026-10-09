import Foundation

/// Lê cookies direto do binário do Safari
/// (~/Library/Containers/com.apple.Safari/Data/Library/Cookies/Cookies.binarycookies).
/// Sem prompt de Keychain — arquivo precisa de permissão de leitura (Full Disk Access
/// do host que roda; leitura direta funciona na sessão do usuário).
///
/// Formato "cook": páginas big-endian, registros little-endian.
/// Layout empírico dos campos de string por registro:
///   +16 urlOff, +20 nameOff, +24 pathOff, +28 valueOff, +40 expires(d), +48 created(d)
public enum SafariCookies {
    public static var cookieFileURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(
                "Library/Containers/com.apple.Safari/Data/Library/Cookies/Cookies.binarycookies")
    }

    /// Cookie de sessão do Humble lido do Safari — fonte primária do --sync.
    /// Ponto unico de acesso: desligado em Ajustes, NENHUM caminho (sync,
    /// renovacao apos 401, vinculo de arquivos, agente) le o Safari.
    public static func humbleSession() -> String? {
        guard AutomationPrefs.readSafariSession else { return nil }
        return cookie(named: "_simpleauth_sess", domain: "humblebundle")
    }

    public static func cookie(named name: String, domain: String,
                              file: URL = cookieFileURL) -> String? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        return parse(data, name: name, domain: domain)
    }

    static func parse(_ data: Data, name: String, domain: String) -> String? {
        guard data.count > 8, data.starts(with: Data("cook".utf8)) else { return nil }
        let npages = Int(be32(data, 4))
        var pos = 8 + 4 * npages
        guard pos <= data.count else { return nil }
        var best: (String, Double)? = nil // valor + expiração; pega o mais recente
        for i in 0..<npages {
            let size = Int(be32(data, 8 + 4 * i))
            guard size > 0, pos + size <= data.count else { break }
            let page = data.subdata(in: pos..<(pos + size))
            pos += size
            guard page.count > 8 else { continue }
            let n = Int(le32(page, 4))
            guard n > 0, 8 + 4 * n <= page.count else { continue }
            for j in 0..<n {
                let off = Int(le32(page, 8 + 4 * j))
                guard off + 56 <= page.count else { continue }
                let rec = page.subdata(in: off..<page.count)
                func str(_ o: Int) -> String {
                    guard o < rec.count else { return "" }
                    var e = o
                    while e < rec.count && rec[e] != 0 { e += 1 }
                    return String(data: rec.subdata(in: o..<min(e, rec.count)), encoding: .utf8) ?? ""
                }
                let dom = str(Int(le32(rec, 16)))
                // dominio exato ou subdominio — "x.humblebundle.com" sim,
                // "attackerhumblebundle.com"/"humblebundle.evil.com" nao
                let host = dom.hasPrefix(".") ? String(dom.dropFirst()) : dom
                let ok = host == domain || host.hasSuffix("." + domain)
                    || host == domain + ".com"
                    || host.hasSuffix("." + domain + ".com")
                guard ok, str(Int(le32(rec, 20))) == name else { continue }
                let val = str(Int(le32(rec, 28)))
                let exp = rec.withUnsafeBytes { $0.load(fromByteOffset: 40, as: Double.self) }
                if best == nil || exp > best!.1 { best = (val, exp) }
            }
        }
        return best?.0
    }

    private static func be32(_ d: Data, _ o: Int) -> UInt32 {
        UInt32(d[o]) << 24 | UInt32(d[o+1]) << 16 | UInt32(d[o+2]) << 8 | UInt32(d[o+3])
    }
    private static func le32(_ d: Data, _ o: Int) -> UInt32 {
        UInt32(d[o]) | UInt32(d[o+1]) << 8 | UInt32(d[o+2]) << 16 | UInt32(d[o+3]) << 24
    }
}
