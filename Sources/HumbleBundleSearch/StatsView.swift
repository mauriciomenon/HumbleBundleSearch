import Charts
import SwiftUI
import LibraryCore

/// Filtro disparado ao clicar numa barra — a view-mãe aplica na biblioteca.
enum StatFilter {
    case year(String), pubYear(String), publisher(String), author(String)
    case format(String), store(String)
}

/// Paleta categórica: vizinhos nunca repetem; índice estável = mesma
/// categoria sempre com a mesma cor entre os gráficos.
private let categorical: [Color] = [
    .indigo, .pink, .teal, .purple, .mint, .orange,
    .cyan, .green, .blue, .red, .yellow, .brown,
]

/// Hover + clique num gráfico de barras de StatPoint.
/// `axis: .x` = barras verticais (categoria no eixo x), `.y` = horizontais.
private struct BarInteract: ViewModifier {
    enum Ax { case x, y }
    let axis: Ax
    let points: [StatPoint]
    @Binding var hover: StatPoint?
    var onSelect: (StatPoint) -> Void = { _ in }

    func body(content: Content) -> some View {
        content.chartOverlay { proxy in
            GeometryReader { geo in
                Rectangle().fill(.clear).contentShape(Rectangle())
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let loc): hover = hit(loc, geo, proxy)
                        case .ended: hover = nil
                        }
                    }
                    .onTapGesture { loc in
                        if let p = hit(loc, geo, proxy) { onSelect(p) }
                    }
            }
        }
    }

    private func hit(_ loc: CGPoint, _ geo: GeometryProxy,
                     _ proxy: ChartProxy) -> StatPoint? {
        guard let anchor = proxy.plotFrame else { return nil }
        let plot = geo[anchor]
        let rel = CGPoint(x: loc.x - plot.origin.x, y: loc.y - plot.origin.y)
        let label: String? = axis == .x
            ? proxy.value(atX: rel.x, as: String.self)
            : proxy.value(atY: rel.y, as: String.self)
        return label.flatMap { l in points.first { $0.label == l } }
    }
}

/// Marca de referência + tooltip do ponto sob o mouse.
private struct HoverMark: ChartContent {
    let point: StatPoint
    let axis: BarInteract.Ax
    let money: Bool
    var body: some ChartContent {
        let m = axis == .x
            ? RuleMark(x: .value("h", point.label))
            : RuleMark(y: .value("h", point.label))
        m.foregroundStyle(.secondary.opacity(0.6)).lineStyle(.init(lineWidth: 1, dash: [3]))
            .annotation(position: .top, overflowResolution: .init(x: .fit, y: .fit)) {
                Text("\(point.label): \(formatted)")
                    .font(rounded(.caption2, weight: .bold))
                    .padding(.horizontal, 7).padding(.vertical, 3)
                    .background(.regularMaterial, in: .capsule)
            }
    }
    private var formatted: String {
        if money {
            // label "2020 BRL" — a moeda viaja no sufixo do rótulo
            let cur = point.label.count > 5
                ? String(point.label.suffix(3)) : "USD"
            return point.value.formatted(
                .currency(code: cur).precision(.fractionLength(0)))
        }
        return point.value == point.value.rounded()
            ? "\(Int(point.value))" : point.value.formatted(.number.precision(.fractionLength(1)))
    }
}

/// Conteúdo das estatísticas (sem ScrollView — renderizável headless).
struct StatsContent: View {
    let stats: LibraryStats
    var onFilter: ((StatFilter) -> Void)? = nil

    @State private var hover: StatPoint?

    private func grad(_ c: Color, _ axis: BarInteract.Ax = .x) -> LinearGradient {
        LinearGradient(colors: [c, c.opacity(0.55)],
                       startPoint: axis == .x ? .top : .leading,
                       endPoint: axis == .x ? .bottom : .trailing)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()),
                                GridItem(.flexible())], spacing: 10) {
                StatCard(title: "Livros", value: "\(stats.totalItems)",
                         icon: "book.fill", tint: .blue)
                StatCard(title: "Obras", value: "\(stats.totalWorks)",
                         icon: "square.on.square", tint: .indigo)
                StatCard(title: "Compras", value: "\(stats.totalPurchases)",
                         icon: "bag.fill", tint: .teal)
                StatCard(title: "Arquivos", value: "\(stats.totalDownloads)",
                         icon: "doc.fill", tint: .green)
                StatCard(title: "Tamanho",
                         value: ByteCountFormatter.string(
                            fromByteCount: stats.totalBytes, countStyle: .file),
                         icon: "internaldrive.fill", tint: .orange)
                StatCard(title: "Sem sinopse",
                         value: "\(stats.worksWithoutDescription)",
                         icon: "text.alignleft", tint: .secondary)
            }

            chartsRow(
                SectionCard(title: "Compras por ano — clique filtra",
                            icon: "calendar") {
                    yearChart(stats.purchasesPerYear, color: .orange) {
                        onFilter?(.year($0.label))
                    }
                },
                SectionCard(title: "Gasto por ano — clique filtra",
                            icon: "dollarsign.circle") {
                    yearChart(stats.spendPerYear, color: .teal, money: true) {
                        // label pode ser "2020 BRL" — o filtro é o ano
                        onFilter?(.year(String($0.label.prefix(4))))
                    }
                })

            if !stats.editionsPerPubYear.isEmpty {
                SectionCard(title: "Edições por ano de publicação — clique filtra",
                            icon: "books.vertical") {
                    yearChart(stats.editionsPerPubYear, color: .purple) {
                        onFilter?(.pubYear($0.label))
                    }
                }
            }

            chartsRow(
                SectionCard(title: "Autores (top 12) — clique filtra",
                            icon: "person.2") {
                    catChart(stats.itemsPerAuthor, height: 280) {
                        onFilter?(.author($0.label))
                    }
                },
                SectionCard(title: "Livros por editora (top 15) — clique filtra",
                            icon: "building.2") {
                    catChart(stats.itemsPerPublisher, height: 280) {
                        onFilter?(.publisher($0.label))
                    }
                })

            chartsRow(
                SectionCard(title: "Arquivos por formato — clique filtra",
                            icon: "doc.on.doc") {
                    Chart {
                        ForEach(stats.filesPerFormat.indices, id: \.self) { i in
                            let p = stats.filesPerFormat[i]
                            BarMark(x: .value("Formato", p.label),
                                    y: .value("Arquivos", p.value))
                            .foregroundStyle(grad(Palette.format(p.label)))
                            .cornerRadius(4)
                        }
                        if let h = hover { HoverMark(point: h, axis: .x, money: false) }
                    }
                    .frame(height: 160)
                    .modifier(BarInteract(axis: .x, points: stats.filesPerFormat,
                                          hover: $hover) { onFilter?(.format($0.label)) })
                },
                SectionCard(title: "Livros por loja — clique filtra",
                            icon: "storefront") {
                    catChart(stats.itemsPerStore, height: 160) {
                        onFilter?(.store($0.label))
                    }
                })
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // lado a lado quando houver largura (stats ocupa a área inteira)
    @ViewBuilder
    private func chartsRow<A: View, B: View>(_ a: A, _ b: B) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 16) {
                a.frame(maxWidth: .infinity); b.frame(maxWidth: .infinity)
            }
            VStack(alignment: .leading, spacing: 20) { a; b }
        }
    }

    /// Barras verticais por ano — um matiz por métrica, hover mostra valor,
    /// clique aplica o filtro correspondente na biblioteca.
    private func yearChart(_ points: [StatPoint], color: Color,
                           money: Bool = false,
                           onSelect: @escaping (StatPoint) -> Void) -> some View {
        Chart {
            ForEach(points.indices, id: \.self) { i in
                BarMark(x: .value("Ano", points[i].label),
                        y: .value("v", points[i].value))
                .foregroundStyle(grad(color))
                .cornerRadius(4)
                .opacity(hover == nil || hover?.label == points[i].label ? 1 : 0.45)
            }
            if let h = hover { HoverMark(point: h, axis: .x, money: money) }
        }
        .frame(height: 170)
        .modifier(BarInteract(axis: .x, points: points, hover: $hover, onSelect: onSelect))
    }

    /// Barras horizontais categóricas — paleta com vizinhos distintos.
    private func catChart(_ points: [StatPoint], height: CGFloat,
                          onSelect: @escaping (StatPoint) -> Void) -> some View {
        Chart {
            ForEach(points.indices, id: \.self) { i in
                let p = points[i]
                BarMark(x: .value("v", p.value), y: .value("c", p.label))
                .foregroundStyle(grad(categorical[i % categorical.count], .y))
                .cornerRadius(4)
                .opacity(hover == nil || hover?.label == p.label ? 1 : 0.45)
            }
            if let h = hover { HoverMark(point: h, axis: .y, money: false) }
        }
        .frame(height: height)
        .modifier(BarInteract(axis: .y, points: points, hover: $hover, onSelect: onSelect))
    }
}

struct StatsView: View {
    let stats: LibraryStats?
    var onFilter: ((StatFilter) -> Void)? = nil

    var body: some View {
        ScrollView {
            if let s = stats {
                StatsContent(stats: s, onFilter: onFilter).padding()
            } else {
                ContentUnavailableView("Sem dados", systemImage: "chart.bar")
            }
        }
    }
}
