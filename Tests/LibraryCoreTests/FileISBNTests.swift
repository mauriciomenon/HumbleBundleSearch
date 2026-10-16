import Foundation
import Testing
@testable import LibraryCore

private func choose(_ text: String, _ format: String = "pdf") -> ISBNChoice {
    LocalMetadata.chooseISBN(LocalMetadata.candidates(inText: text), format: format)
}

/// Packt: fonte propria troca digitos por simbolos no texto extraido.
@Test func readsPacktMangledDigits() {
    let text = """
    Copyright © 2021 Packt Publishing
    Production reference: 1250321
    Published by Packt Publishing Ltd.
    Livery Place, 35 Livery Street, Birmingham B3 2PB, UK.
    ISBN @>?-1-?0056-123-6
    www.packt.com
    """
    let c = LocalMetadata.candidates(inText: text)
    #expect(c.count == 1)
    #expect(c.first?.isbn13 == "9781800561236" && c.first?.valid == true && c.first?.labeled == true)
    let r = LocalMetadata.chooseISBN(c, format: "pdf")
    #expect(r.verdict == .chosen && r.isbn13 == "9781800561236" && r.confidence == .medium)
}

/// O'Reilly: ISBN na URL de errata e solto no fim da pagina de creditos.
@Test func readsOReillyColophon() {
    let text = """
    October 2021: First Edition
    2021-09-22: First Release
    See http://oreilly.com/catalog/errata.csp?isbn=9781492086895 for release details.
    The views expressed in this work are those of the authors.
    978-1-492-08689-5
    [LSI]
    """
    let c = LocalMetadata.candidates(inText: text)
    #expect(c.map(\.isbn13) == ["9781492086895", "9781492086895"])
    #expect(c.map(\.labeled) == [true, false])
    #expect(LocalMetadata.chooseISBN(c, format: "pdf").isbn13 == "9781492086895")
    // impresso + ebook: arquivo digital fica com o ebook
    let r = choose("Print ISBN: 978-1-492-09001-4\nEbook ISBN: 978-1-098-10000-1")
    #expect(r.verdict == .chosen && r.isbn13 == "9781098100001" && r.confidence == .high)
    #expect(r.candidates.map(\.kind) == [.print, .ebook])
}

/// Manning: "Printed in" nao e rotulo; contagem de tiragem nao e ISBN-10.
@Test func readsManningCopyright() {
    let text = """
    ISBN 9781617294136
    Printed in the United States of America
    1 2 3 4 5 6 7 8 9 10 - SP - 24 23 22 21
    """
    let c = LocalMetadata.candidates(inText: text)
    #expect(c.map(\.isbn13) == ["9781617294136"])
    #expect(c.first?.kind == .unknown)
}

/// Wiley: rotulo entre parenteses depois ou antes ("ePDF ISBN"); o
/// formato do arquivo decide.
@Test func readsWileyFormatLabels() {
    let after = """
    ISBN: 978-1-119-80551-9 (hbk)
    ISBN: 978-1-119-80553-3 (ePDF)
    ISBN: 978-1-119-80552-6 (ePub)
    """
    #expect(choose(after, "pdf").isbn13 == "9781119805533")
    #expect(choose(after, "epub").isbn13 == "9781119805526")
    #expect(LocalMetadata.candidates(inText: after).map(\.label) == ["hbk", "epdf", "epub"])
    let before = "Paperback ISBN: 9781119805519\nePDF ISBN: 9781119805533 ePub ISBN: 9781119805526"
    #expect(choose(before, "pdf").isbn13 == "9781119805533")
    #expect(choose(before, "epub").isbn13 == "9781119805526")
    // mobi: nenhum rotulo do formato, ebook generico... aqui so outros formatos digitais: empate
    #expect(choose(before, "mobi").verdict == .conflict)
    // rotulo na linha de cima
    let stacked = "eBook ISBN:\n978-1-098-10000-1\nPrint ISBN:\n978-1-492-09001-4"
    #expect(LocalMetadata.candidates(inText: stacked).map(\.kind) == [.ebook, .print])
}

/// 10 e 13 do mesmo livro contam como um; X no fim; traco tipografico.
@Test func collapsesTenThirteenPairs() {
    let r = choose("ISBN-10: 1800561237\nISBN-13: 978-1-80056-123-6")
    #expect(r.verdict == .chosen && r.isbn13 == "9781800561236" && r.candidates.count == 2)
    #expect(r.candidates.map(\.original) == ["1800561237", "9781800561236"])
    let x = LocalMetadata.candidates(inText: "ISBN 1-79313-412-X")
    #expect(x.first?.valid == true && x.first?.original == "179313412X")
    #expect(x.first?.isbn13 == LibraryDatabase.isbn13Of10("179313412X"))
    #expect(choose("ISBN 978\u{2013}1\u{2013}492\u{2013}08689\u{2013}5").isbn13 == "9781492086895")
}

/// Erro reconhecido: checksum invalido nunca e escolhido; dois livros
/// com o mesmo peso = conflito; numero solto = confianca baixa.
@Test func reportsInvalidConflictAndLowConfidence() {
    let bad = choose("ISBN 978-1-492-08689-0")
    #expect(bad.verdict == .invalid && bad.isbn13 == nil && bad.candidates.first?.valid == false)
    let mixed = choose("ISBN 978-1-492-08689-0\nISBN 978-1-617-29413-6")
    #expect(mixed.verdict == .chosen && mixed.isbn13 == "9781617294136")
    let conflict = choose("ISBN 978-1-492-08689-5\nISBN 978-1-492-09001-4")
    #expect(conflict.verdict == .conflict && conflict.isbn13 == nil)
    let loose = choose("Tel 978-1-492-08689-5")
    #expect(loose.verdict == .chosen && loose.confidence == .low)
    var m = LocalBookMeta()
    m.isbnChoice = loose
    #expect(m.isbn == nil)   // solto nao vira ISBN gravado
    // so impresso: fica com ele
    #expect(choose("Paperback ISBN: 978-1-492-08689-5", "epub").isbn13 == "9781492086895")
    #expect(choose("nada aqui").verdict == .none)
}

/// ISBN entre parenteses logo depois de outro: o rotulo "depois" engolia o
/// segundo e o recorte "antes" saia com comprimento negativo (crash).
@Test func isbnInsideParenthesisAfterAnotherDoesNotCrash() {
    let c = LocalMetadata.candidates(inText: "ISBN 9781119805533 (9781492086895)")
    #expect(c.map(\.isbn13) == ["9781119805533", "9781492086895"])
}
