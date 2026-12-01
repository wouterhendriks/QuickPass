/* swift scripts/make-tray-icon.swift src-tauri/icons/tray.png */
import AppKit

// The Swift app's menu bar symbol, rendered at 2x as a template PNG for the Tauri tray.
let config = NSImage.SymbolConfiguration(pointSize: 30, weight: .regular)
guard let symbol = NSImage(systemSymbolName: "key.viewfinder", accessibilityDescription: nil)?.withSymbolConfiguration(config) else { exit(1) }
let size = NSSize(width: 44, height: 44)
let image = NSImage(size: size, flipped: false) { rect in
    let s = symbol.size
    symbol.draw(in: NSRect(x: (rect.width - s.width) / 2, y: (rect.height - s.height) / 2, width: s.width, height: s.height))
    return true
}
guard let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
      let png = rep.representation(using: .png, properties: [:]) else { exit(1) }
try png.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
