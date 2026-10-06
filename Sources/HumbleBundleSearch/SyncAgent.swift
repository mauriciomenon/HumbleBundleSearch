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
    static var installed: Bool {
        FileManager.default.fileExists(atPath: plistURL.path)
    }

    static func install() throws {
        guard let bin = Bundle.main.executableURL?.path else {
            throw NSError(domain: label, code: 1, userInfo: [
                NSLocalizedDescriptionKey: "binário do app não encontrado"])
        }
        // sem bash -c: o path do binario ia cru pro shell — quote/$( )
        // no nome da pasta virava injecao. --daily roda sync+enrich.
        let plist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict>
          <key>Label</key><string>\(label)</string>
          <key>ProgramArguments</key><array>
            <string>\(bin.xmlEscaped)</string><string>--daily</string>
          </array>
          <key>StartCalendarInterval</key><dict>
            <key>Hour</key><integer>9</integer><key>Minute</key><integer>0</integer>
          </dict>
          <key>StandardOutPath</key><string>\(logURL.path.xmlEscaped)</string>
          <key>StandardErrorPath</key><string>\(logURL.path.xmlEscaped)</string>
        </dict></plist>
        """
        try plist.write(to: plistURL, atomically: true, encoding: .utf8)
        try sh("/bin/launchctl", ["bootout", guiDomain, plistURL.path],
               ignoreFailure: true) // não estava carregado — ok
        try sh("/bin/launchctl", ["bootstrap", guiDomain, plistURL.path])
    }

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
        try p.run()
        p.waitUntilExit()
        if p.terminationStatus != 0 && !ignoreFailure {
            let msg = String(data: err.fileHandleForReading.readDataToEndOfFile(),
                             encoding: .utf8) ?? ""
            throw NSError(domain: label, code: Int(p.terminationStatus), userInfo: [
                NSLocalizedDescriptionKey: msg.isEmpty
                    ? "launchctl falhou (\(p.terminationStatus))" : msg])
        }
    }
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
