import Foundation
import Testing
@testable import LibraryCore

/// O leitor so entrega o livro aberto e arquivos da pasta do foliate-js —
/// um EPUB pedindo ../../ nao le o resto do disco.
@Test func readerPathsStayInsideAssets() {
    let assets = URL(fileURLWithPath: "/App/Resources/foliate")
    let book = URL(fileURLWithPath: "/Users/x/livro.epub")
    #expect(ReaderPaths.resolve("/book", book: book, assets: assets) == book)
    #expect(ReaderPaths.resolve("/view.js", book: book, assets: assets)?.path == "/App/Resources/foliate/view.js")
    #expect(ReaderPaths.resolve("/vendor/zip.js", book: book, assets: assets)?.path
            == "/App/Resources/foliate/vendor/zip.js")
    #expect(ReaderPaths.resolve("/../../etc/passwd", book: book, assets: assets) == nil)
    #expect(ReaderPaths.resolve("/vendor/../../foliate2/x.js", book: book, assets: assets) == nil)
    #expect(ReaderPaths.resolve("/", book: book, assets: assets) == nil)
}
