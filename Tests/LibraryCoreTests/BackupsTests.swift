import Foundation
import Testing
@testable import LibraryCore

/// Copias: lista todo tipo, apaga a escolhida com -wal/-shm, nunca apaga
/// fora da pasta de copias (a biblioteca em uso fica fora dela); tipos sem
/// rotacao propria ficam nas 3 mais recentes.
@Test func backupsListDeleteAndPrune() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("hbs-bk-\(UUID().uuidString)")
    let dir = root.appendingPathComponent("backups")
    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }
    func make(_ name: String, age: TimeInterval) throws -> URL {
        let u = dir.appendingPathComponent(name)
        try Data("x".utf8).write(to: u)
        try fm.setAttributes([.modificationDate: Date().addingTimeInterval(-age)], ofItemAtPath: u.path)
        return u
    }
    let daily = try make("library-2026-10-12.sqlite", age: 100)
    try Data().write(to: URL(fileURLWithPath: daily.path + "-wal"))
    for i in 0..<5 { _ = try make("pre-migracao-2026101\(i).sqlite", age: Double(1000 + i)) }

    let all = Backups.list(in: dir)
    #expect(all.count == 6 && all.first?.kind == "Diária")
    #expect(all.filter { $0.kind == "Antes de atualizar o banco" }.count == 5)

    try Backups.delete(daily, in: dir)
    #expect(!fm.fileExists(atPath: daily.path) && !fm.fileExists(atPath: daily.path + "-wal"))

    let live = root.appendingPathComponent("library.sqlite")
    try Data("db".utf8).write(to: live)
    #expect(throws: (any Error).self) { try Backups.delete(live, in: dir) }
    #expect(throws: (any Error).self) {
        try Backups.delete(dir.appendingPathComponent("../library.sqlite"), in: dir)
    }
    #expect(fm.fileExists(atPath: live.path))

    Backups.pruneUnrotated(in: dir)
    let left = Backups.list(in: dir).map(\.url.lastPathComponent)
    #expect(left == ["pre-migracao-20261010.sqlite", "pre-migracao-20261011.sqlite", "pre-migracao-20261012.sqlite"])
}
