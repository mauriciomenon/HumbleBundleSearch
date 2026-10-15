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
                        .disabled(model.reportRunning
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
                    // reportRunning, nao isBusy: enrich/import/sync
                    // exibiam "Buscando pagina" sem pagina nenhuma
                    if model.reportRunning {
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
                        StatusChip(text: "COMPLETO \(done)", style: .filled)
                        StatusChip(text: "PENDENTE \(rows.count - done)",
                                   style: .outline)
                    }
                    ListFilterField(model: model)
                    ForEach(rows.filter { ListFilter.matches(model.listFilter, [$0.title]) }) { r in
                        DownloadCheckRowView(row: r)
                    }
                }

                if let rows = model.reportRows {
                    // "Possui (edição não informada)" nao e "mesma edição"
                    let owned = rows.filter { $0.ownedCopies > 0 && !$0.editionMismatch }
                    let unknownEd = owned.filter { $0.edition == nil }.count
                    let sameEd = owned.count - unknownEd
                    let diffEd = rows.filter { $0.editionMismatch }.count
                    let similar = rows.filter { $0.ownedCopies == 0 && $0.similarTitle != nil }.count
                    HStack(spacing: 8) {
                        StatusChip(text: "MESMA EDIÇÃO \(sameEd)",
                                   style: .filled)
                        if unknownEd > 0 {
                            StatusChip(text: "POSSUI \(unknownEd)", style: .filled)
                        }
                        if diffEd > 0 {
                            StatusChip(text: "EDIÇÃO DIFERENTE \(diffEd)",
                                       style: .outline)
                        }
                        StatusChip(text: "PARECIDO \(similar)",
                                   style: .outline)
                        StatusChip(text: "NOVO \(rows.count - owned.count - diffEd - similar)",
                                   style: .plain)
                        Spacer()
                        Picker("Ordenar", selection: $reportSort) {
                            Text("Status").tag(ReportSort.status)
                            Text("Livro").tag(ReportSort.title)
                        }
                        .pickerStyle(.segmented).frame(width: 180)
                    }

                    ListFilterField(model: model)
                    ForEach(sortedRows(rows).filter {
                        ListFilter.matches(model.listFilter, [$0.title, $0.publisher])
                    }) { r in
                        ReportRowView(row: r, onOpenWork: onOpenWork)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
        }
    }

    /// Ordenação do relatório: por status (tenho primeiro) ou título.
    enum ReportSort { case status, title }
    @State private var reportSort: ReportSort = .status

    /// Status agrupa: mesma edição → edição diferente → parecido → novo.
    private func sortedRows(_ rows: [BundleReportRow]) -> [BundleReportRow] {
        func rank(_ r: BundleReportRow) -> Int {
            if r.ownedCopies > 0 { return r.editionMismatch ? 1 : 0 }
            return r.similarTitle != nil ? 2 : 3
        }
        return rows.sorted {
            if reportSort == .status, rank($0) != rank($1) {
                return rank($0) < rank($1)
            }
            return $0.title.localizedCaseInsensitiveCompare($1.title)
                == .orderedAscending
        }
    }
}

/// Chip de status do relatório (MESMA EDIÇÃO / PARECIDO / NOVO).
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
    /// Cores do chip por estado (separadas: no ternario aninhado o
    /// compilador desistia de inferir o tipo).
    private static func chipText(_ state: String) -> AnyShapeStyle {
        switch state {
        case "ok": AnyShapeStyle(Color.black)
        case "sumiu": AnyShapeStyle(Palette.accent)
        default: AnyShapeStyle(.secondary)
        }
    }

    private static func chipFill(_ state: String) -> Color {
        switch state {
        case "ok": Palette.accent
        case "sumiu": Palette.accent.opacity(0.25)
        default: Color.secondary.opacity(0.12)
        }
    }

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
                            .background(Self.chipFill(f.state), in: .capsule)
                            .overlay {
                                if f.state != "ok" {
                                    Capsule().strokeBorder(f.state == "sumiu"
                                        ? Palette.accent
                                        : Color.secondary.opacity(0.5))
                                }
                            }
                            .foregroundStyle(Self.chipText(f.state))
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

/// Uma linha do relatório "devo comprar?" — 3 colunas: status completo
/// à esquerda, dados do livro no meio, links "Abrir: ANO" à direita.
struct ReportRowView: View {
    let row: BundleReportRow
    var onOpenWork: ((Int64) -> Void)? = nil

    /// Status por extenso — "Possui edição diferente (anterior)" etc.
    private var statusText: String {
        if row.ownedCopies > 0 {
            if row.editionMismatch {
                return "Possui edição diferente"
                    + (row.editionDirection.map { " (\($0))" } ?? "")
            }
            // título colado sem edição conhecida: não afirma "mesma"
            if row.edition == nil { return "Possui (edição não informada)" }
            // ×N só conta cópias DESTA edição — a lista abaixo mostra todas
            return "Possui a mesma edição"
                + (row.sameEditionCopies > 1 ? " ×\(row.sameEditionCopies)" : "")
        }
        return row.similarTitle != nil ? "Parecido" : "Novo"
    }

    private var statusColor: Color {
        if row.ownedCopies == 0 { return .secondary }
        return row.editionMismatch ? Palette.accent.opacity(0.7) : Palette.accent
    }

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            // coluna do status — largura fixa pro texto completo
            Text(statusText)
                .font(uiStyle(.callout, weight: .semibold))
                .foregroundStyle(statusColor)
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: 195, alignment: .leading)

            // dados do livro: título, editora
            VStack(alignment: .leading, spacing: 2) {
                // "Modern C++ Programming Cookbook · 3ª ed." — a Humble
                // esconde a edição no machine_name
                Text(row.title + (row.editionHint.map { " · \($0)" } ?? ""))
                    .font(rounded(.callout, weight: .semibold))
                    .lineLimit(2)
                if let p = row.publisher {
                    Text(p).font(uiStyle(.caption)).foregroundStyle(.secondary)
                }
                if let s = row.similarTitle, row.ownedCopies == 0 {
                    Label("Parecido com: \(s)",
                          systemImage: "sparkle.magnifyingglass")
                        .font(uiStyle(.caption)).foregroundStyle(Palette.accent)
                }
                if !row.relatedTitles.isEmpty && row.ownedCopies == 0 {
                    Label("Assunto próximo: "
                          + row.relatedTitles.prefix(3).joined(separator: ", "),
                          systemImage: "books.vertical")
                        .font(uiStyle(.caption)).foregroundStyle(.secondary)
                }
                // QUAL cópia eu tenho — sem isso "edição diferente" não
                // diz nada. Clique abre a obra na biblioteca.
                ForEach(row.owned, id: \.self) { c in
                    Button {
                        if let w = c.workId { onOpenWork?(w) }
                    } label: {
                        Label("Você tem: " + c.name
                              + (c.editionHint.map { " · \($0)" } ?? "")
                              + (c.year.map { " · \($0)" } ?? ""),
                              systemImage: "checkmark.circle")
                    }
                    .buttonStyle(.plain)
                    .font(uiStyle(.caption, weight: .semibold))
                    .foregroundStyle(c.workId == nil ? .secondary : Palette.accent)
                    .disabled(c.workId == nil)
                    .help(c.workId == nil ? "Item ainda sem metadados"
                                          : "Abre na sua biblioteca")
                }
            }

            Spacer(minLength: 8)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background((row.ownedCopies > 0 && !row.editionMismatch
                     ? Palette.accent : .secondary)
            .opacity(0.07), in: .rect(cornerRadius: 10))
    }
}
