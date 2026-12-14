import AppKit
import SwiftUI

@main
struct JadeBarApp: App {
    @StateObject private var model = BoxModel()

    init() {
        if let i = CommandLine.arguments.firstIndex(of: "--snapshot"), CommandLine.arguments.count > i + 1 {
            Snapshot.render(to: CommandLine.arguments[i + 1])
            exit(0)
        }
    }

    var body: some Scene {
        MenuBarExtra {
            PanelView().environmentObject(model)
        } label: {
            Image(nsImage: StatusIcon.make(phase: model.phase))
        }
        .menuBarExtraStyle(.window)
    }
}

/// Menu bar glyph: three slanted strokes in the menu bar's text color, then a status pip.
/// Drawn lazily so it follows light and dark menu bars.
enum StatusIcon {
    static func make(phase: Phase) -> NSImage {
        let size = NSSize(width: 25, height: 16)
        let img = NSImage(size: size, flipped: true) { _ in
            // 24-unit viewBox strokes scaled into a 15 x 14 box, vertically centered.
            let sx = 15.0 / 24, sy = 14.0 / 24, oy = 1.0
            NSColor.labelColor.setStroke()
            for (x1, x2) in [(4.0, 10.0), (9.0, 15.0), (14.0, 20.0)] {
                let p = NSBezierPath()
                p.move(to: NSPoint(x: x1 * sx, y: 18 * sy + oy))
                p.line(to: NSPoint(x: x2 * sx, y: 6 * sy + oy))
                p.lineWidth = 1.5
                p.lineCapStyle = .round
                p.stroke()
            }
            phase.color.setFill()
            NSBezierPath(ovalIn: NSRect(x: 20, y: 5.5, width: 5, height: 5)).fill()
            return true
        }
        img.isTemplate = false
        img.accessibilityDescription = "JadeBar: \(phase.title)"
        return img
    }
}

/// `JadeBar --snapshot DIR` writes panel PNGs for each state, for comparing against the design.
@MainActor
enum Snapshot {
    static func render(to dir: String) {
        let base = BoxStatus(box: "jade-5090", state: "running", phase: "ready", gpu: "rtx5090",
                             model: "Qwen4-35B-A3B", endpoint: "https://jade-5090.tail1234.ts.net/v1",
                             contextTokens: 1_048_576, hourlyUSD: 1.10, uptimeSeconds: 4320, sessionCostUSD: 1.32,
                             setupLine: nil, completionTokens: 1000, lastDecodeTps: 612, lastPrefillTps: 37200,
                             queue: 0, sshHost: nil, sshUser: nil, oomKills: 0, tsKey: "none", omp: "on",
                             queuePosition: nil)
        var stopped = base; stopped.state = "stopped"; stopped.phase = "stopped"; stopped.endpoint = nil
        stopped.uptimeSeconds = nil; stopped.sessionCostUSD = nil
        var absent = stopped; absent.phase = "absent"; absent.state = "absent"
        var queued = stopped; queued.phase = "queued"; queued.queuePosition = 1
        var setup = base; setup.phase = "setup"; setup.endpoint = nil
        setup.setupLine = "jade: downloading weights 41% (15.2/37.1 GB)"
        let decode: [Double] = [598, 621, 590, 626, 607, 631, 603, 619, 600, 628, 611, 624, 612]
        let prefill: [Double] = [8100, 12400, 21800, 30900, 35600, 36800, 37000, 37300, 36900, 37200]
        let states: [(String, BoxStatus)] = [("ready", base), ("stopped", stopped), ("absent", absent),
                                             ("queued", queued), ("setup", setup)]
        for (name, st) in states {
            let m = BoxModel(preview: st, decode: name == "ready" ? decode : [],
                             prefill: name == "ready" ? prefill : [])
            let r = ImageRenderer(content: PanelView().environmentObject(m))
            r.scale = 2
            guard let cg = r.cgImage else { continue }
            let rep = NSBitmapImageRep(cgImage: cg)
            try? rep.representation(using: .png, properties: [:])?
                .write(to: URL(fileURLWithPath: dir).appendingPathComponent("panel-\(name).png"))
        }
    }
}
