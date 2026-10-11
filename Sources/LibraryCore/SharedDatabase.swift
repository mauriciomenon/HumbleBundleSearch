import Foundation
import GRDB

/// O banco aberto por este processo (app, agente diario ou CLI) — UM
/// ponto de anexacao para tudo que precisa dele fora do actor: capas da
/// UI, arquivo de respostas, bloqueios de host, estado dos jobs.
///
/// Antes cada um tinha o seu `attach` (e parte do estado vivia em
/// arquivos JSON soltos: rate-blocks.json, enrich-status.json,
/// enrich-result.json). Agora o estado de execucao mora em tabelas do
/// proprio banco — um lugar, transacional, coberto pelas copias.
/// Sem banco anexado (testes de unidade) os consumidores degradam para
/// memoria/no-op em vez de tocar arquivos do usuario.
public enum SharedDatabase {
    /// Escrita so no inicio do processo (load/runCLI); unsafe = sem lock.
    nonisolated(unsafe) public private(set) static var queue: DatabaseQueue?

    public static func attach(_ lib: LibraryDatabase) {
        queue = lib.db
        // so o banco real (com arquivo) aposenta os JSON da versao antiga
        // e carrega as opcoes (banco em memoria de teste nao mexe nelas)
        guard lib.path != nil else { return }
        EnrichJob.removeLegacyFiles()
        // HBS_DB = copia de teste: nao pode levar (e apagar) as opcoes
        // antigas da biblioteca real
        let copy = ProcessInfo.processInfo.environment["HBS_DB"] != nil
        do { try PrefStore.shared.attach(lib.db, defaults: copy ? nil : .standard) } catch {
            Log.write("prefs", "opcoes nao carregadas: \(error)")
        }
    }
    static func set(_ q: DatabaseQueue?) { queue = q }
}
