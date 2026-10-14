import Testing
@testable import LibraryCore

@Test func helpMarkdownBlocks() {
    let md = """
    # Ajuda

    Linha um
    linha dois.

    ## Seção
    - item **um**
      continua
    - item dois
    """
    #expect(HelpMarkdown.blocks(md) == [
        .title("Ajuda"),
        .paragraph("Linha um linha dois."),
        .heading("Seção"),
        .bullet("item **um** continua"),
        .bullet("item dois"),
    ])
}
