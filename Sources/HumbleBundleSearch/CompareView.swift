import SwiftUI
import LibraryCore

/// "Devo comprar este bundle?" — cola URL ou títulos, cruza com a biblioteca.
struct CompareView: View {
    @Bindable var model: LibraryModel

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
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                statusChip(r)
                                Text(r.title).font(.callout.weight(.medium))
                                if let p = r.publisher {
                                    Text(p).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            if r.ownedCopies > 0 && !r.myPubDates.isEmpty {
                                Text("Suas edições: "
                                     + r.myPubDates.map { String($0.prefix(4)) }
                                        .joined(separator: ", "))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            if let s = r.similarTitle, r.ownedCopies == 0 {
                                Label("Parecido com: \(s)", systemImage: "sparkle.magnifyingglass")
                                    .font(.caption).foregroundStyle(.orange)
                            }
                            if !r.relatedTitles.isEmpty && r.ownedCopies == 0 {
                                Label("Assunto próximo: "
                                      + r.relatedTitles.prefix(3).joined(separator: ", "),
                                      systemImage: "books.vertical")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(statusColor(r).opacity(0.07),
                                    in: .rect(cornerRadius: 10))
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
        }
    }

    private func chip(_ text: String, _ color: Color) -> some View {
        Text(text).font(.caption.weight(.bold))
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(color.opacity(0.15), in: .capsule)
            .foregroundStyle(color)
    }

    private func statusColor(_ r: BundleReportRow) -> Color {
        r.ownedCopies > 0 ? .green : (r.similarTitle != nil ? .orange : .blue)
    }

    @ViewBuilder private func statusChip(_ r: BundleReportRow) -> some View {
        if r.ownedCopies > 0 {
            chip("TENHO ×\(r.ownedCopies)", .green)
        } else if r.similarTitle != nil {
            chip("PARECIDO", .orange)
        } else {
            chip("NOVO", .blue)
        }
    }
}
