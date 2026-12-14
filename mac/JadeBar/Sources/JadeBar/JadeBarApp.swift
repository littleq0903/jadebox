import AppKit
import SwiftUI

@main
struct JadeBarApp: App {
    @StateObject private var model = BoxModel()

    var body: some Scene {
        MenuBarExtra {
            PanelView().environmentObject(model)
        } label: {
            Image(nsImage: StatusIcon.make(phase: model.phase))
        }
        .menuBarExtraStyle(.window)
    }
}

/// Menu bar glyph: a chip in the menu bar's text color with a status dot. Drawn lazily so it follows light/dark.
enum StatusIcon {
    static func make(phase: Phase) -> NSImage {
        let size = NSSize(width: 20, height: 16)
        let img = NSImage(size: size, flipped: false) { rect in
            let config = NSImage.SymbolConfiguration(pointSize: 13, weight: .medium)
                .applying(.init(paletteColors: [.labelColor]))
            let name = phase == .stopped || phase == .absent ? "cpu" : "cpu.fill"
            if let sym = NSImage(systemSymbolName: name, accessibilityDescription: phase.title)?
                .withSymbolConfiguration(config) {
                let s = sym.size
                sym.draw(in: NSRect(x: 0, y: (rect.height - s.height) / 2, width: s.width, height: s.height))
            }
            let dot = NSRect(x: rect.width - 7, y: 0.5, width: 6.5, height: 6.5)
            NSColor.windowBackgroundColor.setFill()
            NSBezierPath(ovalIn: dot.insetBy(dx: -1, dy: -1)).fill()
            phase.color.setFill()
            NSBezierPath(ovalIn: dot).fill()
            return true
        }
        img.isTemplate = false
        return img
    }
}
