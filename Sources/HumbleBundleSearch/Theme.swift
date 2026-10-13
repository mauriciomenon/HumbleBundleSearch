import SwiftUI
import ImageIO
import LibraryCore

/// Tema = cor de destaque. Fundo/superfície/texto seguem claro/escuro
/// do sistema (picker "Aparência") — os temas famosos entram pelo accent.
enum AppTheme: String, CaseIterable, Identifiable {
    case padrao, dracula, gruvbox, everforest, xp, paper, mint,
         tokyoNight, monokai, dark

    var id: String { rawValue }

    var name: String {
        switch self {
        case .padrao: "Padrão"
        case .dracula: "Dracula"
        case .gruvbox: "Gruvbox"
        case .everforest: "Everforest"
        case .xp: "XP"
        case .paper: "Paper"
        case .mint: "Mint"
        case .tokyoNight: "Tokyo Night"
        case .monokai: "Monokai"
        case .dark: "Dark"
        }
    }

    /// Accent canônico de cada paleta, com tom próprio pra claro e escuro:
    /// o tom de fundo escuro (laranja do sistema, amarelo gruvbox…) ficava
    /// lavado e ilegível sobre fundo branco. Claro usa a variante "light"
    /// oficial da paleta quando existe (gruvbox light, Alucard, Tokyo Day).
    var accent: Color {
        let (light, dark): (UInt32, UInt32) = switch self {
        case .padrao: (0xC2410C, 0xFF9F0A)      // laranja queimado / system
        case .dracula: (0x644AC9, 0xBD93F9)     // purple
        case .gruvbox: (0xB57614, 0xFABD2F)     // yellow
        case .everforest: (0x8DA101, 0xA7C080)  // green
        case .xp: (0x0054E3, 0x3D8BFF)          // Luna blue
        case .paper: (0x005F87, 0x5FAFD7)       // PaperColor blue
        case .mint: (0x2A8C68, 0x3EB489)        // mint green
        case .tokyoNight: (0x2E7DE9, 0x7AA2F7)  // blue
        case .monokai: (0xD0105C, 0xF92672)     // pink
        case .dark: (0x007AFF, 0x0A84FF)        // system blue
        }
        return Color(nsColor: NSColor(name: nil) { ap in
            let isDark = ap.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return NSColor(Color(hex: isDark ? dark : light))
        })
    }

    /// Tema ativo — persistido em `appTheme` (Ajustes).
    static var current: AppTheme {
        AppTheme(rawValue: PrefStore.shared
                    .get("appTheme", as: String.self) ?? "") ?? .padrao
    }
}

/// #RRGGBB
extension Color {
    init(hex: UInt32) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255)
    }
}

/// Design tokens + componentes visuais compartilhados.
/// Nativo apenas — fonte rounded do sistema, gradientes e materials;
/// um pacote de UI não acrescentaria nada que isso não cubra.
enum Palette {
    /// Lido a cada eval de view — a raiz observa @Pref("appTheme"),
    /// então trocar o tema re-renderiza a árvore inteira com a cor nova.
    static var accent: Color { AppTheme.current.accent }
}

/// Fator de escala da UI (menus "…"): ±15% por passo, persistido em
/// `uiFontSize`. Lido em body-eval — a raiz segura @Pref da mesma
/// chave, então toda a árvore re-renderiza quando o passo muda.
func uiScale() -> Double {
    pow(1.15, Double(PrefStore.shared.get("uiFontSize", as: Int.self) ?? 0))
}

/// Tamanho base de cada TextStyle no macOS (NSFont.preferredFont).
/// Dynamic Type não existe no macOS — `dynamicTypeSize`/`sizeCategory`
/// não movem texto aqui — então a escala é manual: fonte de tamanho fixo
/// = base × uiScale().
func uiPointSize(_ style: Font.TextStyle) -> CGFloat {
    let base: CGFloat = switch style {
    case .largeTitle: 26
    case .title: 22
    case .title2: 17
    case .title3: 15
    case .headline, .body: 13
    case .callout: 12
    case .subheadline: 11
    case .footnote, .caption, .caption2: 10
    default: 13
    }
    return base * uiScale()
}

/// Fonte rounded escalada — mesmo papel de antes, agora com tamanho fixo
/// calculado pra responder ao "Aumentar/Diminuir fonte".
func rounded(_ style: Font.TextStyle, weight: Font.Weight = .semibold) -> Font {
    .system(size: uiPointSize(style), weight: weight, design: .rounded)
}

/// Fonte plain escalada — substitui `.font(.caption)` & cia. nos textos
/// que não vão por `rounded()`.
func uiStyle(_ style: Font.TextStyle, weight: Font.Weight = .regular) -> Font {
    .system(size: uiPointSize(style), weight: weight)
}

/// Badge de formato — monocromático no accent do tema (laranja): a cor
/// por formato competia com a identidade visual na lista da biblioteca.
struct FormatChip: View {
    let format: String
    var selected = false
    /// Com acao, o chip e botao (abre o arquivo no leitor da direita).
    var action: (() -> Void)?

    init(format: String, selected: Bool = false, action: (() -> Void)? = nil) {
        self.format = format; self.selected = selected; self.action = action
    }

    private var label: some View {
        Text(format.uppercased())
            .font(rounded(.caption2, weight: .bold))
            .padding(.horizontal, 7).padding(.vertical, 3)
            .background(Palette.accent.opacity(selected ? 1 : 0.16), in: .capsule)
            .foregroundStyle(selected ? Color.white : Palette.accent)
    }

    var body: some View {
        if let action {
            Button(action: action) { label }
                .buttonStyle(.plain)
                .contentShape(.capsule)
                .help("Abrir o \(format.uppercased()) aqui")
                .onHover { inside in
                    if inside { NSCursor.pointingHand.push() } else { NSCursor.pop() }
                }
        } else {
            label
        }
    }
}

/// "Capa" simbólica — retângulo com gradiente do accent + glifo.
struct BookBadge: View {
    let format: String
    var size: CGFloat = 34
    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.22)
            .fill(LinearGradient(colors: [Palette.accent,
                                          Palette.accent.opacity(0.55)],
                                 startPoint: .topLeading, endPoint: .bottomTrailing))
            .frame(width: size, height: size * 1.35)
            .overlay {
                Image(systemName: "book.closed.fill")
                    .font(.system(size: size * 0.42))
                    .foregroundStyle(.white.opacity(0.95))
            }
            .shadow(color: Palette.accent.opacity(0.35), radius: 3, y: 2)
    }
}

/// Passo de fonte da UI: 0 = tamanho padrão atual, ±1/±2 escala ~15%
/// por passo via `uiScale()`/`uiPointSize()` — Dynamic Type não existe
/// no macOS, então o ambiente `\.dynamicTypeSize` era um no-op.

/// Itens "Aumentar / Diminuir / Tamanho padrão" — encaixe nos menus "…"
/// dos cards e no menu Filtros.
struct FontSizeMenuItems: View {
    @Pref("uiFontSize") var step = 0
    var body: some View {
        Button("Aumentar fonte") { step = min(2, step + 1) }
            .disabled(step >= 2)
        Button("Diminuir fonte") { step = max(-2, step - 1) }
            .disabled(step <= -2)
        Button("Tamanho padrão") { step = 0 }
            .disabled(step == 0)
    }
}

/// Capa real via URL com BookBadge de fallback. O cache em disco
/// (CoverStore, LibraryCore) é preenchido em massa pelo enrich; aqui só
/// lemos — se faltar, baixa uma vez como fallback.
/// Miniaturas de capa já reduzidas ao tamanho exibido. Antes cada badge
/// de 34pt decodificava a capa inteira (PDF extraído = 900×1600, ~6 MB
/// de bitmap) e relia o disco a cada re-init da view — picos de RAM ao
/// rolar listas e abrir bundles. Cache limitado; o sistema esvazia sob
/// pressão de memória.
enum CoverThumbs {
    nonisolated(unsafe) private static let cache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.totalCostLimit = 48 << 20 // bytes de bitmap
        return c
    }()

    /// URLs que ja falharam nesta sessao (placeholder do OL, 404) — sem
    /// isto cada aparicao da linha na tela refazia o download.
    nonisolated(unsafe) private static var failedURLs = Set<URL>()
    @MainActor static func failed(_ url: URL) -> Bool { failedURLs.contains(url) }
    @MainActor static func markFailed(_ url: URL) { failedURLs.insert(url) }

    /// Lado maior em pixels: altura do badge × 2 (Retina).
    static func maxPixels(_ size: CGFloat) -> Int { Int(size * 1.35 * 2) }

    static func image(for url: URL, size: CGFloat) -> NSImage? {
        let key = "\(maxPixels(size))|\(url.absoluteString)" as NSString
        if let hit = cache.object(forKey: key) { return hit }
        guard let data = CoverStore.cached(url),
              let img = downsample(data, size: size) else { return nil }
        cache.setObject(img, forKey: key, cost: maxPixels(size) * maxPixels(size) * 3)
        return img
    }

    /// Decodifica direto no tamanho final — o bitmap cheio nunca existe.
    static func downsample(_ data: Data, size: CGFloat) -> NSImage? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceShouldCacheImmediately: true,
                  kCGImageSourceThumbnailMaxPixelSize: maxPixels(size),
              ] as CFDictionary)
        else { return nil }
        return NSImage(cgImage: cg, size: .zero)
    }
}

struct CoverBadge: View {
    let cover: URL?
    let format: String
    var size: CGFloat = 34
    @State private var image: NSImage?

    init(cover: URL?, format: String, size: CGFloat = 34) {
        self.cover = cover; self.format = format; self.size = size
        // cache hit é síncrono — sem flash de fallback nem no ImageRenderer
        _image = State(wrappedValue: cover.flatMap {
            CoverThumbs.image(for: $0, size: size)
        })
    }

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().scaledToFill()
                    .frame(width: size, height: size * 1.35)
                    .clipShape(RoundedRectangle(cornerRadius: size * 0.22))
                    .shadow(color: .black.opacity(0.25), radius: 3, y: 2)
            } else {
                BookBadge(format: format, size: size)
            }
        }
        .task(id: cover) {
            image = nil
            guard let cover else { return }
            if let hit = CoverThumbs.image(for: cover, size: size) {
                image = hit
                return
            }
            // so https sai pela rede — file:// leria arquivo local e
            // http:// vaza em claro; book:// e custom:// nao sao remotos.
            // Rede ao exibir e opcional (Ajustes) e uma URL que ja falhou
            // nao e rebaixada a cada vez que a linha aparece na tela
            guard cover.scheme == "https",
                  AutomationPrefs.fetchCoversOnDisplay,
                  !CoverThumbs.failed(cover) else { return }
            // RateGate: rolar a lista disparava rajada de capas
            guard let (data, _) = try? await RateGate.shared.data(from: cover),
                  data.count > 500, // placeholder em branco do OpenLibrary
                  let ni = CoverThumbs.downsample(data, size: size)
            else {
                if !Task.isCancelled { CoverThumbs.markFailed(cover) }
                return
            }
            try? CoverStore.store(data, for: cover)
            image = ni
        }
    }
}

/// Campo de metadado: rótulo pequeno + valor.
struct MetaField: View {
    let label: String
    /// nil/vazio: o campo continua na ficha, só que sem dado ("—").
    let value: String?
    var body: some View {
        let has = value?.isEmpty == false
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(uiStyle(.caption2, weight: .medium))
                .foregroundStyle(.secondary).textCase(.uppercase)
            Text(has ? value! : "—").font(uiStyle(.callout))
                .foregroundStyle(has ? AnyShapeStyle(.primary) : AnyShapeStyle(.tertiary))
                .textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Card de estatística (título + valor grande + ícone colorido).
struct StatCard: View {
    let title: String
    let value: String
    let icon: String
    let tint: Color
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: icon)
                .font(uiStyle(.caption, weight: .medium))
                .foregroundStyle(tint.opacity(0.9))
                .symbolRenderingMode(.hierarchical)
            Text(value)
                .font(rounded(.title2, weight: .bold))
                .monospacedDigit()
                .foregroundStyle(tint)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tint.opacity(0.10), in: .rect(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(tint.opacity(0.25), lineWidth: 1)
        }
    }
}

/// Cartão de seção para telas de detalhe. `trailing` recebe as ações da
/// seção (menu "…" etc.) — fica no cabeçalho, com Spacer de guarda pra
/// não colar no título.
struct SectionCard<Content: View, Trailing: View>: View {
    let title: String
    let icon: String
    @ViewBuilder var trailing: () -> Trailing
    @ViewBuilder var content: () -> Content

    init(title: String, icon: String,
         @ViewBuilder trailing: @escaping () -> Trailing,
         @ViewBuilder content: @escaping () -> Content) {
        self.title = title; self.icon = icon
        self.trailing = trailing; self.content = content
    }

    init(title: String, icon: String,
         @ViewBuilder content: @escaping () -> Content) where Trailing == EmptyView {
        self.init(title: title, icon: icon, trailing: { EmptyView() },
                  content: content)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                // icone na cor do tema, titulo neutro: o tema aparece na
                // ficha toda sem pintar texto
                Label {
                    Text(title).foregroundStyle(.secondary)
                } icon: {
                    Image(systemName: icon).foregroundStyle(Palette.accent)
                        .symbolRenderingMode(.hierarchical)
                }
                .font(uiStyle(.subheadline, weight: .semibold))
                Spacer(minLength: 12)
                trailing()
            }
            content()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        // fundo com um toque do tema (4%) e borda levemente tingida
        .background {
            RoundedRectangle(cornerRadius: 14).fill(Color(.controlBackgroundColor))
                .overlay(RoundedRectangle(cornerRadius: 14).fill(Palette.accent.opacity(0.04)))
        }
        .overlay {
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(Palette.accent.opacity(0.14), lineWidth: 1)
        }
    }
}
