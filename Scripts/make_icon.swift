import AppKit

// Gera Icon.iconset: quadrado arredondado laranja + glifo de livros branco.
// Uso: swift Scripts/make_icon.swift <dir_de_saída> && iconutil -c icns <dir>

let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "Icon.iconset"
let fm = FileManager.default
try? fm.createDirectory(atPath: out, withIntermediateDirectories: true)

func render(_ px: Int) -> Data? {
    let sz = CGFloat(px)
    let img = NSImage(size: NSSize(width: sz, height: sz), flipped: false) { rect in
        let path = NSBezierPath(
            roundedRect: rect.insetBy(dx: sz * 0.02, dy: sz * 0.02),
            xRadius: sz * 0.22, yRadius: sz * 0.22)
        NSGradient(colors: [
            NSColor.systemOrange,
            NSColor.systemOrange.blended(withFraction: 0.4, of: .systemRed)!,
        ])!.draw(in: path, angle: -90)
        if let sym = NSImage(systemSymbolName: "books.vertical.fill",
                             accessibilityDescription: nil)?
            .withSymbolConfiguration(
                NSImage.SymbolConfiguration(pointSize: sz * 0.5, weight: .bold)
                    .applying(.init(paletteColors: [.white]))) {
            let r = sym.size
            sym.draw(in: NSRect(x: rect.midX - r.width / 2,
                                y: rect.midY - r.height / 2,
                                width: r.width, height: r.height))
        }
        return true
    }
    guard let tiff = img.tiffRepresentation,
          let rep = NSBitmapImageRep(data: tiff)
    else { return nil }
    return rep.representation(using: .png, properties: [:])
}

let files: [(String, Int)] = [
    ("icon_16x16.png", 16), ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32), ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128), ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256), ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512), ("icon_512x512@2x.png", 1024),
]
for (name, px) in files {
    guard let png = render(px) else { fatalError("render \(px) falhou") }
    try png.write(to: URL(fileURLWithPath: "\(out)/\(name)"))
}
print("iconset em \(out)")
