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

/// Barras visiveis nos graficos por ano de compra/gasto — o tamanho de
/// barra que a biblioteca tinha em 2026 (5 anos).
private let yearWindow = 5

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
/// `window`: quantas barras cabem visiveis. Ano novo nao encolhe as
/// barras: o excedente (os anos mais antigos) fica na rolagem horizontal,
/// que abre na janela mais recente.
private struct YearBars: View {
    let points: [StatPoint]
    let color: Color
    var money = false
    var window = yearWindow
    var onSelect: (StatPoint) -> Void = { _ in }
    @State private var hover: StatPoint?

    var body: some View {
        let visible = max(1, min(window, points.count))
        chart
            .chartScrollableAxes(points.count > visible ? .horizontal : [])
            .chartXVisibleDomain(length: visible)
            .chartScrollPosition(initialX: points.isEmpty
                                 ? "" : points[points.count - visible].label)
    }

    private var chart: some View {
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
/// `display` so no texto/eixo; o label cru fica no ponto (clique/filtro).
private struct CatBars: View {
    let points: [StatPoint]
    let height: CGFloat
    var display: (String) -> String = { $0 }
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
                        Text("\(display(name)) (\(Int(p.value)))")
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
/// `display` so no eixo; clique usa o label cru do ponto.
private struct FormatBars: View {
    let points: [StatPoint]
    var display: (String) -> String = { $0 }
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
            if let h = hover {
                HoverMark(point: h, axis: .x, money: false, display: display)
            }
        }
        .chartXAxis {
            AxisMarks { v in
                AxisValueLabel {
                    if let name = v.as(String.self) {
                        Text(display(name))
                    }
                }
            }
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
    var display: (String) -> String = { $0 }
    var body: some ChartContent {
        let m = axis == .x
            ? RuleMark(x: .value("h", point.label))
            : RuleMark(y: .value("h", point.label))
        m.foregroundStyle(.secondary.opacity(0.6)).lineStyle(.init(lineWidth: 1, dash: [3]))
            .annotation(position: .top, overflowResolution: .init(x: .fit, y: .fit)) {
                Text("\(display(point.label)): \(formatted)")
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

/// Estado da tela que sobrevive ao "Voltar" (fica no LibraryModel).
struct StatsUI {
    static let page = 12
    var openGap: HealthGap?
    var gapShown = page
    var gapBooks: [HealthBook] = []
    var authorsShown = page
    var publishersShown = page
    /// Deslocamento vertical da rolagem — restaurado ao voltar.
    var offset: CGFloat = 0
}

/// Altura de uma linha das barras horizontais: 12 linhas em 280pt, a
/// mesma em autores e editoras — "exibir mais" cresce o grafico em vez
/// de espremer as barras.
private let catRowH: CGFloat = 280.0 / 12

/// Conteúdo das estatísticas (sem ScrollView — renderizável headless).
struct StatsContent: View {
    let stats: LibraryStats
    var ui: Binding<StatsUI> = .constant(StatsUI())
    var onFilter: ((StatFilter) -> Void)? = nil
    var onGap: ((HealthGap?, Int) -> Void)? = nil
    var onOpenItem: ((Int64) -> Void)? = nil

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
                         value: "\(stats.health[.noDescription] ?? 0)",
                         icon: "text.alignleft", tint: .secondary)
            }

            chartsRow(
                SectionCard(title: "Livros comprados por ano — clique filtra",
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
                let n = stats.editionsPerPubYear.count
                SectionCard(title: "Livros por ano de publicação — clique filtra",
                            icon: "books.vertical") {
                    // mesmo espaço, 1/3 a menos de barras: o terço mais
                    // antigo fica na rolagem
                    YearBars(points: stats.editionsPerPubYear,
                             color: Palette.accent,
                             window: n - Int((Double(n) / 3).rounded())) {
                        onFilter?(.pubYear($0.label))
                    }
                }
            }

            chartsRow(
                SectionCard(title: "Autores — clique filtra", icon: "person.2") {
                    pagedBars(stats.itemsPerAuthor, shown: ui.authorsShown) {
                        onFilter?(.author($0.label))
                    }
                },
                SectionCard(title: "Livros por editora — clique filtra",
                            icon: "building.2") {
                    pagedBars(stats.itemsPerPublisher, shown: ui.publishersShown) {
                        onFilter?(.publisher($0.label))
                    }
                })

            // livros por loja acima da saude e em meia largura, como
            // autores/editoras (pedido do usuario, 16/10)
            chartsRow(
                SectionCard(title: "Formatos de arquivo — clique filtra",
                            icon: "doc.on.doc") {
                    FormatBars(points: stats.filesPerFormat,
                               display: LibraryDatabase.formatDisplayName) {
                        onFilter?(.format($0.label))
                    }
                },
                SectionCard(title: "Livros por loja — clique filtra",
                            icon: "storefront") {
                    CatBars(points: stats.itemsPerStore,
                            height: max(60, catRowH * CGFloat(stats.itemsPerStore.count)),
                            display: storeDisplayName) {
                        onFilter?(.store($0.label))
                    }
                })

            HealthCard(stats: stats, ui: ui.wrappedValue,
                       onGap: onGap, onOpenItem: onOpenItem)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// 12 barras por vez; "Exibir mais 12" cresce o grafico pra baixo.
    @ViewBuilder
    private func pagedBars(_ all: [StatPoint], shown: Binding<Int>,
                           onSelect: @escaping (StatPoint) -> Void) -> some View {
        let pts = Array(all.prefix(shown.wrappedValue))
        CatBars(points: pts, height: max(60, catRowH * CGFloat(pts.count)),
                onSelect: onSelect)
        MoreButtons(total: all.count, shown: shown)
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

/// "Exibir mais 12" enquanto houver mais; "Recolher" depois de crescer.
private struct MoreButtons: View {
    let total: Int
    @Binding var shown: Int

    var body: some View {
        if total > StatsUI.page {
            HStack {
                if shown < total {
                    Button("Exibir mais \(min(StatsUI.page, total - shown)) (de \(total))") {
                        shown += StatsUI.page
                    }
                }
                if shown > StatsUI.page {
                    Button("Recolher") { shown = StatsUI.page }
                }
            }
            .buttonStyle(.link)
            .font(uiStyle(.caption))
        }
    }
}

struct StatsView: View {
    @Bindable var model: LibraryModel
    var onFilter: ((StatFilter) -> Void)? = nil
    var onOpenItem: ((Int64) -> Void)? = nil

    var body: some View {
        ScrollView {
            HStack {
                Spacer()
                DownloadShortcut { model.showBooks() }.buttonStyle(.link).font(uiStyle(.caption))
            }
            .padding([.horizontal, .top])
            if let s = model.stats {
                StatsContent(stats: s, ui: $model.statsUI, onFilter: onFilter,
                             onGap: { model.showHealth($0, limit: $1) },
                             onOpenItem: onOpenItem)
                    .padding()
            } else {
                ContentUnavailableView("Sem dados", systemImage: "chart.bar")
            }
        }
        // volta do livro aberto pela saude (ou do filtro de uma barra)
        .restoringScroll($model.statsUI.offset)
        // livro corrigido (editora preenchida…) sai da lista aberta da saude
        .task(id: model.dataVersion) {
            if let g = model.statsUI.openGap { model.showHealth(g, limit: model.statsUI.gapShown) }
        }
    }
}

/// Grava o deslocamento vertical a cada rolagem e o reaplica quando a
/// tela reaparece (o "Voltar" recria a view). A view nova nasce em 0 e
/// gravava esse 0 por cima do salvo; e o conteudo chega depois (leitura
/// async), entao so restaura quando ja ha altura pra isso.
struct RestoringScroll: ViewModifier {
    @Binding var offset: CGFloat
    @State private var pos = ScrollPosition()
    @State private var restored = false

    private struct Geo: Equatable { var y, maxY: CGFloat }

    func body(content: Content) -> some View {
        content
            .scrollPosition($pos)
            .onScrollGeometryChange(for: Geo.self) {
                Geo(y: $0.contentOffset.y,
                    maxY: $0.contentSize.height - $0.containerSize.height)
            } action: { _, g in
                if restored {
                    offset = g.y
                } else if g.maxY >= offset {
                    pos.scrollTo(y: offset)
                    restored = true
                }
            }
    }
}

extension View {
    func restoringScroll(_ offset: Binding<CGFloat>) -> some View {
        modifier(RestoringScroll(offset: offset))
    }
}
/// "Saude da biblioteca": livros por lacuna; clicar na lacuna lista os
/// livros (12 por vez) e cada um abre com "Voltar" pra ca. Lacuna zero
/// some. Mais o resultado do ultimo enriquecimento (inclusive desfeito).
struct HealthCard: View {
    let stats: LibraryStats
    let ui: StatsUI
    var onGap: ((HealthGap?, Int) -> Void)?
    var onOpenItem: ((Int64) -> Void)?

    private static let rows: [(HealthGap, String, String)] = [
        (.noTitle, "sem título", "textformat"),
        (.noAuthor, "sem autor", "person.crop.circle.badge.questionmark"),
        (.noYear, "sem ano de publicação", "calendar.badge.exclamationmark"),
        (.noPublisher, "sem editora", "building.2"),
        (.noDescription, "sem sinopse", "text.alignleft"),
        (.skeleton, "só com o título do Humble", "questionmark.square.dashed"),
        (.noCover, "sem capa", "photo"),
        (.nonBook, "extras: não são livros ou não têm catálogo (seção Extras, fora da contagem)", "gift"),
    ]

    var body: some View {
        let gaps = Self.rows.compactMap { r -> (HealthGap, Int, String, String)? in
            let n = stats.health[r.0] ?? 0
            return n > 0 ? (r.0, n, r.1, r.2) : nil
        }
        SectionCard(title: "Saúde da biblioteca", icon: "stethoscope") {
            VStack(alignment: .leading, spacing: 6) {
                if gaps.isEmpty {
                    Label("Nenhuma lacuna", systemImage: "checkmark.seal")
                        .foregroundStyle(Palette.accent)
                }
                ForEach(gaps, id: \.0) { g in
                    let open = ui.openGap == g.0
                    Button {
                        onGap?(open ? nil : g.0, StatsUI.page)
                    } label: {
                        Label {
                            Text("\(g.1) \(g.0 == .nonBook ? "" : g.1 == 1 ? "livro " : "livros ")\(g.2)")
                        } icon: {
                            Image(systemName: open ? "chevron.down" : g.3)
                        }
                        .font(uiStyle(.callout))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(open ? "Fechar a lista" : "Ver quais são")
                    if open { bookList(total: g.1) }
                }
                if let last = EnrichJob.lastResult() {
                    Divider()
                    Text("Última busca de dados — "
                         + Date(timeIntervalSince1970: last.updated)
                            .formatted(Date.FormatStyle(date: .numeric, time: .shortened)
                                .locale(Locale(identifier: "pt_BR"))))
                        .font(uiStyle(.caption, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Text(last.summary)
                        .font(uiStyle(.caption))
                        .foregroundStyle(last.summary.hasPrefix("DESFEITO")
                                         ? AnyShapeStyle(Palette.accent)
                                         : AnyShapeStyle(.secondary))
                        .textSelection(.enabled)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// Livros da lacuna aberta; clique abre o livro (com Voltar).
    @ViewBuilder
    private func bookList(total: Int) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(ui.gapBooks) { b in
                Button(b.title) { onOpenItem?(b.id) }
                    .buttonStyle(.link)
                    .lineLimit(1)
                    .frame(height: catRowH, alignment: .leading)
            }
            if ui.gapShown < total, let g = ui.openGap {
                Button("Exibir mais \(min(StatsUI.page, total - ui.gapShown)) (de \(total))") {
                    onGap?(g, ui.gapShown + StatsUI.page)
                }
                .buttonStyle(.link)
                .font(uiStyle(.caption))
            }
        }
        .font(uiStyle(.callout))
        .padding(.leading, 26)
    }
}
