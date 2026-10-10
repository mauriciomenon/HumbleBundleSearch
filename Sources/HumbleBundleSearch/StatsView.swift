import Charts
import SwiftUI
import LibraryCore

/// Filtro disparado ao clicar numa barra — a view-mãe aplica na biblioteca.
enum StatFilter {
    case year(String), pubYear(String), publisher(String), author(String)
    case format(String), store(String)
}

/// Valor compacto em cima de barra de dinheiro ("$1.2k") — a etiqueta
/// completa fica no tooltip do hover.
private func compactMoney(_ v: Double) -> String {
    if v >= 1000 {
        return "$" + (v / 1000).formatted(
            .number.precision(.fractionLength(1))) + "k"
    }
    return "$\(Int(v))"
}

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
                        // onContinuousHover dispara a cada pixel — só
                        // atualiza quando o alvo muda, senão cada mexida
                        // do mouse recompunha todos os gráficos
                        case .active(let loc):
                            let h = hit(loc, geo, proxy)
                            if h != hover { hover = h }
                        case .ended:
                            if hover != nil { hover = nil }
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

/// Cada gráfico tem seu próprio hover — antes um @State único era
/// compartilhado por TODOS os gráficos: passar o mouse numa barra
/// esmaecia as barras dos outros e injetava um RuleMark com categoria
/// estranha neles (o "efeito metralhadora" a cada movimento).
private func barGrad(_ c: Color, _ axis: BarInteract.Ax = .x) -> LinearGradient {
    LinearGradient(colors: [c, c.opacity(0.55)],
                   startPoint: axis == .x ? .top : .leading,
                   endPoint: axis == .x ? .bottom : .trailing)
}

/// Barras verticais por ano — hover mostra valor, clique aplica o filtro.
private struct YearBars: View {
    let points: [StatPoint]
    let color: Color
    var money = false
    var onSelect: (StatPoint) -> Void = { _ in }
    @State private var hover: StatPoint?

    var body: some View {
        Chart {
            ForEach(points.indices, id: \.self) { i in
                BarMark(x: .value("Ano", points[i].label),
                        y: .value("v", points[i].value))
                .foregroundStyle(barGrad(color))
                .cornerRadius(4)
                .opacity(hover == nil || hover?.label == points[i].label ? 1 : 0.45)
                // número real no topo da barra — antes só aparecia no hover
                .annotation(position: .top) {
                    Text(money ? compactMoney(points[i].value)
                               : "\(Int(points[i].value))")
                        .font(.system(size: 8 * uiScale(), weight: .medium))
                        .foregroundStyle(.secondary)
                }
            }
            if let h = hover { HoverMark(point: h, axis: .x, money: money) }
        }
        .frame(height: 170)
        .modifier(BarInteract(axis: .x, points: points,
                              hover: $hover, onSelect: onSelect))
    }
}

/// Barras horizontais categóricas — rótulo com contagem embutida.
private struct CatBars: View {
    let points: [StatPoint]
    let height: CGFloat
    var onSelect: (StatPoint) -> Void = { _ in }
    @State private var hover: StatPoint?

    var body: some View {
        Chart {
            ForEach(points.indices, id: \.self) { i in
                let p = points[i]
                BarMark(x: .value("v", p.value), y: .value("c", p.label))
                // barras horizontais já vêm rotuladas por linha — cor
                // categórica não acrescentava nada, monocromático segue o tema
                .foregroundStyle(barGrad(Palette.accent, .y))
                .cornerRadius(4)
                .opacity(hover == nil || hover?.label == p.label ? 1 : 0.45)
            }
            if let h = hover { HoverMark(point: h, axis: .y, money: false) }
        }
        .chartYAxis {
            // rótulo da categoria ganha a contagem: "O'Reilly (95)"
            AxisMarks { v in
                AxisValueLabel {
                    if let name = v.as(String.self),
                       let p = points.first(where: { $0.label == name }) {
                        Text("\(name) (\(Int(p.value)))")
                    }
                }
            }
        }
        .frame(height: height)
        .modifier(BarInteract(axis: .y, points: points,
                              hover: $hover, onSelect: onSelect))
    }
}

/// Barras de formatos de arquivo — monocromáticas no accent como os
/// outros gráficos (vermelho/verde destoava do tema); contagem no hover.
private struct FormatBars: View {
    let points: [StatPoint]
    var onSelect: (StatPoint) -> Void = { _ in }
    @State private var hover: StatPoint?

    var body: some View {
        Chart {
            ForEach(points.indices, id: \.self) { i in
                let p = points[i]
                BarMark(x: .value("Formato", p.label),
                        y: .value("Arquivos", p.value))
                .foregroundStyle(barGrad(Palette.accent))
                .cornerRadius(4)
                .opacity(hover == nil || hover?.label == p.label ? 1 : 0.45)
                .annotation(position: .top) {
                    Text("\(Int(p.value))")
                        .font(.system(size: 8 * uiScale(), weight: .medium))
                        .foregroundStyle(.secondary)
                }
            }
            if let h = hover { HoverMark(point: h, axis: .x, money: false) }
        }
        .frame(height: 160)
        .modifier(BarInteract(axis: .x, points: points,
                              hover: $hover, onSelect: onSelect))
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
            // label "2020 BRL" — a moeda viaja no sufixo do rótulo.
            // CSV sem moeda gera "2020" puro: inventar USD mentia —
            // mostra o numero com marcador de moeda desconhecida
            guard point.label.count > 5 else {
                return "\(point.value.formatted(.number.precision(.fractionLength(2)))) ?"
            }
            let cur = String(point.label.suffix(3))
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

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()),
                                GridItem(.flexible())], spacing: 10) {
                // monocromático no accent do tema — cores por métrica
                // quebravam o padrão laranja do app
                StatCard(title: "Livros", value: "\(stats.totalItems)",
                         icon: "book.fill", tint: Palette.accent)
                StatCard(title: "Obras", value: "\(stats.totalWorks)",
                         icon: "square.on.square", tint: Palette.accent)
                StatCard(title: "Compras", value: "\(stats.totalPurchases)",
                         icon: "bag.fill", tint: Palette.accent)
                StatCard(title: "Arquivos", value: "\(stats.totalDownloads)",
                         icon: "doc.fill", tint: Palette.accent)
                StatCard(title: "Tamanho",
                         value: ByteCountFormatter.string(
                            fromByteCount: stats.totalBytes, countStyle: .file),
                         icon: "internaldrive.fill", tint: Palette.accent)
                StatCard(title: "Sem sinopse",
                         value: "\(stats.worksWithoutDescription)",
                         icon: "text.alignleft", tint: .secondary)
            }

            HealthCard(stats: stats)

            chartsRow(
                SectionCard(title: "Compras por ano — clique filtra",
                            icon: "calendar") {
                    YearBars(points: stats.purchasesPerYear,
                             color: Palette.accent) {
                        onFilter?(.year($0.label))
                    }
                },
                SectionCard(title: "Gasto por ano — clique filtra",
                            icon: "dollarsign.circle") {
                    YearBars(points: stats.spendPerYear,
                             color: Palette.accent, money: true) {
                        // label pode ser "2020 BRL" — o filtro é o ano
                        onFilter?(.year(String($0.label.prefix(4))))
                    }
                })

            if !stats.editionsPerPubYear.isEmpty {
                SectionCard(title: "Edições por ano de publicação — clique filtra",
                            icon: "books.vertical") {
                    YearBars(points: stats.editionsPerPubYear,
                             color: Palette.accent) {
                        onFilter?(.pubYear($0.label))
                    }
                }
            }

            chartsRow(
                SectionCard(title: "Autores (top 12) — clique filtra",
                            icon: "person.2") {
                    CatBars(points: stats.itemsPerAuthor, height: 280) {
                        onFilter?(.author($0.label))
                    }
                },
                SectionCard(title: "Livros por editora (top 15) — clique filtra",
                            icon: "building.2") {
                    CatBars(points: stats.itemsPerPublisher, height: 280) {
                        onFilter?(.publisher($0.label))
                    }
                })

            chartsRow(
                SectionCard(title: "Formatos de arquivo — clique filtra",
                            icon: "doc.on.doc") {
                    FormatBars(points: stats.filesPerFormat) {
                        onFilter?(.format($0.label))
                    }
                },
                SectionCard(title: "Livros por loja — clique filtra",
                            icon: "storefront") {
                    CatBars(points: stats.itemsPerStore, height: 160) {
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

/// "Saude da biblioteca": as lacunas que antes so apareciam numa
/// auditoria manual, mais o resultado do ultimo enriquecimento (inclusive
/// quando a protecao o desfez). Lacuna zero some da lista.
struct HealthCard: View {
    let stats: LibraryStats

    private var gaps: [(String, Int, String)] {
        [("obras sem autor", stats.worksWithoutAuthor, "person.crop.circle.badge.questionmark"),
         ("obras sem sinopse", stats.worksWithoutDescription, "text.alignleft"),
         ("livros só com o título do Humble", stats.skeletons, "questionmark.square.dashed"),
         ("edições sem capa", stats.editionsWithoutCover, "photo"),
         ("itens que não são livro (fora da fila)", stats.nonBooks, "gamecontroller")]
            .filter { $0.1 > 0 }
    }

    var body: some View {
        SectionCard(title: "Saúde da biblioteca", icon: "stethoscope") {
            VStack(alignment: .leading, spacing: 6) {
                if gaps.isEmpty {
                    Label("Nenhuma lacuna", systemImage: "checkmark.seal")
                        .foregroundStyle(Palette.accent)
                }
                ForEach(gaps, id: \.0) { g in
                    Label("\(g.1) \(g.0)", systemImage: g.2)
                        .font(uiStyle(.callout))
                }
                if let last = EnrichJob.lastResult() {
                    Divider()
                    Text("Último enriquecimento — "
                         + Date(timeIntervalSince1970: last.updated)
                            .formatted(date: .abbreviated, time: .shortened))
                        .font(uiStyle(.caption, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Text(last.summary)
                        .font(uiStyle(.caption))
                        .foregroundStyle(last.summary.hasPrefix("DESFEITO")
                                         ? AnyShapeStyle(.orange)
                                         : AnyShapeStyle(.secondary))
                        .textSelection(.enabled)
                }
                Text("O enriquecimento preenche só o que falta, de várias "
                     + "fontes (Google, OpenLibrary, Apple Books); se uma "
                     + "rodada perder dado bom, é desfeita sozinha.")
                    .font(uiStyle(.caption2)).foregroundStyle(.tertiary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
