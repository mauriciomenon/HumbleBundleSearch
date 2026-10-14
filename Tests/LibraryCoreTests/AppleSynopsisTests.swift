import Foundation
import Testing
@testable import LibraryCore

private func appleJSON(_ rows: [(String, String, String)]) -> Data {
    let results = rows.map { ["trackName": $0.0, "artistName": $0.1, "description": $0.2, "trackId": 1] as [String: Any] }
    return try! JSONSerialization.data(withJSONObject: ["results": results])
}

private let long = String(repeating: "Sinopse de verdade. ", count: 6)

/// Sinopse do Apple so com titulo identico E autor conhecido em comum.
@Test func appleSynopsisNeedsTitleAndAuthor() {
    let data = appleJSON([
        ("Exam Ref AZ-700 Designing and Implementing Microsoft Azure Networking Solutions", "Charles Pluta", "outro " + long),
        ("Designing and Implementing Microsoft Azure Networking Solutions", "David Okeyode", long),
    ])
    let t = "Designing and Implementing Microsoft Azure Networking Solutions"
    #expect(AppleBooks.pickSynopsis(data, title: t, authors: ["David Okeyode"]) == AppleBooks.stripHTML(long))
    // autor diferente (homonimo): nao pega
    #expect(AppleBooks.pickSynopsis(data, title: t, authors: ["Fulano de Tal"]) == nil)
    // sem autor conhecido: nao arrisca
    #expect(AppleBooks.pickSynopsis(data, title: t, authors: []) == nil)
}

@Test func appleSynopsisTitleAmpersand() {
    let data = appleJSON([("Data Structures & Algorithms in Python", "Robert Lafore, Alan Broder & John Canning", long)])
    #expect(AppleBooks.pickSynopsis(data, title: "Data Structures and Algorithms in Python",
                                    authors: ["John Canning"]) != nil)
    // texto curto demais nao e sinopse
    let short = appleJSON([("Data Structures and Algorithms in Python", "John Canning", "curta")])
    #expect(AppleBooks.pickSynopsis(short, title: "Data Structures and Algorithms in Python",
                                    authors: ["John Canning"]) == nil)
}
