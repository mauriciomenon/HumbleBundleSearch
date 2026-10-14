import Testing
@testable import LibraryCore

@Test func publicationPlaceDisplay() {
    // uma cidade: como esta
    #expect(PublicationPlace.display(place: "San Francisco", publisher: "No Starch Press") == "San Francisco")
    // lista: pais da sede da editora (Farnham e UK, mas a O'Reilly e dos EUA)
    #expect(PublicationPlace.display(place: "Beijing; Boston; Farnham; Sebastopol; Tokyo",
                                     publisher: "O'Reilly Media") == "EUA")
    #expect(PublicationPlace.display(place: "Birmingham; Mumbai", publisher: "Packt Publishing") == "Reino Unido")
    // editora desconhecida: pais da primeira cidade reconhecida
    #expect(PublicationPlace.display(place: "Lugar X; London", publisher: "Editora Y") == "Reino Unido")
    #expect(PublicationPlace.display(place: "Lugar X; Lugar Z", publisher: nil) == "Lugar X")
    #expect(PublicationPlace.display(place: "  ", publisher: nil) == nil)
    // dado antigo (so a 1a cidade da lista): Beijing num O'Reilly → EUA
    #expect(PublicationPlace.display(place: "Beijing [China]", publisher: "O'Reilly") == "EUA")
    #expect(PublicationPlace.display(place: "Sebastopol, CA", publisher: "O'Reilly") == "Sebastopol, CA")
}
