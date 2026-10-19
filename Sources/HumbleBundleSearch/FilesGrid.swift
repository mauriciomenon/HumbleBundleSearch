import AppKit
import LibraryCore
import SwiftUI

/// Arquivos de um livro: formato, Revelar, Abrir (leitor do app), Baixar
/// quando falta, "Abrir no app padrão" e tamanho. Mesmo bloco no detalhe
/// do livro e em cada cópia do detalhe da obra (antes a obra nao tinha nada).
struct FilesGrid: View {
    let downloads: [Download]
    var onOpenFormat: ((String) -> Void)? = nil
    var onDownloadFile: ((String) -> Void)? = nil

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
            ForEach(downloads) { dl in
                GridRow {
                    FormatChip(format: dl.format,
                               action: onOpenFormat.map { open in { open(dl.format) } })
                    fileStatusCells(dl)
                    // fora do app so por escolha, longe de Abrir (que
                    // usa o leitor interno), colado no tamanho
                    HStack {
                        Spacer(minLength: 24)
                        if let path = dl.localPath, LocalFileStatus.of(path) == .present,
                           Self.openable(path) {
                            Button("Abrir no app padrão") {
                                NSWorkspace.shared.open(URL(fileURLWithPath: path))
                            }
                            .controlSize(.small).buttonStyle(.borderless)
                            .help("Abre no aplicativo padrão do macOS para este formato")
                        }
                    }
                    .frame(maxWidth: .infinity)
                    Text(dl.sizeBytes.map(bytesText) ?? "")
                    .font(uiStyle(.caption)).foregroundStyle(.secondary)
                    .gridColumnAlignment(.trailing)
                }
            }
        }
    }

    /// Estado do arquivo em 3 colunas da grade (icone · Revelar · Abrir);
    /// aviso de disco/arquivo ausente ocupa as 3.
    @ViewBuilder
    private func fileStatusCells(_ dl: Download) -> some View {
        if let path = dl.localPath,
           case .volumeOffline(let vol) = LocalFileStatus.of(path) {
            // disco externo desplugado: o arquivo existe, so nao abre agora
            Label("disco “\(vol)” desconectado", systemImage: "externaldrive.badge.xmark")
                .font(uiStyle(.caption)).foregroundStyle(.secondary)
                .help("Conecte o disco para abrir: \(path)")
                .gridCellColumns(3)
        } else if let path = dl.localPath, LocalFileStatus.of(path) == .missing {
            Label("arquivo não encontrado", systemImage: "questionmark.folder")
                .font(uiStyle(.caption)).foregroundStyle(Palette.accent)
                .help("Movido ou apagado: \(path). Use \"Vincular arquivos\" para achar de novo.")
                .gridCellColumns(3)
        } else if let path = dl.localPath {
            Image(systemName: "internaldrive")
                .foregroundStyle(Palette.accent)
                .help("No disco: \(path)")
            Button("Revelar") {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
            }
            .controlSize(.small).buttonStyle(.borderless)
            // Abrir = leitor do app (como o chip do formato); o app padrao do
            // macOS fica no botao proprio, a direita (pedido do usuario, 15/10)
            Button("Abrir") {
                if let onOpenFormat { onOpenFormat(dl.format) }
                else if Self.openable(path) { NSWorkspace.shared.open(URL(fileURLWithPath: path)) }
            }
            .controlSize(.small).buttonStyle(.borderless)
            .help(onOpenFormat == nil ? "Abre no aplicativo padrão do macOS" : "Abre no leitor do app")
        } else if let onDownloadFile {
            Button {
                onDownloadFile(dl.format)
            } label: {
                Label("Baixar", systemImage: "arrow.down.circle")
            }
            .controlSize(.small).buttonStyle(.borderless)
            .help("Baixa este arquivo para a pasta de download (Ajustes → Downloads)")
            .gridCellColumns(3)
        } else {
            Color.clear.frame(width: 1, height: 1).gridCellColumns(3)
        }
    }
}

extension FilesGrid {
    /// So abre fora do app arquivo com extensao de livro: um caminho que
    /// apontasse para .app, .command ou executavel sem extensao seria
    /// EXECUTADO pelo NSWorkspace.open (defesa barata; hoje os caminhos ja
    /// vem filtrados por formato na importacao).
    static func openable(_ path: String) -> Bool {
        // sem zip: o Utilitario de Arquivo extrairia um .app sem aviso do
        // Gatekeeper (download nao leva o atributo de quarentena); midia
        // entra, zip/rar/7z/cbr/bin nunca
        FolderImport.formats.union(["azw", "prc", "djvu", "txt",
                                    "mp3", "m4a", "m4b", "flac", "ogg", "wav",
                                    "mp4", "m4v", "mkv", "jpg", "jpeg", "png"])
            .contains((path as NSString).pathExtension.lowercased())
    }
}
