import Foundation
import Testing
import GRDB
@testable import LibraryCore

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    func hit() { lock.lock(); n += 1; lock.unlock() }
    var value: Int { lock.lock(); defer { lock.unlock() }; return n }
}

/// Biblioteca com `n` livros so com titulo (esqueletos).
private func skeletons(_ n: Int) async throws -> LibraryDatabase {
    let lib = try LibraryDatabase()
    let s = try await lib.upsertStore(name: "humble")
    let p = try await lib.upsertPurchase(Purchase(storeId: s, remoteKey: "k", title: "B"))
    for i in 0..<n {
        let id = try await lib.upsertItem(Item(purchaseId: p, remoteName: "Book Number \(i)",
                                               machineName: "m\(i)"))
        _ = try await lib.upsertDownload(Download(itemId: id, format: "pdf"))
    }
    _ = try await lib.createSkeletalEditions()
    return lib
}

/// Fonte fora do ar e erro de rede, nao "falha" (antes caia no catch
/// generico e inflava r.failed).
@Test func enrichMissingCountsUnreachableAsNetError() async throws {
    let lib = try LibraryDatabase()
    let s = try await lib.upsertStore(name: "humble")
    let p = try await lib.upsertPurchase(Purchase(storeId: s, remoteKey: "k", title: "B"))
    _ = try await lib.upsertItem(Item(purchaseId: p, remoteName: "Offline Book", machineName: "o"))
    let r = try await lib.enrichMissing(fetch: { _, _ in throw MetadataSources.Unreachable() },
                                        isbnFetch: { _ in nil })
    #expect(r.netErrors == 1 && r.failed == 0 && r.matched == 0)
}

/// Bloqueio de host para o lote de esqueletos (antes era engolido e cada
/// esqueleto seguinte batia de novo na fonte barrada).
@Test func skeletonUpgradeStopsOnBlockedHost() async throws {
    let lib = try await skeletons(3)
    let calls = Counter()
    let n = try await lib.upgradeSkeletalEditions(
        fetch: { _, _ in
            calls.hit()
            throw RateGate.Blocked(host: "openlibrary.org", until: Date().addingTimeInterval(60))
        },
        isbnFetch: { _ in nil })
    #expect(n == 0)
    #expect(calls.value == 1)
}

/// Sem resposta de nenhuma fonte: o esqueleto NAO entra no registro de
/// "procurado e nao achado" (ficaria dias sem nova chance); sem match de
/// verdade, entra.
@Test func skeletonUpgradeOnlyNotesRealMisses() async throws {
    let lib = try await skeletons(1)
    _ = try await lib.upgradeSkeletalEditions(
        fetch: { _, _ in throw MetadataSources.Unreachable() }, isbnFetch: { _ in nil })
    let afterDown = try await lib.db.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM lookups") }
    #expect(afterDown == 0)
    _ = try await lib.upgradeSkeletalEditions(fetch: { _, _ in nil }, isbnFetch: { _ in nil })
    let afterMiss = try await lib.db.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM lookups") }
    #expect(afterMiss == 1)
}

/// Esqueleto que ja tem ISBN, autor e sinopse sai de pendente sem rede;
/// o que falta algo continua esqueleto.
@Test func completeSkeletonsArePromoted() async throws {
    let lib = try await skeletons(2)
    try await lib.db.write { d in
        let eds = try Row.fetchAll(d, sql: "SELECT id, work_id FROM editions ORDER BY id")
        let (e1, w1): (Int64, Int64) = (eds[0]["id"], eds[0]["work_id"])
        try d.execute(sql: "UPDATE editions SET isbn13='9781593278564' WHERE id=?", arguments: [e1])
        try d.execute(sql: "UPDATE works SET description='Sinopse.' WHERE id=?", arguments: [w1])
        try d.execute(sql: "INSERT INTO authors(name) VALUES('Autor X')")
        try d.execute(sql: "INSERT INTO work_authors(work_id, author_id) VALUES(?, last_insert_rowid())",
                      arguments: [w1])
    }
    #expect(try await lib.promoteCompleteSkeletons() == 1)
    let left = try await lib.db.read { d in
        try Int.fetchOne(d, sql: "SELECT COUNT(*) FROM editions WHERE json_extract(extras,'$.skeleton') = 1")
    }
    #expect(left == 1)
    #expect(try await lib.promoteCompleteSkeletons() == 0)
}
