import Foundation

/// Agente launchd `com.menon.humblebundlesearch.sync` — roda `--sync` e
/// `--enrich` todo dia 09:00 com o binário do app em execução (qualquer
/// cópia — /Applications ou o repo). Instalação/remoção via Ajustes.
enum SyncAgent {
    static let label = "com.menon.humblebundlesearch.sync"

    static var plistURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/\(label).plist")
    }
    static var logURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/HumbleBundleSearch-sync.log")
    }

    /// Log do agente so legivel pelo usuario (0600): cria se faltar e
    /// corrige o 0644 que o launchd deixa.
    static func protectLog() {
        let p = logURL.path
        if !FileManager.default.fileExists(atPath: p) {
            FileManager.default.createFile(atPath: p, contents: nil, attributes: [.posixPermissions: 0o600])
        } else {
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: p)
        }
    }
    /// Carregado no launchd de verdade, nao "o plist existe": servico
    /// desativado (Itens de Login do macOS / `launchctl disable`) deixava o
    /// plist no lugar, Ajustes mostrava ligado e a rodada nunca acontecia.
    /// Custa um processo: lido ao abrir Ajustes/app, nao a cada render.
    static var installed: Bool {
        FileManager.default.fileExists(atPath: plistURL.path)
            && (try? sh("/bin/launchctl", ["print", service])) != nil
    }

    static func install() throws {
        guard let bin = Bundle.main.executableURL?.path else {
            throw NSError(domain: label, code: 1, userInfo: [
                NSLocalizedDescriptionKey: "binário do app não encontrado"])
        }
        // log do agente nasce 0600 (o launchd criava 0644, legivel por
        // qualquer conta da maquina)
        Self.protectLog()
        // sem bash -c: o path do binario ia cru pro shell — quote/$( )
        // no nome da pasta virava injecao. --daily roda sync+enrich.
        // /usr/bin/env na frente: o macOS prende a launch constraint do
        // agente ao cdhash do 1o programa; o app e ad-hoc e cada
        // reinstalacao troca o cdhash -> 1a rodada morta (14/10, Launch
        // Constraint Violation). env e da Apple e nao muda. A reserva das
        // 09:30 (EnrichJob.claimDaily) cobre se mesmo assim falhar.
        let plist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict>
          <key>Label</key><string>\(label)</string>
          <key>ProgramArguments</key><array>
            <string>/usr/bin/env</string><string>\(bin.xmlEscaped)</string><string>--daily</string>
          </array>
          <key>StartCalendarInterval</key><array>
            <dict><key>Hour</key><integer>9</integer><key>Minute</key><integer>0</integer></dict>
            <dict><key>Hour</key><integer>9</integer><key>Minute</key><integer>30</integer></dict>
          </array>
          <key>StandardOutPath</key><string>\(logURL.path.xmlEscaped)</string>
          <key>StandardErrorPath</key><string>\(logURL.path.xmlEscaped)</string>
        </dict></plist>
        """
        try plist.write(to: plistURL, atomically: true, encoding: .utf8)
        try sh("/bin/launchctl", ["bootout", guiDomain, plistURL.path],
               ignoreFailure: true) // não estava carregado — ok
        do {
            // ligar no Ajustes e pedido explicito: tira o "disabled" que o
            // launchd guarda (senao o bootstrap falha e nada roda)
            try sh("/bin/launchctl", ["enable", service])
            try sh("/bin/launchctl", ["bootstrap", guiDomain, plistURL.path])
        } catch {
            // plist sem servico carregado mentiria "instalado"
            try? FileManager.default.removeItem(at: plistURL)
            throw error
        }
    }

    private static var service: String { "\(guiDomain)/\(label)" }

    static func uninstall() throws {
        try sh("/bin/launchctl", ["bootout", guiDomain, plistURL.path],
               ignoreFailure: true)
        try? FileManager.default.removeItem(at: plistURL)
    }

    private static var guiDomain: String {
        "gui/\(getuid())"
    }

    private static func sh(_ cmd: String, _ args: [String],
                           ignoreFailure: Bool = false) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: cmd)
        p.arguments = args
        let err = Pipe()
        p.standardError = err
        p.standardOutput = FileHandle.nullDevice
        try p.run()
        // le ANTES de esperar: stderr maior que o buffer do pipe (64 KB)
        // travava o launchctl no write e o waitUntilExit nunca voltava
        let errData = err.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        if p.terminationStatus != 0 && !ignoreFailure {
            let msg = String(data: errData, encoding: .utf8) ?? ""
            throw NSError(domain: label, code: Int(p.terminationStatus), userInfo: [
                NSLocalizedDescriptionKey: msg.isEmpty
                    ? "launchctl falhou (\(p.terminationStatus))" : msg])
        }
    }
}

/// Estado do agente para a UI: `installed` chama o launchctl, entao e
/// lido ao abrir, ao voltar ao app (Itens de Login pode ter mudado) e
/// depois de ligar/desligar — nao a cada render.
@MainActor @Observable
final class AgentStatus {
    static let shared = AgentStatus()
    private(set) var on = SyncAgent.installed
    func refresh() { on = SyncAgent.installed }
}

private extension String {
    /// & e < quebrariam o XML do plist.
    var xmlEscaped: String {
        replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }
}
