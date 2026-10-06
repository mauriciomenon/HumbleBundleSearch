import SwiftUI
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
                    Text("Ou cole os títulos, um por linha "
                         + "(funciona com qualquer loja — Fanatical, Casa do Código…):")
                        .font(.caption).foregroundStyle(.secondary)
                    TextEditor(text: $model.reportPaste)
                        .font(.callout)
                        .frame(height: 90)
                        .overlay {
                            RoundedRectangle(cornerRadius: 6)
                                .strokeBorder(.quaternary, lineWidth: 1)
                        }
                    if model.isBusy {
                        HStack { ProgressView().controlSize(.small)
                                 Text("Buscando página…").font(.caption)
                                    .foregroundStyle(.secondary) }
                    }
                    if let e = model.reportError {
                        Label(e, systemImage: "exclamationmark.triangle")
                            .font(.caption).foregroundStyle(.red)
                    }
                }

                if let rows = model.reportRows {
                    let owned = rows.filter { $0.ownedCopies > 0 }.count
                    let similar = rows.filter { $0.ownedCopies == 0 && $0.similarTitle != nil }.count
                    HStack(spacing: 8) {
                        chip("TENHO \(owned)", .green)
                        chip("PARECIDO \(similar)", .orange)
                        chip("NOVO \(rows.count - owned - similar)", .blue)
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

    private func chip(_ text: String, _ color: Color) -> some View {
        StatusChip(text: text, color: color)
    }
}

/// Chip de status do relatório (TENHO / PARECIDO / NOVO).
struct StatusChip: View {
    let text: String
    let color: Color
    var body: some View {
        Text(text).font(rounded(.caption, weight: .bold))
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(color.opacity(0.15), in: .capsule)
            .foregroundStyle(color)
    }
}

/// Uma linha do relatório "devo comprar?".
struct ReportRowView: View {
    let row: BundleReportRow
    var onOpenWork: ((Int64) -> Void)? = nil

    private var statusColor: Color {
        row.ownedCopies > 0 ? .green : (row.similarTitle != nil ? .orange : .blue)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top) {
                if row.ownedCopies > 0 {
                    StatusChip(text: row.editionMismatch
                                   ? "TENHO ed. antiga ×\(row.ownedCopies)"
                                   : "TENHO ×\(row.ownedCopies)",
                               color: row.editionMismatch ? .orange : .green)
                } else if row.similarTitle != nil {
                    StatusChip(text: "PARECIDO", color: .orange)
                } else {
                    StatusChip(text: "NOVO", color: .blue)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(row.title)
                        .font(rounded(.callout, weight: .semibold))
                        .lineLimit(2)
                    if let p = row.publisher {
                        Text(p).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            if row.ownedCopies > 0 && !row.myPubDates.isEmpty {
                Text("Suas edições: "
                     + row.myPubDates.map { String($0.prefix(4)) }.joined(separator: ", "))
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let wid = row.ownedWorkIds.first, let onOpenWork {
                Button {
                    onOpenWork(wid)
                } label: {
                    Label("Abrir minha cópia", systemImage: "arrow.right.circle")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.plain).foregroundStyle(.indigo)
                .help("Abre a obra na lista deduplicada")
            }
            if let s = row.similarTitle, row.ownedCopies == 0 {
                Label("Parecido com: \(s)", systemImage: "sparkle.magnifyingglass")
                    .font(.caption).foregroundStyle(.orange)
            }
            if !row.relatedTitles.isEmpty && row.ownedCopies == 0 {
                Label("Assunto próximo: "
                      + row.relatedTitles.prefix(3).joined(separator: ", "),
                      systemImage: "books.vertical")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(statusColor.opacity(0.07), in: .rect(cornerRadius: 10))
    }
}
