import Foundation
import CryptoKit
import Testing
import GRDB
@testable import LibraryCore

private func md5(_ s: String) -> String {
    Insecure.MD5.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined()
}

private func tempDir() throws -> URL {
    let u = FileManager.default.temporaryDirectory
        .appendingPathComponent("hbs-r20org-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
    return u
}

/// Rede falsa: o conteudo de cada URL e o proprio nome do arquivo.
private func fakeFetch() -> FileFetch {
    { url in
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data(url.lastPathComponent.utf8).write(to: tmp)
        return (tmp, HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }
}

/// "Go Book" em 2 bundles (mesmo md5), pdf+epub — como DownloadOrganizeTests.
private func seeded() async throws -> LibraryDatabase {
    let lib = try LibraryDatabase()
    let s = try await lib.upsertStore(name: "humble")
    for (k, key) in ["k1", "k2"].enumerated() {
        let p = try await lib.upsertPurchase(Purchase(storeId: s, remoteKey: key, title: "Bundle \(k)",
                                                      purchasedAt: "2024-0\(k + 1)-01"))
        var it = Item(purchaseId: p, remoteName: "Go Book", machineName: "go",
                      extras: #"{"payee":"O'Reilly Media"}"#)
        it.id = try await lib.upsertItem(it)
        for f in ["pdf", "epub"] {
            let name = "gobook.\(f)"
            _ = try await lib.upsertDownload(Download(
                itemId: it.id!, format: f, sizeBytes: 10,
                url: "https://cdn.humble.com/x/\(name)?t=st=1~exp=4000000000~hmac=z",
                md5: md5(name)))
        }
        var d = EditionDraft(); d.title = "Go Book"; d.authors = ["Ann Lee"]
        d.publisher = "O'Reilly Media"; d.pubDate = "2022"; d.isbn13 = "9781492077213"
        try await lib.apply(d, to: it)
    }
    return lib
}

/// Destino ocupado entre a previa e o aplicar: so aquele arquivo falha, volta
/// pra origem (sem nome oculto .org-), o banco aponta pra origem, nada fica
/// no lote; o outro arquivo do plano e movido normalmente.
@Test func organizeTargetTakenAfterPreviewPutsFileBack() async throws {
    let lib = try await seeded()
    let root = try tempDir()
    defer { try? FileManager.default.removeItem(at: root) }
    let fm = FileManager.default
    _ = try await lib.downloadBooks(DownloadSettings(root: root.path, formats: ["pdf", "epub"]),
                                    fetch: fakeFetch(), refresh: { _ in })
    let plan = try await lib.organizePlan(root: root.path, options: OrganizeOptions())
    #expect(plan.count == 2)
    let m = try #require(plan.first)
    let other = try #require(plan.first { $0.from != m.from })
    let orig = try Data(contentsOf: URL(fileURLWithPath: m.from))
    let otherOrig = try Data(contentsOf: URL(fileURLWithPath: other.from))
    let outside = Data("de fora".utf8)
    try fm.createDirectory(at: URL(fileURLWithPath: m.to).deletingLastPathComponent(),
                           withIntermediateDirectories: true)
    try outside.write(to: URL(fileURLWithPath: m.to))

    let res = try await lib.applyOrganize(plan)

    #expect(res.failures.count == 1, "\(res.failures)")
    #expect(try Data(contentsOf: URL(fileURLWithPath: m.from)) == orig)
    #expect(try Data(contentsOf: URL(fileURLWithPath: m.to)) == outside)
    let paths = try await lib.db.read { d in
        try m.downloadIds.map {
            try String.fetchOne(d, sql: "SELECT local_path FROM downloads WHERE id=?", arguments: [$0])
        }
    }
    #expect(!paths.isEmpty && paths.allSatisfy { $0 == m.from })
    for folder in [root, URL(fileURLWithPath: m.to).deletingLastPathComponent()] {
        let hidden = try fm.contentsOfDirectory(atPath: folder.path).filter { $0.hasPrefix(".org-") }
        #expect(hidden.isEmpty, "\(folder.path): \(hidden)")
    }
    let (failedRows, otherRows) = try await lib.db.read { d in
        (try Int.fetchOne(d, sql: "SELECT count(*) FROM file_moves WHERE to_path=?", arguments: [m.to]),
         try Int.fetchOne(d, sql: "SELECT count(*) FROM file_moves WHERE to_path=? AND batch=?",
                          arguments: [other.to, res.batch]))
    }
    #expect(failedRows == 0)
    #expect(otherRows == 1)
    #expect(try Data(contentsOf: URL(fileURLWithPath: other.to)) == otherOrig)
    #expect(!fm.fileExists(atPath: other.from))
}
