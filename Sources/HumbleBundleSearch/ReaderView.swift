import AppKit
import LibraryCore
import PDFKit
import SwiftUI
import WebKit

/// Livro aberto no painel da direita: PDF no PDFKit (o mesmo do Preview),
/// EPUB/MOBI/AZW3/FB2/CBZ no foliate-js (motor do leitor Foliate) dentro
/// de um WKWebView. O resto abre no app padrao do sistema.
struct ReaderTarget: Equatable {
    let itemId: Int64
    let path: String
    let format: String
    let title: String

    static let ebookFormats: Set<String> = ["epub", "mobi", "azw3", "azw", "fb2", "cbz"]
    var kind: Kind {
        let f = format.lowercased()
        if f == "pdf" { return .pdf }
        return Self.ebookFormats.contains(f) ? .ebook : .external
    }
    enum Kind { case pdf, ebook, external }
}

struct ReaderPane: View {
    let target: ReaderTarget
    /// Outros formatos do mesmo livro que estao no disco (trocar sem voltar).
    let others: [ReaderTarget]
    let onSwitch: (ReaderTarget) -> Void
    let onClose: () -> Void
    /// Banco dos marcadores (nil = sem marcadores, ex. snapshot).
    var db: LibraryDatabase?
    @State private var position = ""
    @State private var ctl = ReaderController()
    // opcoes de leitura: valem pra todo livro e ficam salvas
    @Pref("reader.fontSize") private var fontSize = 100
    @Pref("reader.flow") private var flow = "paginated"
    @Pref("reader.columns") private var columns = 1
    @Pref("reader.theme") private var theme = "sistema"
    @Pref("reader.lineHeight") private var lineHeight = 1.5
    @Pref("reader.pdfMode") private var pdfMode = "continuous"
    @State private var pdfZoom: PDFReader.Zoom = .fit
    @State private var turn: PageTurn?

    /// Setas embaixo, juntas no centro mas separadas (sem clique errado).
    private var pageBar: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 28) {
                Button { turn = .back } label: {
                    Image(systemName: "chevron.left").frame(width: 44, height: 22)
                }
                .help("Página anterior (←)")
                Button { turn = .forward } label: {
                    Image(systemName: "chevron.right").frame(width: 44, height: 22)
                }
                .help("Próxima página (→)")
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity)
        }
    }

    private var ebookOptions: EbookOptions {
        EbookOptions(fontSize: fontSize, flow: flow, columns: columns, theme: theme, lineHeight: lineHeight)
    }

    @ViewBuilder
    private var optionsBar: some View {
        HStack(spacing: 14) {
            switch target.kind {
            case .ebook:
                HStack(spacing: 4) {
                    Button { fontSize = max(60, fontSize - 10) } label: { Image(systemName: "textformat.size.smaller") }
                        .help("Letra menor")
                    Text("\(fontSize)%").monospacedDigit().frame(minWidth: 40)
                    Button { fontSize = min(250, fontSize + 10) } label: { Image(systemName: "textformat.size.larger") }
                        .help("Letra maior")
                }
                Picker("Leitura", selection: $flow) {
                    Text("Páginas").tag("paginated")
                    Text("Rolagem").tag("scrolled")
                }
                .pickerStyle(.segmented).fixedSize()
                Picker("Colunas", selection: $columns) {
                    Text("1 coluna").tag(1)
                    Text("2 colunas").tag(2)
                }
                .fixedSize().disabled(flow == "scrolled")
                Picker("Entrelinha", selection: $lineHeight) {
                    Text("Justa").tag(1.25)
                    Text("Normal").tag(1.5)
                    Text("Folgada").tag(1.8)
                }
                .fixedSize()
                Picker("Tema", selection: $theme) {
                    Text("Sistema").tag("sistema")
                    Text("Claro").tag("claro")
                    Text("Sépia").tag("sepia")
                    Text("Escuro").tag("escuro")
                }
                .fixedSize()
            case .pdf:
                HStack(spacing: 4) {
                    Button { pdfZoom = .out } label: { Image(systemName: "minus.magnifyingglass") }
                        .help("Diminuir")
                    Button("Ajustar") { pdfZoom = .fit }
                    Button { pdfZoom = .in } label: { Image(systemName: "plus.magnifyingglass") }
                        .help("Aumentar")
                }
                Picker("Visualização", selection: $pdfMode) {
                    Text("Contínua").tag("continuous")
                    Text("Uma página").tag("single")
                    Text("Duas páginas").tag("two")
                }
                .pickerStyle(.segmented).fixedSize()
            case .external:
                EmptyView()
            }
            Spacer()
        }
        .controlSize(.small)
        .padding(.horizontal, 8).padding(.bottom, 6)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button { onClose() } label: { Label("Ficha", systemImage: "chevron.left") }
                    .help("Volta para a ficha do livro")
                Text(target.title).font(uiStyle(.headline)).lineLimit(1).truncationMode(.middle)
                Spacer()
                if !position.isEmpty {
                    Text(position).font(uiStyle(.caption)).foregroundStyle(.secondary).lineLimit(1)
                }
                ForEach(others, id: \.path) { o in
                    FormatChip(format: o.format, selected: o.path == target.path) { onSwitch(o) }
                }
                if target.kind != .external {
                    Button { ctl.toggle(.search) } label: { Image(systemName: "magnifyingglass") }
                        .help("Procurar no livro (⌘F)")
                    Button { ctl.toggle(.marks) } label: { Image(systemName: "bookmark") }
                        .help("Marcadores e trechos marcados")
                }
                if FilesGrid.openable(target.path) {
                    Button("Abrir no app padrão") { NSWorkspace.shared.open(URL(fileURLWithPath: target.path)) }
                }
                Button("Revelar") {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: target.path)])
                }
            }
            .padding(8)
            optionsBar
            Divider()
            switch target.kind {
            case .pdf:
                withPanel {
                    PDFReader(url: URL(fileURLWithPath: target.path), mode: pdfMode, zoom: $pdfZoom,
                              turn: $turn, ctl: ctl)
                }
                pageBar
            case .ebook:
                withPanel {
                    EbookReader(url: URL(fileURLWithPath: target.path), options: ebookOptions,
                                position: $position, turn: $turn, ctl: ctl)
                        .id(target.path)
                }
                pageBar
            case .external:
                ContentUnavailableView {
                    Label("\(target.format.uppercased()) não tem leitor interno", systemImage: "doc")
                } actions: {
                    if FilesGrid.openable(target.path) {
                        Button("Abrir no app padrão") {
                            NSWorkspace.shared.open(URL(fileURLWithPath: target.path))
                        }
                    } else {
                        Button("Revelar no Finder") {
                            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: target.path)])
                        }
                    }
                }
            }
        }
        .task(id: target.path) { await ctl.open(target, db: db) }
        // ⌘F/⌘G/⌘D do menu chegam aqui so com o leitor aberto
        .onReceive(NotificationCenter.default.publisher(for: ReaderCommand.note)) { n in
            guard target.kind != .external,
                  let c = (n.object as? String).flatMap(ReaderCommand.init) else { return }
            switch c {
            case .find: ctl.panel = .search; ctl.focusTick += 1
            case .next: ctl.step(1)
            case .previous: ctl.step(-1)
            case .bookmark: Task { await ctl.toggleBookmark() }
            case .highlight: Task { await ctl.highlightSelection() }
            }
        }
    }

    /// Leitor com o painel de busca/marcadores a direita (quando aberto).
    private func withPanel(@ViewBuilder _ reader: () -> some View) -> some View {
        HStack(spacing: 0) {
            reader()
            if ctl.panel != nil {
                Divider()
                ReaderSidePanel(ctl: ctl).frame(width: 280)
            }
        }
    }
}

/// Comandos do menu para o leitor aberto: o menu nao enxerga o ReaderPane,
/// entao vai por notificacao (so o leitor escuta).
enum ReaderCommand: String {
    case find, next, previous, bookmark, highlight
    static let note = Notification.Name("hbs.readerCommand")
    func send() { NotificationCenter.default.post(name: Self.note, object: rawValue) }
}

/// Busca, marcadores e trechos marcados do livro aberto. Fala direto com o
/// PDFView ou com o foliate-js (WKWebView) que o leitor registra aqui.
@MainActor @Observable
final class ReaderController {
    enum Panel { case search, marks }
    struct Hit: Identifiable {
        let id: Int
        let snippet: String
        let place: String
        let cfi: String? // nil = PDF (selecao em pdfHits[id])
    }
    var panel: Panel?
    var focusTick = 0
    var query = ""
    var hits: [Hit] = []
    var current: Int?
    var searching = false
    var marks: [ReaderBookmark] = []
    var error: String?

    @ObservationIgnored weak var pdf: PDFView?
    @ObservationIgnored weak var web: WKWebView?
    @ObservationIgnored private var target: ReaderTarget?
    @ObservationIgnored private var db: LibraryDatabase?
    @ObservationIgnored private var pdfHits: [PDFSelection] = []
    @ObservationIgnored private var pdfMarks: [PDFAnnotation] = []

    func toggle(_ p: Panel) {
        panel = panel == p ? nil : p
        if panel == .search { focusTick += 1 }
    }

    /// Livro novo: limpa a busca e carrega os marcadores dele.
    func open(_ t: ReaderTarget, db: LibraryDatabase?) async {
        target = t; self.db = db
        hits = []; current = nil; pdfHits = []; searching = false; error = nil
        marks = []
        guard let db else { return }
        do { marks = try await db.bookmarks(itemId: t.itemId, format: t.format) } catch {
            self.error = "Marcadores não carregaram: \(error.localizedDescription)"
            Log.write("reader", "marcadores de \(t.itemId): \(error)")
        }
        bookReady()
    }

    /// Livro pronto (PDF ja ao abrir; EPUB no "ready" do foliate): marcas
    /// salvas e, se ha termo no campo, a busca de novo — trocar PDF↔EPUB
    /// mantinha o termo e zerava os resultados.
    func bookReady() {
        drawHighlights()
        if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { search() }
    }

    // MARK: busca

    func search() {
        hits = []; current = nil; pdfHits = []
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if let v = pdf, let doc = v.document, target?.kind == .pdf {
            v.highlightedSelections = nil
            guard !q.isEmpty else { return }
            // ponytail: findString e sincrono — PDF de milhares de paginas
            // trava a janela um instante; beginFindString se incomodar
            let sels = doc.findString(q, withOptions: [.caseInsensitive, .diacriticInsensitive])
            for s in sels { s.color = .yellow }
            pdfHits = sels
            v.highlightedSelections = sels
            hits = sels.enumerated().map { i, s in
                let line = (s.copy() as? PDFSelection) ?? s
                line.extendForLineBoundaries()
                let page = s.pages.first.map { "Página \($0.label ?? String(doc.index(for: $0) + 1))" } ?? ""
                return Hit(id: i, snippet: Self.oneLine(line.string), place: page, cfi: nil)
            }
            if !hits.isEmpty { go(0) }
        } else {
            searching = !q.isEmpty
            js("window.hbs?.search(\(Self.jsString(q)))")
        }
    }

    /// Resultados do foliate-js, uma secao por vez.
    func addEbookHits(_ list: [[String: Any]]) {
        let first = hits.isEmpty
        hits += list.enumerated().map { i, h in
            Hit(id: hits.count + i, snippet: Self.oneLine(h["excerpt"] as? String),
                place: h["label"] as? String ?? "", cfi: h["cfi"] as? String)
        }
        if first, !hits.isEmpty { go(0) }
    }

    func go(_ i: Int) {
        guard hits.indices.contains(i) else { return }
        current = i
        if let cfi = hits[i].cfi {
            js("window.hbs?.goTo(\(Self.jsString(cfi)))")
        } else if let v = pdf, pdfHits.indices.contains(i) {
            v.setCurrentSelection(pdfHits[i], animate: false)
            v.go(to: pdfHits[i])
        }
    }

    /// ⌘G / ⇧⌘G: da volta no fim/comeco, como no navegador.
    func step(_ d: Int) {
        guard !hits.isEmpty else { return }
        let c = current ?? (d > 0 ? -1 : 0)
        go((c + d + hits.count) % hits.count)
    }

    // MARK: marcadores

    /// ⌘D: marca a pagina atual; se ja tem marcador ali, tira.
    func toggleBookmark() async {
        guard let t = target, let (locator, label) = await here() else { return }
        if let m = marks.first(where: { $0.kind == .bookmark && $0.locator == locator }) {
            await delete(m)
        } else {
            await add(ReaderBookmark(itemId: t.itemId, format: t.format, locator: locator, label: label))
        }
        panel = .marks
    }

    /// Trecho selecionado vira marca amarela que fica salva.
    func highlightSelection() async {
        guard let t = target else { return }
        var mark: ReaderBookmark?
        if let v = pdf, let doc = v.document, t.kind == .pdf {
            guard let s = v.currentSelection, let text = s.string, !text.isEmpty else { return noSelection() }
            // uma caixa por linha: "pagina:x,y,w,h;…" redesenha igual depois
            let rects = s.selectionsByLine().compactMap { l -> String? in
                guard let p = l.pages.first else { return nil }
                let r = l.bounds(for: p)
                return "\(doc.index(for: p)):\(r.minX),\(r.minY),\(r.width),\(r.height)"
            }
            let page = s.pages.first.map { "Página \($0.label ?? String(doc.index(for: $0) + 1))" } ?? ""
            mark = ReaderBookmark(itemId: t.itemId, format: t.format, kind: .highlight,
                                  locator: rects.joined(separator: ";"), label: page, text: Self.oneLine(text))
            v.clearSelection()
        } else if let d = await evalDict("window.hbs?.selection()"), let cfi = d["cfi"] {
            mark = ReaderBookmark(itemId: t.itemId, format: t.format, kind: .highlight, locator: cfi,
                                  label: d["label"] ?? "", text: Self.oneLine(d["text"]))
        }
        guard let mark else { return noSelection() }
        await add(mark)
        panel = .marks
    }

    private func noSelection() { error = "Selecione um trecho do livro para marcar." }

    func jump(_ m: ReaderBookmark) {
        if let v = pdf, let doc = v.document, target?.kind == .pdf {
            // marcador = indice; trecho = "indice:rect;…" (vai pra primeira linha)
            let idx = Int(m.locator.prefix { $0 != ":" }) ?? 0
            if let p = doc.page(at: idx) { v.go(to: p) }
        } else {
            js("window.hbs?.show(\(Self.jsString(m.locator)))")
        }
    }

    func delete(_ m: ReaderBookmark) async {
        guard let db, let id = m.id else { return }
        do {
            try await db.deleteBookmark(id: id)
            marks.removeAll { $0.id == id }
            if m.kind == .highlight { drawHighlights() }
        } catch { self.error = "Não foi possível apagar: \(error.localizedDescription)" }
    }

    private func add(_ m: ReaderBookmark) async {
        guard let db else { return }
        do {
            marks.append(try await db.addBookmark(m))
            error = nil
            if m.kind == .highlight { drawHighlights() }
        } catch { self.error = "Não foi possível salvar: \(error.localizedDescription)" }
    }

    /// Onde estou: PDF = indice da pagina; EPUB = CFI do comeco da pagina.
    private func here() async -> (String, String)? {
        if let v = pdf, let doc = v.document, target?.kind == .pdf, let p = v.currentPage {
            let idx = doc.index(for: p)
            let text = Self.oneLine(p.string.map { String($0.prefix(200)) }).prefix(70)
            return (String(idx), "Página \(p.label ?? String(idx + 1))" + (text.isEmpty ? "" : " · \(text)"))
        }
        guard let d = await evalDict("window.hbs?.where()"), let cfi = d["cfi"] else { return nil }
        let parts = [d["label"] ?? "", d["text"] ?? ""].filter { !$0.isEmpty }
        return (cfi, parts.isEmpty ? "Marcador" : parts.joined(separator: " · "))
    }

    /// Redesenha as marcas amarelas salvas (abrir o livro, marcar, apagar).
    /// No PDF viram anotacoes so na memoria: o arquivo do livro nao muda.
    func drawHighlights() {
        let hl = marks.filter { $0.kind == .highlight }
        if let v = pdf, let doc = v.document, target?.kind == .pdf {
            for a in pdfMarks { a.page?.removeAnnotation(a) }
            pdfMarks = hl.flatMap { m in
                m.locator.split(separator: ";").compactMap { line -> PDFAnnotation? in
                    let pr = line.split(separator: ":")
                    let n = pr.last?.split(separator: ",").compactMap { Double($0) } ?? []
                    guard pr.count == 2, n.count == 4, let i = Int(pr[0]), let page = doc.page(at: i)
                    else { return nil }
                    let a = PDFAnnotation(bounds: CGRect(x: n[0], y: n[1], width: n[2], height: n[3]),
                                          forType: .highlight, withProperties: nil)
                    a.color = NSColor.yellow.withAlphaComponent(0.5)
                    page.addAnnotation(a)
                    return a
                }
            }
        } else {
            let cfis = (try? JSONEncoder().encode(hl.map(\.locator))).flatMap { String(data: $0, encoding: .utf8) }
            js("window.hbs?.setHighlights(\(cfis ?? "[]"))")
        }
    }

    // MARK: ponte com o foliate-js

    private func js(_ s: String) {
        web?.evaluateJavaScript(s) { _, error in
            if let error { Log.write("reader", "js: \(error.localizedDescription)") }
        }
    }

    /// Objeto devolvido pelo JS, so os campos texto (cfi, label, text).
    private func evalDict(_ s: String) async -> [String: String]? {
        guard let web else { return nil }
        return await withCheckedContinuation { c in
            web.evaluateJavaScript(s) { r, _ in
                c.resume(returning: (r as? [String: Any])?.compactMapValues { $0 as? String })
            }
        }
    }

    static func jsString(_ s: String) -> String {
        (try? JSONEncoder().encode(s)).flatMap { String(data: $0, encoding: .utf8) } ?? "\"\""
    }

    static func oneLine(_ s: String?) -> String {
        (s ?? "").split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}

/// Painel a direita do leitor: procurar no livro ou ver os marcadores.
struct ReaderSidePanel: View {
    @Bindable var ctl: ReaderController
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 0) {
            Picker("Painel", selection: $ctl.panel) {
                Text("Procurar").tag(ReaderController.Panel?.some(.search))
                Text("Marcadores").tag(ReaderController.Panel?.some(.marks))
            }
            .pickerStyle(.segmented).labelsHidden().padding(8)
            if let e = ctl.error {
                Text(e).font(uiStyle(.caption)).foregroundStyle(.red)
                    .padding(.horizontal, 8).padding(.bottom, 4)
            }
            if ctl.panel == .search { searchView } else { marksView }
        }
        .controlSize(.small)
    }

    private var status: String {
        if ctl.hits.isEmpty { return ctl.searching ? "Procurando…" : "nenhum" }
        let n = ctl.hits.count == 1 ? "1 ocorrência" : "\(ctl.hits.count) ocorrências"
        return (ctl.current.map { "\($0 + 1) de " } ?? "") + n + (ctl.searching ? "…" : "")
    }

    private var searchView: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                TextField("Procurar no livro", text: $ctl.query)
                    .textFieldStyle(.roundedBorder).focused($focused)
                    .onSubmit { ctl.search() }
                Button { ctl.step(-1) } label: { Image(systemName: "chevron.up") }
                    .help("Anterior (⇧⌘G)").disabled(ctl.hits.isEmpty)
                Button { ctl.step(1) } label: { Image(systemName: "chevron.down") }
                    .help("Próxima (⌘G)").disabled(ctl.hits.isEmpty)
            }
            .padding(.horizontal, 8)
            if !ctl.query.isEmpty {
                Text(status).font(uiStyle(.caption)).foregroundStyle(.secondary).monospacedDigit()
                    .frame(maxWidth: .infinity, alignment: .leading).padding(8)
            }
            ScrollViewReader { proxy in
                List(ctl.hits) { h in
                    Button { ctl.go(h.id) } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            if !h.place.isEmpty {
                                Text(h.place).font(uiStyle(.caption)).foregroundStyle(.secondary).lineLimit(1)
                            }
                            FindText(h.snippet).lineLimit(3)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .listRowBackground(h.id == ctl.current ? Color.accentColor.opacity(0.18) : nil)
                    .id(h.id)
                }
                // marca o termo nos trechos (FindText do ⌘F), sem somar no
                // contador da barra da janela
                .environment(\.findQuery, ctl.query)
                .preference(key: FindHitsKey.self, value: 0)
                .onChange(of: ctl.current) { if let c = ctl.current { proxy.scrollTo(c) } }
            }
        }
        .onAppear { focused = true }
        .onChange(of: ctl.focusTick) { focused = true }
    }

    private var marksView: some View {
        VStack(spacing: 0) {
            HStack {
                Button("Marcar página") { Task { await ctl.toggleBookmark() } }
                    .help("Adiciona ou tira o marcador da página atual (⌘D)")
                Button("Marcar seleção") { Task { await ctl.highlightSelection() } }
                    .help("Marca em amarelo o trecho selecionado")
                Spacer()
            }
            .padding(.horizontal, 8).padding(.bottom, 6)
            if ctl.marks.isEmpty {
                ContentUnavailableView("Nenhum marcador", systemImage: "bookmark",
                                       description: Text("⌘D marca a página atual. Selecione um trecho e use Marcar seleção para destacá-lo em amarelo."))
            } else {
                List(ctl.marks) { m in
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: m.kind == .highlight ? "highlighter" : "bookmark.fill")
                            .foregroundStyle(m.kind == .highlight ? Color.yellow : Color.accentColor)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(m.label.isEmpty ? "Marcador" : m.label).lineLimit(2)
                            if let t = m.text, !t.isEmpty {
                                Text(t).font(uiStyle(.caption)).foregroundStyle(.secondary).lineLimit(3)
                            }
                        }
                        Spacer(minLength: 0)
                        Button { Task { await ctl.delete(m) } } label: { Image(systemName: "trash") }
                            .buttonStyle(.plain).foregroundStyle(.secondary).help("Apagar")
                    }
                    .contentShape(.rect)
                    .onTapGesture { ctl.jump(m) }
                }
            }
        }
    }
}

/// Comando das setas: aplicado uma vez pelo leitor e volta pra nil.
enum PageTurn { case back, forward }

struct PDFReader: NSViewRepresentable {
    let url: URL
    let mode: String
    /// Comando de zoom: aplicado uma vez e volta pra `.none`.
    @Binding var zoom: Zoom
    @Binding var turn: PageTurn?
    let ctl: ReaderController
    enum Zoom { case none, fit, `in`, out }

    func makeNSView(context: Context) -> PDFView {
        let v = PDFView()
        v.autoScales = true
        v.document = PDFDocument(url: url)
        ctl.pdf = v
        apply(v)
        return v
    }
    func updateNSView(_ v: PDFView, context: Context) {
        if v.document?.documentURL != url { v.document = PDFDocument(url: url) }
        ctl.pdf = v
        apply(v)
    }

    private func apply(_ v: PDFView) {
        let m: PDFDisplayMode = switch mode {
        case "single": .singlePage
        case "two": .twoUpContinuous
        default: .singlePageContinuous
        }
        if v.displayMode != m { v.displayMode = m; v.displaysAsBook = m == .twoUpContinuous }
        if let t = turn {
            if t == .forward { v.goToNextPage(nil) } else { v.goToPreviousPage(nil) }
            DispatchQueue.main.async { turn = nil }
        }
        switch zoom {
        case .none: return
        case .fit: v.autoScales = true
        case .in: v.autoScales = false; v.zoomIn(nil)
        case .out: v.autoScales = false; v.zoomOut(nil)
        }
        DispatchQueue.main.async { zoom = .none }
    }
}

/// Opcoes do leitor de EPUB/MOBI — vao pro foliate-js como JSON.
struct EbookOptions: Equatable, Encodable {
    var fontSize: Int
    var flow: String
    var columns: Int
    var theme: String
    var lineHeight: Double

    var json: String {
        (try? String(data: JSONEncoder().encode(self), encoding: .utf8)) ?? "{}"
    }
}

struct EbookReader: NSViewRepresentable {
    let url: URL
    let options: EbookOptions
    @Binding var position: String
    @Binding var turn: PageTurn?
    let ctl: ReaderController

    /// foliate-js no .app (Contents/Resources/foliate) ou, em `swift run`,
    /// direto da pasta do codigo.
    static let assets: URL = {
        if let u = Bundle.main.resourceURL?.appendingPathComponent("foliate"),
           FileManager.default.fileExists(atPath: u.appendingPathComponent("view.js").path) { return u }
        return URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Resources/foliate")
    }()

    func makeCoordinator() -> Coordinator { Coordinator(position: $position, ctl: ctl) }

    func makeNSView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.setURLSchemeHandler(ReaderScheme(book: url, assets: Self.assets), forURLScheme: "reader")
        cfg.userContentController.add(context.coordinator, name: "hbs")
        cfg.websiteDataStore = .nonPersistent() // livro nao deixa rastro
        // opcoes ja na abertura (script injetado nao passa pela CSP da pagina)
        cfg.userContentController.addUserScript(WKUserScript(
            source: "window.hbsInitial = \(options.json);",
            injectionTime: .atDocumentStart, forMainFrameOnly: true))
        context.coordinator.applied = options
        let web = WKWebView(frame: .zero, configuration: cfg)
        web.navigationDelegate = context.coordinator
        ctl.web = web
        let name = url.lastPathComponent.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "livro.epub"
        web.load(URLRequest(url: URL(string: "reader://app/hbs-reader.html?name=\(name)")!))
        return web
    }
    func updateNSView(_ v: WKWebView, context: Context) {
        if let t = turn {
            v.evaluateJavaScript(t == .forward ? "window.hbs?.right()" : "window.hbs?.left()") { _, error in
                if let error { Log.write("reader", "virar página: \(error.localizedDescription)") }
            }
            DispatchQueue.main.async { turn = nil }
        }
        guard context.coordinator.applied != options else { return }
        context.coordinator.applied = options
        v.evaluateJavaScript("window.hbs?.apply(\(options.json))") { _, error in
            if let error { Log.write("reader", "opções do leitor: \(error.localizedDescription)") }
        }
    }

    static func dismantleNSView(_ v: WKWebView, coordinator: Coordinator) {
        v.configuration.userContentController.removeScriptMessageHandler(forName: "hbs")
    }

    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        var position: Binding<String>
        var applied: EbookOptions?
        let ctl: ReaderController
        init(position: Binding<String>, ctl: ReaderController) { self.position = position; self.ctl = ctl }

        func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
            guard let d = m.body as? [String: Any] else { return }
            switch d["type"] as? String {
            case "relocate":
                // foliate manda NaN/Infinity em secao vazia ou ainda sem
                // layout: Int(NaN) derrubava o app (crash de 15/10)
                guard let f = d["fraction"] as? Double, f.isFinite else { return }
                let label = (d["label"] as? String).map { $0.isEmpty ? "" : " · \($0)" } ?? ""
                position.wrappedValue = "\(Int((f * 100).rounded()))%\(label)"
            case "ready": ctl.bookReady() // marcas salvas e busca: so com o livro aberto
            case "search": ctl.addEbookHits(d["hits"] as? [[String: Any]] ?? [])
            case "searchDone": ctl.searching = false
            default: break
            }
        }

        /// Link do livro pra fora (http/mailto) abre no navegador; nada de
        /// navegar o leitor pra outro lugar.
        func webView(_ w: WKWebView, decidePolicyFor a: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard let u = a.request.url else { return .cancel }
            if ["reader", "blob", "about", "data"].contains(u.scheme ?? "") { return .allow }
            if a.navigationType == .linkActivated, ["http", "https", "mailto"].contains(u.scheme ?? "") {
                NSWorkspace.shared.open(u)
            }
            return .cancel
        }
    }
}

/// `--probe-reader <arquivo>`: carrega o leitor fora da tela e devolve a
/// primeira mensagem do foliate-js ("ready: <titulo>" ou "error: …") —
/// prova que o EPUB abre de verdade sem precisar olhar a janela.
@MainActor
final class ReaderProbe: NSObject, WKScriptMessageHandler {
    private var done: ((String) -> Void)?
    private var web: WKWebView?
    /// Depois do "ready" a sonda aperta a seta → (hbs.right, o mesmo do
    /// botao) e espera o foliate avisar a nova posicao.
    private var readyTitle: String?
    private var turned: String?
    private var hits = 0
    private var firstCFI: String?

    static func run(_ book: URL) async -> String {
        let probe = ReaderProbe()
        let cfg = WKWebViewConfiguration()
        cfg.setURLSchemeHandler(ReaderScheme(book: book, assets: EbookReader.assets), forURLScheme: "reader")
        cfg.userContentController.add(probe, name: "hbs")
        // exercita as opcoes: erro no apply vira "error: …"
        let opts = EbookOptions(fontSize: 130, flow: "paginated", columns: 2, theme: "sepia", lineHeight: 1.8)
        cfg.userContentController.addUserScript(WKUserScript(
            source: "window.hbsInitial = \(opts.json);", injectionTime: .atDocumentStart, forMainFrameOnly: true))
        let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 800, height: 1000), configuration: cfg)
        probe.web = web
        let name = book.lastPathComponent.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "x"
        return await withCheckedContinuation { c in
            var finished = false
            probe.done = { r in if !finished { finished = true; c.resume(returning: r) } }
            web.load(URLRequest(url: URL(string: "reader://app/hbs-reader.html?name=\(name)")!))
            Task { try? await Task.sleep(for: .seconds(30)); probe.done?("timeout (30 s)") }
            _ = web // mantem vivo ate responder
        }
    }

    nonisolated func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
        MainActor.assumeIsolated {
            guard let d = m.body as? [String: Any], let t = d["type"] as? String else { return }
            if t == "ready" {
                readyTitle = d["title"] as? String ?? ""
                web?.evaluateJavaScript("window.hbs.right()") { [weak self] _, error in
                    if let error { self?.done?("error: seta → \(error.localizedDescription)") }
                }
            }
            if t == "relocate", let title = readyTitle, turned == nil {
                let label = d["label"] as? String ?? ""
                turned = "ready: \(title) · seta → virou para \(label.isEmpty ? "a próxima página" : label)"
                // depois exercita a busca (HBS_PROBE_QUERY, padrao "the")
                let q = ProcessInfo.processInfo.environment["HBS_PROBE_QUERY"] ?? "the"
                web?.evaluateJavaScript("window.hbs.search(\(ReaderController.jsString(q)))") { [weak self] _, error in
                    if let error { self?.done?("error: busca → \(error.localizedDescription)") }
                }
            }
            if t == "search", let list = d["hits"] as? [[String: Any]] {
                if hits == 0 { firstCFI = list.first?["cfi"] as? String }
                hits += list.count
            }
            if t == "searchDone", let turned {
                // marca em amarelo o 1o resultado e pergunta "onde estou" (marcador)
                let cfi = ReaderController.jsString(firstCFI ?? "")
                web?.evaluateJavaScript("window.hbs.setHighlights([\(cfi)]); window.hbs.where()?.cfi ?? ''") {
                    [weak self] r, error in
                    let at = (r as? String).map { $0.isEmpty ? "sem posição" : "posição \($0)" }
                        ?? "erro \(error?.localizedDescription ?? "")"
                    self?.done?("\(turned) · busca: \(self?.hits ?? 0) ocorrência(s) · marcador: \(at)")
                }
            }
            if t == "error" { done?("error: \(d["message"] as? String ?? "")") }
        }
    }
}

/// reader://app/book = bytes do livro; reader://app/<arquivo> = modulo do
/// foliate-js. So le dentro da pasta do foliate (sem `..` pra fora).
final class ReaderScheme: NSObject, WKURLSchemeHandler {
    let book: URL, assets: URL
    init(book: URL, assets: URL) { self.book = book; self.assets = assets }

    func webView(_ w: WKWebView, start task: any WKURLSchemeTask) {
        guard let url = task.request.url,
              let file = ReaderPaths.resolve(url.path, book: book, assets: assets),
              let data = try? Data(contentsOf: file, options: .mappedIfSafe) else {
            task.didFailWithError(URLError(.fileDoesNotExist)); return
        }
        let mime = switch file.pathExtension.lowercased() {
        case "js": "text/javascript"
        case "html": "text/html"
        default: "application/octet-stream"
        }
        task.didReceive(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                        headerFields: ["Content-Type": mime])!)
        task.didReceive(data)
        task.didFinish()
    }
    func webView(_ w: WKWebView, stop task: any WKURLSchemeTask) {}
}
