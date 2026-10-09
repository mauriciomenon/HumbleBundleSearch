import SwiftUI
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

    /// Accent canônico de cada paleta.
    var accent: Color {
        switch self {
        case .padrao: .orange
        case .dracula: Color(hex: 0xBD93F9)      // purple
        case .gruvbox: Color(hex: 0xFABD2F)      // yellow
        case .everforest: Color(hex: 0xA7C080)   // green
        case .xp: Color(hex: 0x0054E3)           // Luna blue
        case .paper: Color(hex: 0x005F87)        // PaperColor blue
        case .mint: Color(hex: 0x3EB489)         // mint green
        case .tokyoNight: Color(hex: 0x7AA2F7)   // blue
        case .monokai: Color(hex: 0xF92672)      // pink
        case .dark: Color(hex: 0x0A84FF)         // system dark blue
        }
    }

    /// Tema ativo — persistido em `appTheme` (Ajustes).
    static var current: AppTheme {
        AppTheme(rawValue: UserDefaults.standard
                    .string(forKey: "appTheme") ?? "") ?? .padrao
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
    /// Lido a cada eval de view — a raiz observa @AppStorage("appTheme"),
    /// então trocar o tema re-renderiza a árvore inteira com a cor nova.
    static var accent: Color { AppTheme.current.accent }

    static func format(_ fmt: String) -> Color {
        switch fmt.lowercased() {
        case "pdf": .red
        case "epub", "epub3": .green
        case "mobi", "azw3", "kf8": .orange
        case "cbz", "cbr": .purple
        case "mp3", "m4b", "flac", "audiobook": .blue
        case "mp4", "video", "zip", "mobi_zip": .teal
        case "book", "work": .indigo
        default: .secondary
        }
    }
}

/// Fator de escala da UI (menus "…"): ±15% por passo, persistido em
/// `uiFontSize`. Lido em body-eval — a raiz segura @AppStorage da mesma
/// chave, então toda a árvore re-renderiza quando o passo muda.
func uiScale() -> Double {
    pow(1.15, Double(UserDefaults.standard.integer(forKey: "uiFontSize")))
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
    var body: some View {
        Text(format.uppercased())
            .font(rounded(.caption2, weight: .bold))
            .padding(.horizontal, 7).padding(.vertical, 3)
            .background(Palette.accent.opacity(0.16), in: .capsule)
            .foregroundStyle(Palette.accent)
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
    @AppStorage("uiFontSize") var step = 0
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
struct CoverBadge: View {
    let cover: URL?
    let format: String
    var size: CGFloat = 34
    @State private var image: NSImage?

    init(cover: URL?, format: String, size: CGFloat = 34) {
        self.cover = cover; self.format = format; self.size = size
        // cache hit é síncrono — sem flash de fallback nem no ImageRenderer
        _image = State(wrappedValue: cover
            .flatMap(CoverStore.cached).flatMap { NSImage(data: $0) })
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
            if let hit = CoverStore.cached(cover) {
                image = NSImage(data: hit)
                return
            }
            // so https sai pela rede — file:// leria arquivo local e
            // http:// vaza em claro; book:// e custom:// nao sao remotos
            guard cover.scheme == "https",
                  // RateGate: rolar a lista disparava rajada de capas
                  let (data, _) = try? await RateGate.shared.data(from: cover),
                  data.count > 500,
                  let ni = NSImage(data: data) else { return }
            try? CoverStore.store(data, for: cover)
            image = ni
        }
    }
}

/// Campo de metadado: rótulo pequeno + valor.
struct MetaField: View {
    let label: String
    let value: String
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(uiStyle(.caption2, weight: .medium))
                .foregroundStyle(.secondary).textCase(.uppercase)
            Text(value).font(uiStyle(.callout)).textSelection(.enabled)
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
                Label(title, systemImage: icon)
                    .font(uiStyle(.subheadline, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .symbolRenderingMode(.hierarchical)
                Spacer(minLength: 12)
                trailing()
            }
            content()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.controlBackgroundColor), in: .rect(cornerRadius: 14))
        .overlay {
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        }
    }
}
