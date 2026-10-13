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
    @State private var position = ""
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
                Button("Abrir no app padrão") { NSWorkspace.shared.open(URL(fileURLWithPath: target.path)) }
                Button("Revelar") {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: target.path)])
                }
            }
            .padding(8)
            optionsBar
            Divider()
            switch target.kind {
            case .pdf:
                PDFReader(url: URL(fileURLWithPath: target.path), mode: pdfMode, zoom: $pdfZoom, turn: $turn)
                pageBar
            case .ebook:
                EbookReader(url: URL(fileURLWithPath: target.path), options: ebookOptions,
                            position: $position, turn: $turn)
                    .id(target.path)
                pageBar
            case .external:
                ContentUnavailableView {
                    Label("\(target.format.uppercased()) não tem leitor interno", systemImage: "doc")
                } actions: {
                    Button("Abrir no app padrão") {
                        NSWorkspace.shared.open(URL(fileURLWithPath: target.path))
                    }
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
    enum Zoom { case none, fit, `in`, out }

    func makeNSView(context: Context) -> PDFView {
        let v = PDFView()
        v.autoScales = true
        v.document = PDFDocument(url: url)
        apply(v)
        return v
    }
    func updateNSView(_ v: PDFView, context: Context) {
        if v.document?.documentURL != url { v.document = PDFDocument(url: url) }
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

    /// foliate-js no .app (Contents/Resources/foliate) ou, em `swift run`,
    /// direto da pasta do codigo.
    static let assets: URL = {
        if let u = Bundle.main.resourceURL?.appendingPathComponent("foliate"),
           FileManager.default.fileExists(atPath: u.appendingPathComponent("view.js").path) { return u }
        return URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Resources/foliate")
    }()

    func makeCoordinator() -> Coordinator { Coordinator(position: $position) }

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
        init(position: Binding<String>) { self.position = position }

        func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
            guard let d = m.body as? [String: Any] else { return }
            if d["type"] as? String == "relocate", let f = d["fraction"] as? Double {
                let label = (d["label"] as? String).map { $0.isEmpty ? "" : " · \($0)" } ?? ""
                position.wrappedValue = "\(Int((f * 100).rounded()))%\(label)"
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
            if t == "relocate", let title = readyTitle {
                let label = d["label"] as? String ?? ""
                done?("ready: \(title) · seta → virou para \(label.isEmpty ? "a próxima página" : label)")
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
