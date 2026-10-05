import Charts
import SwiftUI
import LibraryCore

struct StatsView: View {
    let stats: LibraryStats?

    private let barGradient = LinearGradient(
        colors: [Palette.accent, Palette.accent.opacity(0.55)],
        startPoint: .top, endPoint: .bottom)

    var body: some View {
        ScrollView {
            if let s = stats {
                VStack(alignment: .leading, spacing: 20) {
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()),
                                        GridItem(.flexible())], spacing: 10) {
                        StatCard(title: "Livros", value: "\(s.totalItems)",
                                 icon: "book.fill", tint: .blue)
                        StatCard(title: "Obras", value: "\(s.totalWorks)",
                                 icon: "square.on.square", tint: .indigo)
                        StatCard(title: "Compras", value: "\(s.totalPurchases)",
                                 icon: "bag.fill", tint: .teal)
                        StatCard(title: "Arquivos", value: "\(s.totalDownloads)",
                                 icon: "doc.fill", tint: .green)
                        StatCard(title: "Tamanho",
                                 value: ByteCountFormatter.string(
                                    fromByteCount: s.totalBytes, countStyle: .file),
                                 icon: "internaldrive.fill", tint: .orange)
                    }

                    SectionCard(title: "Compras por ano", icon: "calendar") {
                        Chart(s.purchasesPerYear, id: \.label) {
                            BarMark(x: .value("Ano", $0.label),
                                    y: .value("Compras", $0.value))
                            .foregroundStyle(barGradient).cornerRadius(4)
                        }
                        .frame(height: 160)
                    }

                    SectionCard(title: "Gasto por ano", icon: "dollarsign.circle") {
                        Chart(s.spendPerYear, id: \.label) {
                            BarMark(x: .value("Ano", $0.label),
                                    y: .value("USD", $0.value))
                            .foregroundStyle(LinearGradient(
                                colors: [.teal, .teal.opacity(0.55)],
                                startPoint: .top, endPoint: .bottom))
                            .cornerRadius(4)
                        }
                        .frame(height: 160)
                    }

                    SectionCard(title: "Livros por editora (top 15)", icon: "building.2") {
                        Chart(s.itemsPerPublisher, id: \.label) {
                            BarMark(x: .value("Livros", $0.value),
                                    y: .value("Editora", $0.label))
                            .foregroundStyle(LinearGradient(
                                colors: [.indigo, .indigo.opacity(0.55)],
                                startPoint: .leading, endPoint: .trailing))
                            .cornerRadius(4)
                        }
                        .frame(height: 340)
                    }

                    SectionCard(title: "Arquivos por formato", icon: "doc.on.doc") {
                        Chart(s.filesPerFormat, id: \.label) {
                            BarMark(x: .value("Formato", $0.label),
                                    y: .value("Arquivos", $0.value))
                            .foregroundStyle(Palette.format($0.label).gradient)
                            .cornerRadius(4)
                        }
                        .frame(height: 160)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
            } else {
                ContentUnavailableView("Sem dados", systemImage: "chart.bar")
            }
        }
    }
}
