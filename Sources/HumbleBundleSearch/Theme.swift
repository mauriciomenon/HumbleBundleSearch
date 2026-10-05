import CryptoKit
import SwiftUI

/// Design tokens + componentes visuais compartilhados.
/// Nativo apenas — fonte rounded do sistema, gradientes e materials;
/// um pacote de UI não acrescentaria nada que isso não cubra.
enum Palette {
    static let accent = Color.orange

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

func rounded(_ style: Font.TextStyle, weight: Font.Weight = .semibold) -> Font {
    .system(style, design: .rounded, weight: weight)
}

/// Badge colorido de formato de arquivo.
struct FormatChip: View {
    let format: String
    var body: some View {
        Text(format.uppercased())
            .font(rounded(.caption2, weight: .bold))
            .padding(.horizontal, 7).padding(.vertical, 3)
            .background(Palette.format(format).opacity(0.16), in: .capsule)
            .foregroundStyle(Palette.format(format))
    }
}

/// "Capa" simbólica — retângulo com gradiente da cor do formato + glifo.
struct BookBadge: View {
    let format: String
    var size: CGFloat = 34
    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.22)
            .fill(LinearGradient(colors: [Palette.format(format),
                                          Palette.format(format).opacity(0.55)],
                                 startPoint: .topLeading, endPoint: .bottomTrailing))
            .frame(width: size, height: size * 1.35)
            .overlay {
                Image(systemName: "book.closed.fill")
                    .font(.system(size: size * 0.42))
                    .foregroundStyle(.white.opacity(0.95))
            }
            .shadow(color: Palette.format(format).opacity(0.35), radius: 3, y: 2)
    }
}

/// Cache em disco de capas — AsyncImage re-baixava a cada scroll.
enum CoverCache {
    private static var dir: URL {
        let url = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("HumbleBundleSearch/covers", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private static func file(for url: URL) -> URL {
        let name = Insecure.MD5.hash(data: Data(url.absoluteString.utf8))
            .map { String(format: "%02x", $0) }.joined()
        return dir.appendingPathComponent(name)
    }

    static func cached(_ url: URL) -> NSImage? {
        guard let data = try? Data(contentsOf: file(for: url)) else { return nil }
        return NSImage(data: data)
    }

    static func store(_ data: Data, for url: URL) {
        try? data.write(to: file(for: url))
    }
}

/// Capa real via URL (Google Books / OpenLibrary) com BookBadge de fallback.
/// Baixa uma vez e cacheia em disco; `.task(id:)` lida com reuso de célula.
struct CoverBadge: View {
    let cover: URL?
    let format: String
    var size: CGFloat = 34
    @State private var image: NSImage?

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
            if let hit = CoverCache.cached(cover) { image = hit; return }
            guard let (data, _) = try? await URLSession.shared.data(from: cover),
                  let ni = NSImage(data: data) else { return }
            CoverCache.store(data, for: cover)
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
            Text(label).font(.caption2.weight(.medium))
                .foregroundStyle(.secondary).textCase(.uppercase)
            Text(value).font(.callout).textSelection(.enabled)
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
                .font(.caption.weight(.medium))
                .foregroundStyle(tint.opacity(0.9))
                .symbolRenderingMode(.hierarchical)
            Text(value)
                .font(.system(.title2, design: .rounded, weight: .bold))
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

/// Cartão de seção para telas de detalhe.
struct SectionCard<Content: View>: View {
    let title: String
    let icon: String
    @ViewBuilder var content: () -> Content
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(title, systemImage: icon)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
                .symbolRenderingMode(.hierarchical)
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
