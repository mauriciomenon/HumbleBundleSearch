import Charts
import SwiftUI
import LibraryCore

struct StatsView: View {
    let stats: LibraryStats?

    var body: some View {
        ScrollView {
            if let s = stats {
                VStack(alignment: .leading, spacing: 24) {
                    Text("\(s.totalItems) livros · \(s.totalWorks) obras · "
                         + "\(s.totalPurchases) compras · \(s.totalDownloads) arquivos · "
                         + ByteCountFormatter.string(fromByteCount: s.totalBytes, countStyle: .file))
                        .font(.headline)

                    GroupBox("Compras por ano") {
                        Chart(s.purchasesPerYear, id: \.label) {
                            BarMark(x: .value("Ano", $0.label), y: .value("Compras", $0.value))
                        }
                        .frame(height: 160)
                    }

                    GroupBox("Gasto por ano (USD)") {
                        Chart(s.spendPerYear, id: \.label) {
                            BarMark(x: .value("Ano", $0.label), y: .value("USD", $0.value))
                        }
                        .frame(height: 160)
                    }

                    GroupBox("Livros por editora (top 15)") {
                        Chart(s.itemsPerPublisher, id: \.label) {
                            BarMark(x: .value("Livros", $0.value), y: .value("Editora", $0.label))
                        }
                        .frame(height: 320)
                    }

                    GroupBox("Arquivos por formato") {
                        Chart(s.filesPerFormat, id: \.label) {
                            BarMark(x: .value("Formato", $0.label), y: .value("Arquivos", $0.value))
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
