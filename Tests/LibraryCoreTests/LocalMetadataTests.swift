import Foundation
import Testing
@testable import LibraryCore

/// OPF da editora: autor so com papel de autor (EPUB2 opf:role e EPUB3
/// refines), sinopse sem HTML, ISBN do identificador validado.
@Test func parsesOPFMetadata() {
    let epub3 = """
    <package xmlns="http://www.idpf.org/2007/opf" version="3.0">
    <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
      <dc:title>Software Architecture: The Hard Parts</dc:title>
      <dc:creator id="c1">Neal Ford</dc:creator>
      <meta refines="#c1" property="role">aut</meta>
      <dc:creator id="c2">Mark Richards</dc:creator>
      <dc:creator id="c3">Jane Editor</dc:creator>
      <meta refines="#c3" property="role">edt</meta>
      <dc:publisher>O'Reilly Media, Inc.</dc:publisher>
      <dc:date>2021-09-23</dc:date>
      <dc:language>en</dc:language>
      <dc:identifier id="pub-id">urn:isbn:9781492086895</dc:identifier>
      <dc:description>&lt;p&gt;There are no easy decisions in software architecture. Instead, there are many hard parts.&lt;/p&gt;</dc:description>
    </metadata></package>
    """
    let m = LocalMetadata.parseOPF(Data(epub3.utf8))
    #expect(m.title == "Software Architecture: The Hard Parts")
    #expect(m.authors == ["Neal Ford", "Mark Richards"])
    #expect(m.publisher == "O'Reilly Media, Inc.")
    #expect(m.date == "2021-09-23" && m.language == "en")
    #expect(m.isbn == "9781492086895")
    #expect(m.description == "There are no easy decisions in software architecture. Instead, there are many hard parts.")

    let epub2 = """
    <package xmlns="http://www.idpf.org/2007/opf" xmlns:opf="http://www.idpf.org/2007/opf"><metadata
      xmlns:dc="http://purl.org/dc/elements/1.1/">
      <dc:title>Unknown</dc:title>
      <dc:creator opf:role="ill">Some Illustrator</dc:creator>
      <dc:creator opf:role="aut">Ann Lee</dc:creator>
      <dc:identifier>0596007124</dc:identifier>
      <dc:identifier>calibre:123</dc:identifier>
    </metadata></package>
    """
    let m2 = LocalMetadata.parseOPF(Data(epub2.utf8))
    #expect(m2.title == nil)                  // "Unknown" nao e titulo
    #expect(m2.authors == ["Ann Lee"])
    #expect(m2.isbn == "9780596007126")       // ISBN-10 vira 13
}

/// Limpezas medidas numa copia do banco real: autores juntos num campo,
/// tratamento, sufixo de edicao no titulo, subtitulo repetido.
@Test func cleansFileMetadata() {
    #expect(LocalMetadata.splitAuthors("Matt Richardson, Shawn Wallace, and Wolfram Donat")
            == ["Matt Richardson", "Shawn Wallace", "Wolfram Donat"])
    #expect(LocalMetadata.splitAuthors("Anthony Molinaro and Robert de Graaf") == ["Anthony Molinaro", "Robert de Graaf"])
    #expect(LocalMetadata.splitAuthors("Christian Adell | Jeffrey Kala | Karim Okasha").count == 3)
    #expect(LocalMetadata.splitAuthors("Mr. Kaiwan N. Billimoria") == ["Kaiwan N. Billimoria"])
    #expect(LocalMetadata.splitAuthors("Shotts, William") == ["Shotts, William"]) // sobrenome, nome
    #expect(LocalMetadata.cleanTitle("Mastering Palo Alto Networks_Third Edition") == "Mastering Palo Alto Networks")
    #expect(LocalMetadata.cleanTitle("The Linux Command Line, 2nd Edition") == "The Linux Command Line")
    #expect(LocalMetadata.cleanTitle("Mastering Embedded Linux Programming - Third Edition")
            == "Mastering Embedded Linux Programming")
    #expect(LocalMetadata.cleanTitle("Mastering Embedded Linux Programming Third Edition")
            == "Mastering Embedded Linux Programming")
    #expect(LocalMetadata.cleanTitle("Docker: Up & Running") == "Docker: Up & Running")
    #expect(LocalMetadata.cleanTitle("The Second Edition") == "The Second Edition") // sobraria 1 palavra
    #expect(LibraryDatabase.titleWithoutSubtitle("Penetration Testing: A Hands-On Introduction to Hacking",
                                                 subtitle: "A Hands-on Introduction to Hacking") == "Penetration Testing")
    #expect(LibraryDatabase.titleWithoutSubtitle("Docker: Up & Running", subtitle: nil) == "Docker: Up & Running")
}

/// ISBN impresso no PDF: so com o rotulo, checksum valido; dois ISBNs
/// diferentes (impresso + ebook) = nenhum escolhido.
@Test func findsISBNsInText() {
    #expect(LocalMetadata.isbns(inText: "Copyright 2021\nISBN: 978-1-492-08689-5\n[LSI]") == ["9781492086895"])
    #expect(LocalMetadata.isbns(inText: "ISBN-10 0-596-00712-4") == ["9780596007126"])
    #expect(LocalMetadata.isbns(inText: "Tel 978-1-492-08689-5").isEmpty) // sem rotulo
    #expect(LocalMetadata.isbns(inText: "ISBN 978-1-492-08689-0").isEmpty) // checksum errado
    var m = LocalBookMeta()
    m.isbns = LocalMetadata.isbns(inText: "Print ISBN: 978-1-492-08689-5\nEbook ISBN: 978-1-4920-8681-9")
    #expect(m.isbns.count == 2 && m.isbn == nil)
}
