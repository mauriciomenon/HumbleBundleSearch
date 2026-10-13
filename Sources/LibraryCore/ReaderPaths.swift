import Foundation

/// Caminhos que o leitor interno (WKWebView + foliate-js) pode ler:
/// `/book` = o arquivo do livro aberto; qualquer outro = arquivo DENTRO da
/// pasta do foliate-js. Livro com `../` ou caminho absoluto nao sai dela.
public enum ReaderPaths {
    public static func resolve(_ path: String, book: URL, assets: URL) -> URL? {
        if path == "/book" { return book }
        let root = assets.standardizedFileURL.path
        let u = assets.appendingPathComponent(String(path.drop { $0 == "/" })).standardizedFileURL
        return u.path.hasPrefix(root + "/") ? u : nil
    }
}
