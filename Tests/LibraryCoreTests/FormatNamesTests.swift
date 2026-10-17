import Testing
@testable import LibraryCore

/// Rotulo de formato na tela: numero interno some e rotulos crus do Humble
/// viram portugues (inventario visual 16/10).
@Test func formatDisplayNames() {
    #expect(LibraryDatabase.formatDisplayName("pdf") == "PDF")
    #expect(LibraryDatabase.formatDisplayName("pdf 2") == "PDF")
    #expect(LibraryDatabase.formatDisplayName("EPUB") == "EPUB")
    #expect(LibraryDatabase.formatDisplayName("supplement") == "Suplemento")
    #expect(LibraryDatabase.formatDisplayName("installer") == "Instalador")
    #expect(LibraryDatabase.formatDisplayName("download") == "Arquivo")
}
