import SwiftUI
import AppKit
import LibraryCore

/// "Devo comprar este bundle?" — cola URL ou títulos, cruza com a biblioteca.
struct CompareView: View {
    @Bindable var model: LibraryModel
    var onOpenWork: ((Int64) -> Void)? = nil

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                SectionCard(title: "Comparar bundle", icon: "checkmark.rectangle.stack") {
                    HStack {
                        TextField("https://www.humblebundle.com/books/…",
                                  text: $model.reportURL)
                            .textFieldStyle(.roundedBorder)
                        Button("Comparar") {
                            Task { await model.runReport() }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(model.isBusy
                                  || (model.reportURL.isEmpty
                                      && model.reportPaste.isEmpty))
                    }
                    Text("Link de bundle (/books/…) compara com sua "
                         + "biblioteca; link de pedido (/downloads?key=…) "
                         + "confere se você baixou tudo. Ou cole títulos, "
                         + "um por linha (Fanatical, Casa do Código…):")
                        .font(uiStyle(.caption)).foregroundStyle(.secondary)
                    TextEditor(text: $model.reportPaste)
                        .font(uiStyle(.callout))
                        .frame(height: 90)
                        .overlay {
                            RoundedRectangle(cornerRadius: 6)
                                .strokeBorder(.quaternary, lineWidth: 1)
                        }
                    if model.isBusy {
                        HStack { ProgressView().controlSize(.small)
                                 Text("Buscando página…").font(uiStyle(.caption))
                                    .foregroundStyle(.secondary) }
                    }
                    if let e = model.reportError {
                        Label(e, systemImage: "exclamationmark.triangle")
                            .font(uiStyle(.caption)).foregroundStyle(.red)
                    }
                }

                if let rows = model.dlCheckRows {
                    let done = rows.filter { $0.pending.isEmpty }.count
                    HStack(spacing: 8) {
                        chip("COMPLETO \(done)", .filled)
                        chip("PENDENTE \(rows.count - done)", .outline)
                    }
                    ForEach(rows) { r in
                        DownloadCheckRowView(row: r)
                    }
                }

                if let rows = model.reportRows {
                    let owned = rows.filter { $0.ownedCopies > 0 }.count
                    let similar = rows.filter { $0.ownedCopies == 0 && $0.similarTitle != nil }.count
                    HStack(spacing: 8) {
                        chip("TENHO \(owned)", .filled)
                        chip("PARECIDO \(similar)", .outline)
                        chip("NOVO \(rows.count - owned - similar)", .plain)
                    }

                    ForEach(rows) { r in
                        ReportRowView(row: r, onOpenWork: onOpenWork)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
        }
    }

    private func chip(_ text: String, _ style: StatusChip.Style) -> some View {
        StatusChip(text: text, style: style)
    }
}

/// Chip de status do relatório (TENHO / PARECIDO / NOVO).
/// Estado vai na FORMA, não na cor — a lista segue o accent monocromático
/// do tema: cheio = tenho, contorno = atenção, neutro = novo.
struct StatusChip: View {
    enum Style { case filled, outline, plain }
    let text: String
    let style: Style
    var body: some View {
        Text(text).font(rounded(.caption, weight: .bold))
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(style == .filled ? Palette.accent
                        : style == .outline ? Palette.accent.opacity(0.18)
                        : Color.secondary.opacity(0.15), in: .capsule)
            .overlay {
                if style == .outline {
                    Capsule().strokeBorder(Palette.accent.opacity(0.6))
                }
            }
            .foregroundStyle(style == .filled ? .black
                            : style == .outline ? Palette.accent : .secondary)
    }
}

/// Uma linha da conferencia de downloads — titulo + chip por formato.
/// Verde/cheio = arquivo em disco; contorno = falta; vinculo quebrado
/// ("sumiu") destaca em laranja porque o arquivo existia.
struct DownloadCheckRowView: View {
    let row: DownloadCheckRow

    /// Tamanho humano do botao (17,6 MB).
    private static func bytes(_ n: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: n, countStyle: .file)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(row.title)
                .font(rounded(.callout, weight: .semibold)).lineLimit(2)
            HStack(spacing: 6) {
                ForEach(row.formats, id: \.format) { f in
                    Button {
                        // clique num formato baixado revela no Finder
                        if let p = f.localPath, f.onDisk {
                            NSWorkspace.shared.activateFileViewerSelecting(
                                [URL(filePath: p)])
                        }
                    } label: {
                        Text(f.format.uppercased()
                             + (f.sizeBytes.map { " " + Self.bytes($0) }
                                ?? "")
                             + (f.state == "sumiu" ? " ⚠" : ""))
                            .font(uiStyle(.caption, weight: .semibold))
                            .padding(.horizontal, 7).padding(.vertical, 3)
                            .background(f.state == "ok" ? Palette.accent
                                        : f.state == "sumiu"
                                            ? Color.orange.opacity(0.25)
                                        : Color.secondary.opacity(0.12),
                                        in: .capsule)
                            .overlay {
                                if f.state != "ok" {
                                    Capsule().strokeBorder(f.state == "sumiu"
                                        ? Color.orange
                                        : Color.secondary.opacity(0.5))
                                }
                            }
                            .foregroundStyle(f.state == "ok" ? .black
                                             : f.state == "sumiu"
                                                 ? .orange : .secondary)
                    }
                    .buttonStyle(.plain)
                    .help(f.localPath.map { f.onDisk
                          ? "\($0) — clique revela no Finder"
                          : "\($0) — arquivo sumiu do disco" }
                          ?? "não baixado/vinculado")
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background((row.pending.isEmpty ? Palette.accent : .secondary)
            .opacity(0.07), in: .rect(cornerRadius: 10))
    }
}

/// Uma linha do relatório "devo comprar?".
struct ReportRowView: View {
    let row: BundleReportRow
    var onOpenWork: ((Int64) -> Void)? = nil

    private var statusStyle: StatusChip.Style {
        row.ownedCopies > 0 ? .filled : (row.similarTitle != nil ? .outline : .plain)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top) {
                if row.ownedCopies > 0 {
                    StatusChip(text: row.editionMismatch
                                   ? "TENHO ed. antiga ×\(row.ownedCopies)"
                                   : "TENHO ×\(row.ownedCopies)",
                               style: row.editionMismatch ? .outline : .filled)
                } else if row.similarTitle != nil {
                    StatusChip(text: "PARECIDO", style: .outline)
                } else {
                    StatusChip(text: "NOVO", style: .plain)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(row.title)
                        .font(rounded(.callout, weight: .semibold))
                        .lineLimit(2)
                    if let p = row.publisher {
                        Text(p).font(uiStyle(.caption)).foregroundStyle(.secondary)
                    }
                }
            }
            if row.ownedCopies > 0 && !row.myPubDates.isEmpty {
                Text("Suas edições: "
                     + row.myPubDates.map { String($0.prefix(4)) }.joined(separator: ", "))
                    .font(uiStyle(.caption)).foregroundStyle(.secondary)
            }
            if let wid = row.ownedWorkIds.first, let onOpenWork {
                Button {
                    onOpenWork(wid)
                } label: {
                    Label("Abrir minha cópia", systemImage: "arrow.right.circle")
                        .font(uiStyle(.caption, weight: .semibold))
                }
                .buttonStyle(.plain).foregroundStyle(Palette.accent)
                .help("Abre a obra na lista deduplicada")
            }
            if let s = row.similarTitle, row.ownedCopies == 0 {
                Label("Parecido com: \(s)", systemImage: "sparkle.magnifyingglass")
                    .font(uiStyle(.caption)).foregroundStyle(.orange)
            }
            if !row.relatedTitles.isEmpty && row.ownedCopies == 0 {
                Label("Assunto próximo: "
                      + row.relatedTitles.prefix(3).joined(separator: ", "),
                      systemImage: "books.vertical")
                    .font(uiStyle(.caption)).foregroundStyle(.secondary)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background((statusStyle == .filled ? Palette.accent : .secondary)
            .opacity(0.07), in: .rect(cornerRadius: 10))
    }
}
