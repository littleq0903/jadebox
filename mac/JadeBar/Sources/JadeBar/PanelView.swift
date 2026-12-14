import SwiftUI

struct PanelView: View {
    @EnvironmentObject var model: BoxModel

    private var s: BoxStatus? { model.status }
    private var phase: Phase { model.phase }

    var body: some View {
        VStack(spacing: 0) {
            header
            if model.showBoxes || (model.boxes.isEmpty && model.busy == nil) { boxList }
            if model.needsKey { keyRow }
            field("Endpoint", s?.endpoint, key: "ep")
            field("Model", s?.model ?? "Qwen4-35B-A3B", key: "model")
            metric("Last decode", s?.lastDecodeTps, model.decodeHistory, Theme.decodeLine, delay: 0.18)
            metric("Prefill", s?.lastPrefillTps, model.prefillHistory, Theme.prefillLine, delay: 0.33)
            usage
            if s?.omp != nil, s?.omp != "absent" { ompRow }
            if let err = model.lastError { errorRow(err) }
            actions
            if model.logsOpen { logsDrawer }
            footer
        }
        .frame(width: 340)
        .background(Theme.panel)
        .environment(\.colorScheme, .dark)
        .animation(.easeOut(duration: 0.2), value: phase)
    }

    // MARK: header

    private var header: some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 7) {
                    StatusDot(phase: phase)
                    Button { model.showBoxes.toggle() } label: {
                        HStack(spacing: 5) {
                            Text(model.boxes.isEmpty && model.busy == nil ? "jadebox" : model.selected ?? s?.box ?? "jadebox")
                                .font(.system(size: 15, weight: .semibold)).tracking(-0.22)
                                .foregroundStyle(Theme.title)
                            Image(systemName: "chevron.down")
                                .font(.system(size: 8.5, weight: .bold))
                                .foregroundStyle(Theme.detail)
                                .rotationEffect(.degrees(model.showBoxes ? 180 : 0))
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .animation(.easeOut(duration: 0.18), value: model.showBoxes)
                    Text(model.busy ?? phase.title)
                        .font(.system(size: 12)).foregroundStyle(Theme.name)
                }
                .frame(height: 20)
                Text(detail)
                    .font(.system(size: 11)).tracking(0.11)
                    .foregroundStyle(Theme.detail)
                    .lineLimit(1).truncationMode(.head)
                    .padding(.leading, 14)
            }
            Spacer(minLength: 0)
            primaryButton
        }
        .padding(.horizontal, 14).padding(.top, 15).padding(.bottom, 13)
        .overlay(alignment: .bottom) { Theme.rule.frame(height: 1) }
    }

    private var detail: String {
        if let line = model.busyLine ?? (phase.isTransitional && phase != .queued ? s?.setupLine : nil) {
            return line
        }
        let gpu = s?.gpuTitle ?? (s?.gpu ?? "rtx5090").replacingOccurrences(of: "rtx", with: "RTX ")
        let tail: String
        switch phase {
        case .absent: tail = String(format: "$%.2f/h", s?.hourlyUSD ?? 1.10)
        case .queued: tail = s?.queuePosition.map { "#\($0) in line" } ?? "in line"
        default: tail = ctx
        }
        return "instabox · \(gpu) · \(tail)"
    }

    private var ctx: String {
        guard let c = s?.contextTokens else { return "1M ctx" }
        return c >= 1_000_000 ? "\(c / 1_048_576)M ctx" : "\(c / 1024)K ctx"
    }

    @ViewBuilder private var primaryButton: some View {
        let busy = model.busy != nil || [.queued, .starting, .stopping].contains(phase)
        if model.boxes.isEmpty && model.busy == nil {
            EmptyView()
        } else if phase == .queued {
            PrimaryButton(title: "Cancel", icon: .xmark, start: false) { model.cancelQueue() }
        } else if s?.state == "stopped" && !busy {
            PrimaryButton(title: "Start", icon: .play, start: true) { model.start() }
        } else if busy {
            PrimaryButton(title: phase == .stopping || model.busy == "Stopping" ? "Stopping…" : "Starting…",
                          icon: .stop, start: false) {}
                .disabled(true)
        } else {
            PrimaryButton(title: "Stop", icon: .stop, start: false) { model.stop() }
        }
    }

    // MARK: boxes

    private var boxList: some View {
        VStack(spacing: 0) {
            ForEach(model.boxes) { b in
                RowButton(selected: b.box == model.selected) { model.select(b.box) } label: {
                    HStack(spacing: 8) {
                        StatusDot(phase: Self.phase(of: b))
                        Text(b.box).font(.system(size: 12.5)).foregroundStyle(Theme.fieldValue)
                        Spacer(minLength: 8)
                        Text("\(b.gpuTitle) · \(Self.title(of: b))")
                            .font(.system(size: 11)).foregroundStyle(Theme.detail).lineLimit(1)
                    }
                }
            }
            ForEach(model.gpus) { g in
                RowButton(selected: false) { model.create(gpu: g.gpu) } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "plus").font(.system(size: 8.5, weight: .bold))
                            .foregroundStyle(Theme.startText).frame(width: 7)
                        Text(g.title).font(.system(size: 12.5)).foregroundStyle(Theme.fieldValue)
                        Text(g.vram).font(.system(size: 11)).foregroundStyle(Theme.detail)
                        Spacer(minLength: 8)
                        Text(String(format: "$%.2f/h", g.hourlyUSD))
                            .font(.system(size: 11).monospacedDigit()).foregroundStyle(Theme.detail)
                    }
                }
            }
        }
        .background(Color.black.opacity(0.12))
    }

    static func phase(of b: BoxSummary) -> Phase {
        b.phase == "running" ? .ready : Phase(rawValue: b.phase) ?? .unknown
    }

    static func title(of b: BoxSummary) -> String {
        switch b.phase {
        case "running": return "Running"
        case "queued": return b.queuePosition.map { "#\($0) in line" } ?? "In line"
        default: return phase(of: b).title
        }
    }

    // MARK: fields

    private func field(_ label: String, _ value: String?, key: String) -> some View {
        HStack(spacing: 8) {
            Theme.label(label).frame(width: 74, alignment: .leading)
            Text(value ?? "–")
                .font(.system(size: 12.5))
                .foregroundStyle(value == nil ? Theme.fieldLabel : Theme.fieldValue)
                .lineLimit(1).truncationMode(.tail)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            GlyphButton(icon: model.copied == key ? "checkmark" : "square.on.square",
                        tint: model.copied == key ? Theme.ready : Theme.copyGlyph) {
                if let value { model.copy(value); model.flash(key) }
            }
            .disabled(value == nil)
            .help("Copy")
        }
        .ruled()
    }

    private var keyRow: some View {
        HStack(spacing: 8) {
            Theme.label("Key").frame(width: 74, alignment: .leading)
            SecureField("tskey-…", text: $model.keyDraft)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .foregroundStyle(Theme.fieldValue)
                .onSubmit { model.saveKey() }
            GlyphButton(icon: "checkmark") { model.saveKey() }
                .disabled(!model.keyDraft.hasPrefix("tskey-"))
            GlyphButton(icon: "xmark") { model.editingKey = false; model.keyDraft = "" }
        }
        .ruled()
    }

    // MARK: metrics

    private func metric(_ label: String, _ v: Double?, _ history: [Double], _ color: Color, delay: Double) -> some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Theme.label(label, color: Theme.metricLabel)
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text(rate(v)).font(.system(size: 16, weight: .medium).monospacedDigit()).tracking(-0.32)
                        .foregroundStyle(Theme.metricValue)
                    Text("tok/s").font(.system(size: 10.5)).foregroundStyle(Theme.metricUnit)
                }
            }
            .frame(width: 312 * 0.42, alignment: .leading)
            Sparkline(values: history, color: color, delay: delay)
        }
        .ruled(v: 12)
        .opacity(phase == .ready ? 1 : 0.35)
    }

    private var usage: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Theme.label("Uptime", color: Theme.metricLabel)
                value(duration(s?.uptimeSeconds))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .leading, spacing: 4) {
                Theme.label("Session cost", color: Theme.metricLabel)
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    value(s?.sessionCostUSD.map { String(format: "$%.2f", $0) } ?? "–")
                    Text(String(format: "$%.2f/h", s?.hourlyUSD ?? 1.10))
                        .font(.system(size: 10.5).monospacedDigit()).foregroundStyle(Theme.metricUnit)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .ruled(v: 12)
        .opacity(phase.isUp ? 1 : 0.35)
    }

    private func value(_ t: String) -> some View {
        Text(t).font(.system(size: 16, weight: .medium).monospacedDigit()).tracking(-0.32)
            .foregroundStyle(Theme.metricValue)
    }

    private func rate(_ v: Double?) -> String {
        guard let v, v > 0 else { return "–" }
        return v >= 10_000 ? String(format: "%.1fk", v / 1000) : "\(Int(v))"
    }

    private func duration(_ secs: Int?) -> String {
        guard let secs else { return "–" }
        let h = secs / 3600, m = (secs % 3600) / 60
        return h > 0 ? "\(h)h \(m)m" : "\(m)m"
    }

    // MARK: omp / errors

    private var ompRow: some View {
        HStack {
            Text("omp default").font(.system(size: 12)).foregroundStyle(Theme.name)
            Spacer()
            MiniSwitch(isOn: model.ompOn) { model.setOmp(!model.ompOn) }
        }
        .ruled()
    }

    private func errorRow(_ err: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(err).font(.system(size: 11.5)).foregroundStyle(Theme.stopText)
                .lineLimit(3).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            GlyphButton(icon: "xmark") { model.lastError = nil }
        }
        .ruled()
    }

    // MARK: actions

    @ViewBuilder private var actions: some View {
        Group {
            if model.confirmDelete {
                HStack(spacing: 8) {
                    Text("Delete \(s?.box ?? "box")?").font(.system(size: 11.5)).foregroundStyle(Theme.stopText)
                    Spacer()
                    ConfirmButton(title: "Cancel", fill: .white.opacity(0.08), text: Theme.name) {
                        model.confirmDelete = false
                    }
                    ConfirmButton(title: "Delete", fill: Theme.danger, text: Color(hex: 0x160A09)) {
                        model.confirmDelete = false
                        model.delete()
                    }
                }
                .padding(.horizontal, 4).padding(.vertical, 2)
            } else {
                HStack(spacing: 2) {
                    SecButton(icon: "prompt", title: "SSH") { model.openInTerminal("ssh") }
                        .disabled(!phase.isUp)
                    SecButton(icon: "text.alignleft", title: "Logs") { model.toggleLogs() }
                        .disabled(phase == .absent)
                    Spacer()
                    SecButton(icon: "trash", title: "Delete", danger: true) { model.confirmDelete = true }
                        .disabled(phase == .absent || model.busy != nil)
                    moreMenu
                }
            }
        }
        .ruled(h: 10, v: 8)
    }

    private var moreMenu: some View {
        Menu {
            Button("Copy pi Config") { model.copyPiConfig(); model.flash("pi") }
                .disabled(s?.endpoint == nil)
            Button("Follow Logs in Terminal") { model.openInTerminal("logs") }
                .disabled(phase == .absent)
            Divider()
            Button("Tailscale Key…") { model.editingKey = true }
            if let k = s?.tsKey, k != "none" {
                Button("Forget Tailscale Key") { model.forgetKey() }
            }
            Toggle("Sounds", isOn: $model.soundsOn)
            Toggle("Launch at Login", isOn: Binding(get: { model.launchAtLogin },
                                                    set: { _ in model.toggleLaunchAtLogin() }))
            Divider()
            Button("Refresh") { Task { await model.refresh() } }
            Button("Quit JadeBar") { NSApp.terminate(nil) }
        } label: {
            Image(systemName: "ellipsis").font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.detail)
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .frame(width: 26, height: 26)
    }

    private var logsDrawer: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(model.logLines.enumerated()), id: \.offset) { i, line in
                        Text(line)
                            .foregroundStyle(line.range(of: #"\bready\b|\bok\b|✓"#, options: [.regularExpression, .caseInsensitive]) != nil
                                             ? Theme.ready : Theme.detail)
                            .id(i)
                    }
                    if model.logLines.isEmpty { Text("…").foregroundStyle(Theme.detail) }
                }
                .font(.system(size: 10.5, design: .monospaced))
                .lineSpacing(10.5 * 0.55)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 96)
            .onChange(of: model.logLines.count) { _, n in proxy.scrollTo(n - 1, anchor: .bottom) }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(Theme.logBg)
        .overlay(alignment: .bottom) { Theme.rule.frame(height: 1) }
    }

    // MARK: footer

    private var footer: some View {
        HStack(spacing: 7) {
            if let logo = Theme.logo {
                Image(nsImage: logo).resizable().interpolation(.high)
                    .frame(width: 15, height: 15)
                    .clipShape(RoundedRectangle(cornerRadius: 3.5))
            }
            Text("Powered by Instabox").font(.system(size: 11)).foregroundStyle(Theme.muted)
            Spacer()
            if model.copied != nil {
                Text("Copied").font(.system(size: 10.5)).foregroundStyle(Theme.ready).transition(.opacity)
            }
            SecButton(icon: "arrow.up.right", title: "Dashboard") { model.openDashboard() }
                .padding(.trailing, -8)
        }
        .padding(.horizontal, 14).padding(.top, 7).padding(.bottom, 8)
        .animation(.easeOut(duration: 0.16), value: model.copied)
    }
}

/// Stop / Start / Create pill.
struct PrimaryButton: View {
    enum Glyph { case stop, play, plus, xmark }
    var title: String
    var icon: Glyph
    var start: Bool
    var action: () -> Void
    @StateObject private var hover = Flag()
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        let tint = start ? Theme.ready : Theme.danger
        Button(action: action) {
            HStack(spacing: 6) {
                glyph.frame(width: 10, height: 10)
                Text(title).font(.system(size: 12, weight: .medium))
            }
            .padding(.horizontal, 12).frame(height: 28)
            .foregroundStyle(start ? Theme.startText : Theme.stopText)
            .background(Capsule().fill(tint.opacity(hover.on && enabled ? 0.28 : 0.18)))
            .overlay(Capsule().strokeBorder(tint.opacity(0.42), lineWidth: 1))
            .contentShape(Capsule())
        }
        .buttonStyle(PressStyle())
        .opacity(enabled ? 1 : 0.5)
        .onHover { hover.on = $0 }
        .animation(.easeOut(duration: 0.12), value: hover.on)
    }

    @ViewBuilder private var glyph: some View {
        switch icon {
        case .stop: RoundedRectangle(cornerRadius: 1.5).fill(.foreground).padding(2)
        case .play: Image(systemName: "play.fill").font(.system(size: 8))
        case .plus: Image(systemName: "plus").font(.system(size: 9, weight: .bold))
        case .xmark: Image(systemName: "xmark").font(.system(size: 8.5, weight: .bold))
        }
    }
}

struct PressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.offset(y: configuration.isPressed ? 1 : 0)
    }
}

struct ConfirmButton: View {
    var title: String
    var fill: Color
    var text: Color
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title).font(.system(size: 11, weight: .medium))
                .padding(.horizontal, 9).frame(height: 24)
                .foregroundStyle(text)
                .background(RoundedRectangle(cornerRadius: 5).fill(fill))
        }
        .buttonStyle(.plain)
    }
}

/// Full-width list row: hover and selected backgrounds, hairline rule.
struct RowButton<Label: View>: View {
    var selected: Bool
    var action: () -> Void
    @ViewBuilder var label: () -> Label
    @StateObject private var hover = Flag()

    var body: some View {
        Button(action: action) {
            label()
                .ruled(v: 10)
                .background(Color.white.opacity(selected ? 0.06 : hover.on ? 0.04 : 0))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover.on = $0 }
    }
}
