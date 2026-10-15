import Testing
@testable import LibraryCore

@Test func canonicalPublisherGroupsBrazilianPublishers() {
    #expect(canonicalPublisher("Novatec Editora") == "Novatec")
    #expect(canonicalPublisher("NOVATEC") == "Novatec")
    #expect(canonicalPublisher("Alta Books") == "Alta Books")
    #expect(canonicalPublisher("Starlin Alta Editora e Consultoria Eireli") == "Alta Books")
    #expect(canonicalPublisher("Editora Casa do Codigo") == "Casa do Código")
    #expect(canonicalPublisher("Bookman Companhia Editora") == "Bookman")
    #expect(canonicalPublisher("Editora Érica") == "Érica")
    #expect(canonicalPublisher("Erica") == "Érica")
    // "erica" dentro de outra palavra nao e a Erica
    #expect(canonicalPublisher("American Chemical Society") == "American Chemical Society")
}

@Test func distributorsAreNotPublisherEvidence() {
    #expect(LibraryDatabase.isDistributor("Ingram Publisher Services"))
    #expect(LibraryDatabase.isDistributor("Walter de Gruyter GmbH"))
    #expect(LibraryDatabase.isDistributor("[distributor] Packt"))
    #expect(!LibraryDatabase.isDistributor("Novatec Editora"))
    #expect(!LibraryDatabase.isDistributor("O'Reilly Media"))
    // distribuidor no resultado: sem conflito, mesmo com outra editora junto
    #expect(!LibraryDatabase.publisherConflicts(payee: "Novatec", publishers: ["Ingram", "Wiley"]))
    #expect(LibraryDatabase.publisherConflicts(payee: "Novatec", publishers: ["Alta Books"]))
}
