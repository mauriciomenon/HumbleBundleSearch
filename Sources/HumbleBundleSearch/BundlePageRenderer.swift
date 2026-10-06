import WebKit
import LibraryCore

/// Render de pagina nova do Humble: os bundles recentes montam a lista de
/// itens em React — o HTML estatico nao tem tier_item_data nem titulos,
/// e o endpoint de dados fica atras de Cloudflare (403 pra URLSession).
/// WKWebView executa o JS como navegador de verdade; depois lemos o DOM.
@MainActor
enum BundlePageRenderer {
    /// Extrai titulos do DOM renderizado, aguardando ate ~15s o React
    /// montar os itens. Retorna [] se nada aparecer (pagina fora, login
    /// exigido, Turnstile) — o chamador decide a mensagem.
    static func fetchTitles(_ url: URL) async -> [String] {
        // so http(s) — file:///etc/passwd renderizado num webview
        // nao e algo que a ferramenta deva fazer
        guard url.scheme == "https" || url.scheme == "http"
        else { return [] }
        // nao-persistente: cookies/trackers da pagina nao acumulam
        // entre renders nem encostam na sessao do usuario
        let conf = WKWebViewConfiguration()
        conf.websiteDataStore = .nonPersistent()
        let web = WKWebView(
            frame: NSRect(x: 0, y: 0, width: 1280, height: 900),
            configuration: conf)
        web.load(URLRequest(url: url))
        // o WKWebView precisa continuar vivo ate o fim do loop
        defer { web.stopLoading(); _ = web }
        var best: [String] = []
        var lastCount = 0, stable = 0
        for _ in 0..<30 {
            try? await Task.sleep(for: .milliseconds(500))
            if Task.isCancelled { break }
            guard let raw = try? await web.evaluateJavaScript(extractJS)
                    as? String else { continue }
            var seen = Set<String>()
            let titles = raw.split(separator: "\n")
                .map { String($0).trimmingCharacters(in: .whitespaces) }
                .filter {
                    // isBundleName so vale pro og:title — aqui derrubava
                    // livro de verdade ("Humble Pi", "Bundle of Trouble")
                    !$0.isEmpty && !BundleScraper.isJunk($0)
                        && seen.insert(LibraryDatabase.normalizeTitle($0)).inserted
                }
            if titles.count > best.count { best = titles }
            // React monta itens em lotes — so sai quando o count nao
            // muda entre dois polls seguidos (senao captura parcial)
            if titles.count == lastCount, titles.count >= 2 {
                stable += 1
                if stable >= 2 { break }
            } else {
                stable = 0
            }
            lastCount = titles.count
        }
        return best
    }

    /// Familia de seletores dos layouts de bundle conhecidos + alt das
    /// imagens de capa (carrega o titulo do livro). O ruido e filtrado
    /// depois por isJunk/isBundleName — melhor trazer demais que faltar.
    private static let extractJS = """
    (function(){
      var sels=['.item-title','[class*="item-title"]','[class*="itemTitle"]',
                '.dd-image-box-caption','[class*="tier-item"] [class*="title"]',
                'figcaption','.item-name','[class*="tile-title"]',
                '[class*="tileTitle"]','[data-testid*="title"]'];
      var out=[];
      sels.forEach(function(s){
        document.querySelectorAll(s).forEach(function(e){
          var t=(e.textContent||'').trim(); if(t.length>4) out.push(t);});
      });
      document.querySelectorAll('img[alt]').forEach(function(i){
        var t=(i.getAttribute('alt')||'').trim();
        if(t.length>4 && !/logo|banner|icon|avatar|humble|badge/i.test(t))
          out.push(t);
      });
      return out.join('\\n');
    })()
    """
}
