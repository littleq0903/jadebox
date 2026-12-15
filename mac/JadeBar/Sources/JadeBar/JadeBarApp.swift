import AppKit
import SwiftUI

@main
struct JadeBarApp: App {
    @StateObject private var model = BoxModel()

    init() {
        if let i = CommandLine.arguments.firstIndex(of: "--snapshot"), CommandLine.arguments.count > i + 1 {
            BoxModel.isPreview = true
            Snapshot.render(to: CommandLine.arguments[i + 1])
            exit(0)
        }
    }

    var body: some Scene {
        MenuBarExtra {
            PanelView().environmentObject(model)
        } label: {
            Image(nsImage: StatusIcon.make(phase: model.phase))
            if let t = model.menuBarText { Text(t).monospacedDigit() }
        }
        .menuBarExtraStyle(.window)
    }
}

/// Menu bar glyph: the jadebox mark (design/brand/jadebox-mark-light.svg), blades in the menu bar's text color.
/// The jade cube shows the box: jade when ready, amber while busy, grey when stopped, red on error.
/// Drawn lazily so it follows light and dark menu bars.
enum StatusIcon {
    private static let lid = """
    <path d="M48.5 76.2 L128 29.5 L42.5 65.8 A6.2 6.2 0 1 0 48.5 76.2 Z"/>\
    <path d="M67.5 87.2 L147 40.5 L61.5 76.8 A6.2 6.2 0 1 0 67.5 87.2 Z"/>\
    <path d="M86.5 98.2 L166 51.5 L80.5 87.8 A6.2 6.2 0 1 0 86.5 98.2 Z"/>\
    <path d="M105.5 109.2 L185 62.5 L99.5 98.8 A6.2 6.2 0 1 0 105.5 109.2 Z"/>
    """
    private static let left = """
    <path d="M40.5 103.5 L66 88.5 L37.5 98.5 A3 3 0 1 0 40.5 103.5 Z"/>\
    <path d="M40.5 125.5 L84 100 L37.5 120.5 A3 3 0 1 0 40.5 125.5 Z"/>\
    <path d="M40.5 147.5 L100 112.5 L37.5 142.5 A3 3 0 1 0 40.5 147.5 Z"/>\
    <path d="M40.5 169.5 L106 131 L37.5 164.5 A3 3 0 1 0 40.5 169.5 Z"/>\
    <path d="M59.5 180.5 L106 153 L56.5 175.5 A3 3 0 1 0 59.5 180.5 Z"/>\
    <path d="M78.5 191.5 L106 175 L75.5 186.5 A3 3 0 1 0 78.5 191.5 Z"/>
    """
    private static let right = """
    <path d="M126.2 128.8 L206 82 L118.8 116.2 A7.4 7.4 0 1 0 126.2 128.8 Z"/>\
    <path d="M126.2 150.8 L206 104 L118.8 138.2 A7.4 7.4 0 1 0 126.2 150.8 Z"/>\
    <path d="M126.2 172.8 L206 126 L118.8 160.2 A7.4 7.4 0 1 0 126.2 172.8 Z"/>\
    <path d="M126.2 194.8 L206 148 L118.8 182.2 A7.4 7.4 0 1 0 126.2 194.8 Z"/>\
    <path d="M126.2 216.8 L206 170 L118.8 204.2 A7.4 7.4 0 1 0 126.2 216.8 Z"/>
    """
    nonisolated(unsafe) private static var cache: [String: NSImage] = [:]

    private static func hex(_ c: NSColor, _ k: CGFloat = 1) -> String {
        let c = c.usingColorSpace(.sRGB) ?? c
        func h(_ v: CGFloat) -> String { String(format: "%02x", Int(max(0, min(1, v * k)) * 255)) }
        return "#" + h(c.redComponent) + h(c.greenComponent) + h(c.blueComponent)
    }

    private static func svg(blade: String, phase: Phase) -> NSImage? {
        let key = blade + phase.title
        if let i = cache[key] { return i }
        let faces = phase == .ready ? ["#6adb82", "#22a556", "#15803d"]
                                    : [hex(phase.color, 1.15), hex(phase.color), hex(phase.color, 0.75)]
        let doc = """
        <svg xmlns="http://www.w3.org/2000/svg" viewBox="28 16 186 210" fill="none">\
        <g fill="\(blade)">\(left)</g>\
        <g fill="\(blade)" transform="translate(-7 -11)">\(lid)</g>\
        <polygon points="118,84 142,98 118,112 94,98" fill="\(faces[0])"/>\
        <polygon points="94,98 118,112 118,140 94,126" fill="\(faces[1])"/>\
        <polygon points="142,98 118,112 118,140 142,126" fill="\(faces[2])"/>\
        <g fill="\(blade)" transform="translate(5 7)">\(right)</g></svg>
        """
        let img = NSImage(data: Data(doc.utf8))
        cache[key] = img
        return img
    }

    static func make(phase: Phase) -> NSImage {
        let size = NSSize(width: 15, height: 17)
        let img = NSImage(size: size, flipped: false) { rect in
            let dark = NSAppearance.currentDrawing().bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            svg(blade: dark ? "#ffffff" : "#000000", phase: phase)?.draw(in: rect)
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
        // Menu bar icon in each status, on light and dark bars, at 4x.
        for (name, appearance, bg) in [("light", NSAppearance.Name.aqua, NSColor(white: 0.93, alpha: 1)),
                                       ("dark", NSAppearance.Name.darkAqua, NSColor(white: 0.16, alpha: 1))] {
            let phases: [Phase] = [.ready, .setup, .stopped, .error]
            let k = 4.0, w = 15.0 * k, h = 17.0 * k, pad = 8.0 * k
            let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int((w + pad) * Double(phases.count) + pad),
                                       pixelsHigh: Int(h + 2 * pad), bitsPerSample: 8, samplesPerPixel: 4,
                                       hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                       bytesPerRow: 0, bitsPerPixel: 0)!
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            bg.setFill(); NSRect(x: 0, y: 0, width: rep.pixelsWide, height: rep.pixelsHigh).fill()
            NSAppearance(named: appearance)!.performAsCurrentDrawingAppearance {
                for (i, ph) in phases.enumerated() {
                    StatusIcon.make(phase: ph).draw(in: NSRect(x: pad + Double(i) * (w + pad), y: pad, width: w, height: h))
                }
            }
            NSGraphicsContext.restoreGraphicsState()
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(dir)/menubar-\(name).png"))
        }
        let base = BoxStatus(box: "jade-5090", state: "running", phase: "ready", gpu: "rtx5090",
                             model: "Qwen4-35B-A3B", endpoint: "https://jade-5090.tail1234.ts.net/v1",
                             contextTokens: 1_048_576, hourlyUSD: 1.10, uptimeSeconds: 4320, sessionCostUSD: 1.32,
                             setupLine: nil, completionTokens: 1000, lastDecodeTps: 612, lastPrefillTps: 37200,
                             queue: 0, sshHost: nil, sshUser: nil, oomKills: 0, tsKey: "none", omp: "on",
                             providers: BoxProviders(omp: ProviderState(state: "on", ompDefault: true),
                                                     openbot: ProviderState(state: "off", ompDefault: nil)),
                             queuePosition: nil, runtime: "jade")
        var stopped = base; stopped.state = "stopped"; stopped.phase = "stopped"; stopped.endpoint = nil
        stopped.uptimeSeconds = nil; stopped.sessionCostUSD = nil
        var absent = stopped; absent.phase = "absent"; absent.state = "absent"
        var queued = stopped; queued.phase = "queued"; queued.queuePosition = 1
        var setup = base; setup.phase = "setup"; setup.endpoint = nil
        setup.setupLine = "jade: downloading weights 41% (15.2/37.1 GB)"
        let decode: [Double] = [598, 621, 590, 626, 607, 631, 603, 619, 600, 628, 611, 624, 612]
        let prefill: [Double] = [8100, 12400, 21800, 30900, 35600, 36800, 37000, 37300, 36900, 37200]
        let gpus = [GpuOption(gpu: "rtx5090", title: "RTX 5090", vram: "32 GB", hourlyUSD: 1.10, runtime: "jade"),
                    GpuOption(gpu: "pro6000", title: "RTX PRO 6000", vram: "96 GB", hourlyUSD: 3.19, runtime: "jade"),
                    GpuOption(gpu: "rtx4090", title: "RTX 4090", vram: "24 GB", hourlyUSD: 0.69, runtime: "strata"),
                    GpuOption(gpu: "l4", title: "L4", vram: "24 GB", hourlyUSD: 0.77, runtime: "strata"),
                    GpuOption(gpu: "t4", title: "T4", vram: "16 GB", hourlyUSD: 0.57, runtime: "strata"),
                    GpuOption(gpu: "a100", title: "A100", vram: "40 GB", hourlyUSD: 2.29, runtime: "strata"),
                    GpuOption(gpu: "h100", title: "H100", vram: "80 GB", hourlyUSD: 3.68, runtime: "strata")]
        let two = [BoxSummary(box: "jade-5090", gpu: "rtx5090", gpuTitle: "RTX 5090", state: "running",
                              phase: "running", hourlyUSD: 1.10, queuePosition: nil, runtime: "jade",
                              uptimeSeconds: 4320, sessionCostUSD: 1.32),
                   BoxSummary(box: "strata-4090", gpu: "rtx4090", gpuTitle: "RTX 4090", state: "running",
                              phase: "setup", hourlyUSD: 0.69, queuePosition: nil, runtime: "strata",
                              uptimeSeconds: 540, sessionCostUSD: 0.10),
                   BoxSummary(box: "jade-pro6000", gpu: "pro6000", gpuTitle: "RTX PRO 6000", state: "stopped",
                              phase: "queued", hourlyUSD: 3.19, queuePosition: 2, runtime: "jade")]
        let one = [two[0]]
        // Provider-row variants: both on, only OpenBot, only omp, conflict (error), waiting.
        var bothOn = base
        bothOn.providers = BoxProviders(omp: ProviderState(state: "on", ompDefault: true),
                                        openbot: ProviderState(state: "on", ompDefault: nil))
        var onlyOpenBot = base
        onlyOpenBot.providers = BoxProviders(omp: ProviderState(state: "off", ompDefault: false),
                                             openbot: ProviderState(state: "on", ompDefault: nil))
        var onlyOmp = base
        onlyOmp.providers = BoxProviders(omp: ProviderState(state: "on", ompDefault: false),
                                         openbot: ProviderState(state: "off", ompDefault: nil))
        var conflict = base
        conflict.providers = BoxProviders(omp: ProviderState(state: "error", ompDefault: nil),
                                          openbot: ProviderState(state: "error", ompDefault: nil))
        var waiting = base
        waiting.providers = BoxProviders(omp: ProviderState(state: "off", ompDefault: false),
                                         openbot: ProviderState(state: "off", ompDefault: nil))
        waiting.endpoint = nil
        let states: [(String, BoxStatus, [BoxSummary], Bool)] = [
            ("ready", base, one, false), ("machines", base, two, true), ("models", base, two, false),
            ("stopped", stopped, one, false), ("empty", absent, [], false), ("queued", queued, one, false),
            ("setup", setup, one, false), ("logs", setup, one, true),
            ("models-hf-none", base, two, false), ("models-hf-editing", base, two, false),
            ("models-hf-saved", base, two, false), ("models-hf-error", base, two, false),
            ("models-hf-unavailable", base, two, false), ("machines-strata-consent", base, two, true),
            ("providers-both-on", bothOn, one, false), ("providers-openbot-only", onlyOpenBot, one, false),
            ("providers-omp-only", onlyOmp, one, false), ("providers-conflict", conflict, one, false),
            ("providers-waiting", waiting, one, false)]
        for (name, st, boxes, open) in states {
            let m = BoxModel(preview: st, decode: name == "ready" ? decode : [],
                             prefill: name == "ready" ? prefill : [],
                             boxes: boxes, gpus: gpus, showBoxes: open)
            m.keyKind = name == "empty" ? "none" : "oauth"
            m.tailscale = TailscaleInfo(account: "you@example.com", tailnet: "example.com",
                                        host: "your-mac.tail1234.ts.net.", state: "Running",
                                        credential: m.keyKind ?? "none")
            if name == "models" || name.hasPrefix("models-hf") { m.showModels = true }
            if name == "models-hf-none" { m.hfTokenStatus = "none" }
            if name == "models-hf-editing" { m.hfTokenStatus = "none"; m.editingHfToken = true; m.hfTokenDraft = "hf_…" }
            if name == "models-hf-saved" { m.hfTokenStatus = "saved" }
            if name == "models-hf-error" { m.hfTokenStatus = "none"; m.editingHfToken = true; m.hfTokenDraft = "nope"; m.hfTokenError = "Enter a Hugging Face token starting with hf_." }
            if name == "models-hf-unavailable" { m.hfTokenUnavailable = true }
            if name == "machines-strata-consent" {
                m.hfTokenStatus = "saved"
                m.strataTokenChoice.present(for: "rtx4090")
            }
            if name == "providers-waiting" {
                // Both switches pending for a box without an endpoint: the row shows on.
                m.providerState.intent[.omp] = st.box
                m.providerState.intent[.openbot] = st.box
            }
            if name == "logs" {
                m.logsOpen = true; m.logsFromMachines = true
                m.logLines = (1...30).map { "==> 11:1\($0 % 10):0\($0 % 10) loading layer \($0)/40  vram \(Double($0) * 0.98) GiB" } + ["ok  jade ready"]
            }
            let r = ImageRenderer(content: PanelView().environmentObject(m))
            r.scale = 2
            guard let cg = r.cgImage else { continue }
            let rep = NSBitmapImageRep(cgImage: cg)
            try? rep.representation(using: .png, properties: [:])?
                .write(to: URL(fileURLWithPath: dir).appendingPathComponent("panel-\(name).png"))
        }
    }
}
