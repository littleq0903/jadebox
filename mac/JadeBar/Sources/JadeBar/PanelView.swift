import SwiftUI

struct PanelView: View {
    @EnvironmentObject var model: BoxModel

    private var s: BoxStatus? { model.status }
    private var phase: Phase { model.phase }

    /// The panel keeps one height for every tab: MenuBarExtra's window resizes (and slides down away from the
    /// menu bar) whenever its content changes height, so the tab content is laid out inside a fixed-height,
    /// top-aligned column instead of driving the window's size. The height is the tallest tab's natural height,
    /// so no tab is clipped; shorter tabs get empty space below.
    private static let contentHeight: CGFloat = 522

    var body: some View {
        VStack(spacing: 0) {
            if model.logsOpen {
                logsHeader
                logsPage
            } else {
            tabs
            if modelsTab {
                models
                Spacer(minLength: 0)
            } else if machinesTab {
                machines
                Spacer(minLength: 0)
                if let err = model.lastError { errorRow(err) }
            } else {
                header
                if model.needsKey { keyRow }
                field("Endpoint", s?.endpoint, key: "ep")
                field("Model", s?.model ?? "Qwen4-35B-A3B", key: "model")
                metric("Last decode", s?.lastDecodeTps, model.decodeHistory, Theme.decodeLine, delay: 0.18)
                metric("Prefill", s?.lastPrefillTps, model.prefillHistory, Theme.prefillLine, delay: 0.33)
                usage
                providersRow
                if let err = model.lastError { errorRow(err) }
                actions
            }
            }
            footer
        }
        .frame(width: 340, height: Self.contentHeight, alignment: .top)
        .background(Theme.panel)
        .background(TopPin())
        .environment(\.colorScheme, .dark)
        .animation(.easeOut(duration: 0.2), value: phase)
    }

    // MARK: tabs

    /// The Models tab: the per-GPU default model selection.
    private var modelsTab: Bool { model.showModels }

    /// Machines when asked for, or when there is no box to show; never while the Models tab is open.
    private var machinesTab: Bool {
        !modelsTab && (model.showBoxes || (model.boxes.isEmpty && model.busyByBox.isEmpty))
    }

    private var tabs: some View {
        HStack(spacing: 12) {
            tab(model.selected ?? "Box", on: !machinesTab && !modelsTab) { model.showBoxes = false; model.showModels = false; model.cancelStrataChoice() }
                .disabled(model.boxes.isEmpty && model.busyByBox.isEmpty)
            tab("Machines", on: machinesTab) { model.showBoxes = true; model.showModels = false; model.loadHfTokenStatus() }
            tab("Models", on: modelsTab) { model.showModels = true; model.loadHfTokenStatus() }
            Spacer()
            if model.runningUSDPerHour > 0 {
                Text(String(format: "$%.2f/h", model.runningUSDPerHour))
                    .font(.system(size: 11).monospacedDigit()).foregroundStyle(Theme.detail)
            }
        }
        .padding(.horizontal, 14).frame(height: 32)
        .overlay(alignment: .bottom) { Theme.rule.frame(height: 1) }
        .animation(.easeOut(duration: 0.16), value: machinesTab || modelsTab)
    }

    private func tab(_ title: String, on: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11.5, weight: on ? .semibold : .regular))
                .foregroundStyle(on ? Theme.title : Theme.detail)
                .frame(maxHeight: .infinity)
                .overlay(alignment: .bottom) {
                    if on { Theme.title.frame(height: 1.5) }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: machines

    private var machines: some View {
        VStack(spacing: 0) {
            ForEach(model.boxes) { b in machineRow(b) }
            ForEach(pendingCreates, id: \.self) { name in
                HStack(spacing: 8) {
                    StatusDot(phase: .starting)
                    Text(name).font(.system(size: 12.5)).foregroundStyle(Theme.fieldValue)
                    Spacer(minLength: 8)
                    Text(model.busyByBox[name] ?? "").font(.system(size: 11)).foregroundStyle(Theme.detail)
                }
                .ruled(v: 10)
            }
            tailscaleRow
            ForEach(model.gpus) { g in
                if model.strataTokenChoice.pending && model.strataTokenChoice.gpu == g.gpu {
                    strataConsentRow(g)
                } else {
                    RowButton(selected: false) { model.requestCreate(gpu: g.gpu, runtime: g.runtime) } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "plus").font(.system(size: 8.5, weight: .bold))
                                .foregroundStyle(Theme.startText).frame(width: 7)
                            Text(g.title).font(.system(size: 12.5)).foregroundStyle(Theme.fieldValue)
                            Text(g.vram).font(.system(size: 11)).foregroundStyle(Theme.detail)
                            Spacer(minLength: 8)
                            Text(g.runtime ?? "jade").font(.system(size: 11)).foregroundStyle(Theme.detail)
                            Text(String(format: "$%.2f/h", g.hourlyUSD))
                                .font(.system(size: 11).monospacedDigit()).foregroundStyle(Theme.detail)
                                .frame(width: 48, alignment: .trailing)
                        }
                    }
                }
            }
        }
        .background(Color.black.opacity(0.12))
    }

    /// A Strata GPU row clicked while a token is saved: the inline consent before creating.
    @ViewBuilder private func strataConsentRow(_ g: GpuOption) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Theme.label("Hugging Face").frame(width: 90, alignment: .leading)
                Text(g.title).font(.system(size: 12.5)).foregroundStyle(Theme.fieldValue)
                Spacer(minLength: 8)
                Text(String(format: "$%.2f/h", g.hourlyUSD))
                    .font(.system(size: 11).monospacedDigit()).foregroundStyle(Theme.detail)
                    .frame(width: 48, alignment: .trailing)
            }
            .ruled(v: 10)
            HStack(spacing: 8) {
                Toggle("Use Hugging Face token", isOn: Binding(
                    get: { model.strataTokenChoice.useHFToken },
                    set: { model.strataTokenChoice.useHFToken = $0 }
                ))
                .toggleStyle(.checkbox)
                .font(.system(size: 11.5))
                .foregroundStyle(Theme.name)
                Spacer(minLength: 8)
                ConfirmButton(title: "Cancel", fill: .white.opacity(0.08), text: Theme.name) {
                    model.cancelStrataChoice()
                }
                ConfirmButton(title: "Create", fill: Theme.ready.opacity(0.9), text: Theme.startText) {
                    let optIn = model.strataTokenChoice.useHFToken
                    model.strataTokenChoice.consume(gpu: g.gpu)
                    model.create(gpu: g.gpu, useHfToken: optIn)
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 8)
        }
        .background(Color.black.opacity(0.12))
    }

    /// The tailnet this Mac is on and the credential new boxes will join with: auth key, OAuth client,
    /// or (no key saved) a browser login per box. Connect sets up an OAuth client instead.
    private var tailscaleRow: some View {
        let ts = model.tailscale
        let cred: String
        switch ts?.credential ?? model.keyKind ?? "none" {
        case "oauth": cred = "OAuth client"
        case "authkey": cred = "Auth key"
        default: cred = "Browser login"
        }
        let account = ts?.account
        let online = ts?.state == "Running"
        return HStack(spacing: 8) {
            Theme.label("Tailscale").frame(width: 54, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Text(account ?? (ts?.tailnet ?? "not logged in"))
                    .font(.system(size: 12.5)).foregroundStyle(Theme.name)
                    .lineLimit(1).truncationMode(.tail)
                Text("\(online ? "authenticated" : "offline") · \(cred)")
                    .font(.system(size: 11)).foregroundStyle(online ? Theme.ready : Theme.detail)
            }
            Spacer(minLength: 8)
        }
        .ruled(v: 10)
    }

    // MARK: models

    /// Default model per GPU; every later create on that GPU serves it (the Machines tab's GPU rows).
    private var models: some View {
        VStack(spacing: 0) {
            hfTokenRow
            ForEach(model.gpus) { g in defaultModelRow(g) }
            if model.gpus.isEmpty {
                Text("No GPUs known yet").font(.system(size: 12)).foregroundStyle(Theme.detail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14).padding(.vertical, 12)
            } else {
                Text("New boxes on that GPU serve this model")
                    .font(.system(size: 10.5)).foregroundStyle(Theme.detail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14).padding(.vertical, 8)
            }
        }
        .background(Color.black.opacity(0.12))
    }

    /// The Hugging Face token row: optional, Strata downloads only. Never shows the token itself.
    @ViewBuilder private var hfTokenRow: some View {
        if model.confirmForgetHf {
            HStack(spacing: 8) {
                Text("Forget token?").font(.system(size: 11.5)).foregroundStyle(Theme.stopText)
                Spacer()
                ConfirmButton(title: "Cancel", fill: .white.opacity(0.08), text: Theme.name) {
                    model.confirmForgetHf = false
                }
                ConfirmButton(title: "Forget", fill: Theme.danger, text: Color(hex: 0x160A09)) {
                    model.confirmForgetHf = false
                    model.forgetHfToken()
                }
            }
            .ruled(v: 10)
        } else if model.editingHfToken {
            HStack(spacing: 8) {
                Theme.label("Hugging Face").frame(width: 90, alignment: .leading)
                SecureField("hf_…", text: $model.hfTokenDraft)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.fieldValue)
                    .onSubmit { model.saveHfToken() }
                GlyphButton(icon: "checkmark", tint: Theme.ready) { model.saveHfToken() }
                    .disabled(model.hfTokenDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityLabel("Save token")
                    .help("Save")
                GlyphButton(icon: "xmark") {
                    model.editingHfToken = false
                    model.hfTokenDraft = ""
                    model.hfTokenError = nil
                }
                .accessibilityLabel("Cancel")
                .help("Cancel")
            }
            .ruled(v: 8)
            if let err = model.hfTokenError {
                Text(err).font(.system(size: 11)).foregroundStyle(Theme.stopText)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14).padding(.vertical, 6)
                    .overlay(alignment: .bottom) { Theme.rule.frame(height: 1) }
            }
        } else if model.hfTokenUnavailable {
            HStack(spacing: 8) {
                Theme.label("Hugging Face").frame(width: 90, alignment: .leading)
                Text("Keychain unavailable").font(.system(size: 12.5)).foregroundStyle(Theme.stopText)
                Spacer(minLength: 8)
                GlyphButton(icon: "arrow.clockwise") { model.loadHfTokenStatus() }
                    .accessibilityLabel("Retry")
                    .help("Retry")
            }
            .ruled(v: 8)
        } else {
            HStack(spacing: 8) {
                Theme.label("Hugging Face").frame(width: 90, alignment: .leading)
                switch model.hfTokenStatus {
                case nil:
                    Text("Checking…").font(.system(size: 12.5)).foregroundStyle(Theme.detail)
                case "saved":
                    Text("Saved in Keychain").font(.system(size: 12.5)).foregroundStyle(Theme.fieldValue)
                    Spacer(minLength: 8)
                    GlyphButton(icon: "pencil") {
                        model.editingHfToken = true
                        model.hfTokenDraft = ""
                        model.hfTokenError = nil
                    }
                    .accessibilityLabel("Replace token")
                    .help("Replace")
                    GlyphButton(icon: "trash") { model.confirmForgetHf = true }
                        .accessibilityLabel("Forget token")
                        .help("Forget")
                default:
                    Text("Add token").font(.system(size: 12.5)).foregroundStyle(Theme.detail)
                    Spacer(minLength: 8)
                    GlyphButton(icon: "plus") {
                        model.editingHfToken = true
                        model.hfTokenDraft = ""
                        model.hfTokenError = nil
                    }
                    .accessibilityLabel("Add token")
                    .help("Add token")
                }
            }
            .ruled(v: 8)
            if let err = model.hfTokenError {
                Text(err).font(.system(size: 11)).foregroundStyle(Theme.stopText)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14).padding(.vertical, 6)
                    .overlay(alignment: .bottom) { Theme.rule.frame(height: 1) }
            }
        }
        Text("Optional · Strata downloads only")
            .font(.system(size: 10.5)).foregroundStyle(Theme.detail)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14).padding(.vertical, 6)
            .overlay(alignment: .bottom) { Theme.rule.frame(height: 1) }
        HStack(spacing: 8) {
            Button {
                if let u = URL(string: "https://huggingface.co/settings/tokens") { NSWorkspace.shared.open(u) }
            } label: {
                Text("Get a read token")
                    .font(.system(size: 11)).foregroundStyle(Theme.detail)
                    .underline()
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Spacer(minLength: 8)
        }
        .ruled(v: 8)
    }

    /// One GPU's default model: the stored choice, else the id this GPU's runtime derives. Click to change.
    @ViewBuilder private func defaultModelRow(_ g: GpuOption) -> some View {
        let stored = model.defaultModels[g.gpu]
        let derived = g.defaultModel
        HStack(spacing: 8) {
            Theme.label("Model").frame(width: 54, alignment: .leading)
            Text(g.title).font(.system(size: 12.5)).foregroundStyle(Theme.name)
            Spacer(minLength: 8)
            if model.editingModelGpu == g.gpu {
                TextField("model id", text: $model.modelDraft)
                    .textFieldStyle(.plain)
                    .font(.system(size: 11.5).monospacedDigit())
                    .foregroundStyle(Theme.fieldValue)
                    .frame(width: 150)
                    .onSubmit {
                        model.setDefaultModel(g.gpu, model.modelDraft)
                        model.editingModelGpu = nil
                    }
                GlyphButton(icon: "xmark") { model.editingModelGpu = nil; model.modelDraft = "" }
                    .help("Cancel")
            } else {
                Menu {
                    if let derived, !derived.isEmpty {
                        Button("Derived (\(derived))") { model.setDefaultModel(g.gpu, nil) }
                    }
                    Button("Choose…") { model.editingModelGpu = g.gpu; model.modelDraft = stored ?? "" }
                } label: {
                    Text(stored ?? derived ?? "–")
                        .font(.system(size: 11.5).monospacedDigit())
                        .foregroundStyle(stored == nil ? Theme.detail : Theme.fieldValue)
                        .lineLimit(1)
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            }
        }
        .ruled(v: 8)
    }

    /// Boxes being created that `jadebox ls` does not list yet.
    private var pendingCreates: [String] {
        let listed = Set(model.boxes.map(\.box))
        return model.busyByBox.keys.filter { !listed.contains($0) }.sorted()
    }

    @ViewBuilder private func machineRow(_ b: BoxSummary) -> some View {
        let busy = model.busyByBox[b.box]
        if model.confirmDeleteBox == b.box {
            HStack(spacing: 8) {
                Text("Delete \(b.box)?").font(.system(size: 11.5)).foregroundStyle(Theme.stopText)
                Spacer()
                ConfirmButton(title: "Cancel", fill: .white.opacity(0.08), text: Theme.name) {
                    model.confirmDeleteBox = nil
                }
                ConfirmButton(title: "Delete", fill: Theme.danger, text: Color(hex: 0x160A09)) {
                    model.confirmDeleteBox = nil
                    model.delete(b.box)
                }
            }
            .ruled(v: 10)
        } else {
            HStack(spacing: 8) {
                Button { model.select(b.box) } label: {
                    HStack(spacing: 8) {
                        StatusDot(phase: Self.phase(of: b))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(b.box).font(.system(size: 12.5)).foregroundStyle(Theme.fieldValue)
                            Text("\(b.gpuTitle) · \(b.runtime ?? "jade") · \(busy ?? Self.title(of: b))")
                                .font(.system(size: 11)).foregroundStyle(Theme.detail).lineLimit(1)
                            if let ts = model.tailscaleByBox[b.box], b.state == "running" {
                                Text(ts.online == true ? "on tailnet" : "not on tailnet")
                                    .font(.system(size: 10)).foregroundStyle(ts.online == true ? Theme.ready : Theme.detail)
                            }
                        }
                        Spacer(minLength: 8)
                        if let up = b.uptimeSeconds {
                            VStack(alignment: .trailing, spacing: 2) {
                                Text(duration(up)).font(.system(size: 11.5).monospacedDigit())
                                    .foregroundStyle(Theme.fieldValue)
                                Text(b.sessionCostUSD.map { String(format: "$%.2f", $0) } ?? "")
                                    .font(.system(size: 11).monospacedDigit()).foregroundStyle(Theme.detail)
                            }
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Group {
                    if b.phase == "queued" {
                        GlyphButton(icon: "xmark") { model.cancelQueue(b.box) }.help("Leave the GPU line")
                    } else if ["stopped", "suspended", "paused"].contains(b.state) {
                        GlyphButton(icon: "play.fill", tint: Theme.startText) { model.start(b.box) }.help("Start")
                    } else {
                        GlyphButton(icon: "stop.fill", tint: Theme.stopText) { model.stop(b.box) }.help("Stop")
                            .disabled(b.state != "running")
                    }
                    if b.state == "running", model.tailscaleByBox[b.box]?.online != true {
                        GlyphButton(icon: "network", tint: model.connectingTailscale.contains(b.box) ? Theme.detail : Theme.startText) {
                            model.connectTailscaleBox(b.box)
                        }
                        .disabled(model.connectingTailscale.contains(b.box))
                        .help(model.connectingTailscale.contains(b.box) ? "Joining the tailnet…" : "Join this box to the tailnet")
                    }
                    GlyphButton(icon: "text.alignleft") { model.openLogs(b.box) }.help("Logs")
                    GlyphButton(icon: "trash") { model.confirmDeleteBox = b.box }.help("Delete")
                }
                .disabled(busy != nil)
            }
            .ruled(v: 10)
            .background(Color.white.opacity(b.box == model.selected ? 0.04 : 0))
        }
    }

    // MARK: header

    private var header: some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 7) {
                    StatusDot(phase: phase)
                    Text(model.selected ?? s?.box ?? "jadebox")
                        .font(.system(size: 15, weight: .semibold)).tracking(-0.22)
                        .foregroundStyle(Theme.title)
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
        // A failed setup: the recommended action and why, instead of the raw failure text.
        if phase == .error, let rec = s?.recovery {
            let step = s?.failedStep.map { " (\($0))" } ?? ""
            return "\(rec.action ?? "retry"): \(rec.reason ?? "Setup failed")\(step)"
        }
        let gpu = s?.gpuTitle ?? (s?.gpu ?? "rtx5090").replacingOccurrences(of: "rtx", with: "RTX ")
        let tail: String
        switch phase {
        case .absent: tail = String(format: "$%.2f/h", s?.hourlyUSD ?? 1.10)
        case .queued: tail = s?.queuePosition.map { "#\($0) in line" } ?? "in line"
        default: tail = ctx
        }
        return "\(gpu) · \(s?.runtime ?? "jade") · \(tail)"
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

    // MARK: box states

    static func phase(of b: BoxSummary) -> Phase { summaryPhase(b) }

    static func title(of b: BoxSummary) -> String { summaryTitle(b) }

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
            SecureField("tskey-client-…", text: $model.keyDraft)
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

    // MARK: model providers / errors

    /// The two independent provider switches (omp, OpenBot). Hidden entirely when neither
    /// app is known to the CLI (no status, or both absent); each switch shows while its
    /// provider is known (on/off/error), omitted when nil or absent.
    @ViewBuilder private var providersRow: some View {
        let s = model.status
        let ompVisible = s != nil && s!.providers?.omp != nil && s!.providers!.omp!.state != "absent"
        let obVisible = s != nil && s!.providers?.openbot != nil && s!.providers!.openbot!.state != "absent"
        if ompVisible || obVisible {
            HStack(spacing: 6) {
                Text("Model providers").font(.system(size: 12)).foregroundStyle(Theme.name)
                Spacer()
                if ompVisible {
                    providerSwitch(.omp)
                }
                if obVisible {
                    providerSwitch(.openbot)
                }
            }
            .ruled()
        }
    }

    private func providerSwitch(_ client: ProviderClient) -> some View {
        let state = model.providerStateString(client)
        let on = model.providerOn(client)
        let busy = model.providerBusy(client)
        let waiting = model.providerWaiting(client)
        let errored = state == "error"
        let registered = model.status?.providers?.omp?.state == "on" && client == .omp
        let notDefault = client == .omp && registered && model.status?.providers?.omp?.ompDefault == false
        let help: String = {
            if errored { return "Review \(client.title) settings" }
            switch client {
            case .omp:
                // Plain registration never touches omp's global default; the star
                // button next to the switch is the only way to set it (--default).
                if notDefault { return "Registered · default unchanged · star to make it the default" }
                return on ? "Registered in omp · default unchanged" : "Add to omp as a selectable model"
            case .openbot:
                return "Add to OpenBot · Quit OpenBot before switching"
            }
        }()
        return HStack(spacing: 4) {
            Text(client.title).font(.system(size: 12)).foregroundStyle(Theme.name)
            if errored {
                // Error: a clickable warning that prompts the user to review the app's
                // settings — never a write. The switch itself is not offered.
                GlyphButton(icon: "exclamationmark.triangle.fill", tint: Theme.danger) {
                    model.promptProviderReview(client)
                }
                .help(help)
                .accessibilityLabel("\(client.title): error — review settings")
            } else {
                MiniSwitch(isOn: on) { model.setProvider(client, on: !on) }
                    .disabled(busy)
                    .accessibilityLabel("\(client.title): \(on ? "on" : "off")")
                // omp only: make the registered model the global default. Shown while
                // registered but not yet the default; hidden when already default or off.
                if client == .omp, registered, notDefault {
                    GlyphButton(icon: "star", tint: Theme.busy) {
                        model.setProviderAsDefault(client)
                    }
                    .disabled(busy)
                    .help("Make instabox-\(s?.box ?? "")/\(model.status?.model ?? "") the omp default")
                    .accessibilityLabel("Make this box the omp default")
                }
            }
        }
        .help(waiting ? "Waiting for endpoint" : help)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(client.title): \(errored ? "error" : (waiting ? "waiting for endpoint" : (on ? "on" : "off")))")
    }

    private func errorRow(_ err: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(err).font(.system(size: 11.5)).foregroundStyle(Theme.stopText)
                .lineLimit(3).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            GlyphButton(icon: "doc.text.magnifyingglass") { model.openLog() }.help("Open log")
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
            Button("Open Log") { model.openLog() }
            Button("Collect Diagnostics") { model.collectDiagnostics() }
                .disabled(model.selected == nil || model.busy != nil)
            Divider()
            Button("Tailscale Key…") { model.connectTailscale() }
            if let k = model.keyKind, k != "none" {
                Button("Forget Tailscale Key") { model.forgetKey() }
            }
            Picker("Menu Bar", selection: $model.menuBarMetric) {
                ForEach(MenuBarMetric.allCases) { Text($0.title).tag($0) }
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

    /// Logs page: back to where it was opened from, the box, then a live tail.
    private var logsHeader: some View {
        HStack(spacing: 6) {
            Button { model.toggleLogs() } label: {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.left").font(.system(size: 10, weight: .semibold))
                    Text(model.logsFromMachines ? "Machines" : (model.selected ?? "Box"))
                }
                .font(.system(size: 12)).foregroundStyle(Theme.detail).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Spacer()
            Text(model.selected ?? "").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.name)
            Spacer()
            GlyphButton(icon: "terminal") { model.openInTerminal("logs") }.help("Follow in Terminal")
        }
        .padding(.horizontal, 14).frame(height: 32)
        .overlay(alignment: .bottom) { Theme.rule.frame(height: 1) }
    }

    private var logsPage: some View {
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
            .frame(height: 420) // a ScrollView has no height of its own in the menu bar window
            .onChange(of: model.logLines) { _, l in proxy.scrollTo(l.count - 1, anchor: .bottom) }
            .onAppear { proxy.scrollTo(model.logLines.count - 1, anchor: .bottom) }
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

/// MenuBarExtra's window keeps its bottom edge when its content shrinks, so the panel slides down away from the
/// menu bar (switching to the shorter Machines tab, a cancel or delete removing rows). This pins the top edge just
/// under the menu bar: where the system last placed it, else the bottom of the status item's window.
struct TopPin: NSViewRepresentable {
    final class PinView: NSView {
        private var top: CGFloat?
        private var tokens: [NSObjectProtocol] = []

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            tokens.forEach(NotificationCenter.default.removeObserver)
            tokens = []
            guard let w = window else { return }
            let nc = NotificationCenter.default
            // The system shows the panel by moving it under the status item: remember that top edge, and
            // re-anchor it whenever the status item moves (the panel's top follows it).
            tokens.append(nc.addObserver(forName: NSWindow.didMoveNotification, object: w, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    // A move is a real reposition (the system opening the panel, the status item moving):
                    // re-anchor. A resize that leaves the top slipped must not become the new anchor, so
                    // only accept a top that is not itself off the status item's bottom.
                    let moved = w.frame.maxY
                    if let bottom = self.statusItemBottom(), moved < bottom - 1 {
                        self.pin(w) // slipped: put it back rather than anchor the slipped edge
                    } else {
                        self.top = moved
                        self.pin(w)
                    }
                }
            })
            tokens.append(nc.addObserver(forName: NSWindow.didResizeNotification, object: w, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.pin(w) }
            })
        }

        private func statusItemBottom() -> CGFloat? {
            NSApp.windows.first { String(describing: type(of: $0)).contains("StatusBarWindow") }?.frame.minY
        }

        /// Keeps the panel's top edge where the system put it. MenuBarExtra's window keeps its bottom edge when
        /// the content shrinks (switching to the shorter Machines tab, a delete removing rows), so the panel
        /// slides down away from the menu bar; the recorded top is only overwritten while the panel still sits
        /// there, so a slipped top from the system's own resize cannot clobber the anchor.
        private func pin(_ w: NSWindow) {
            guard let top = top ?? statusItemBottom(), abs(w.frame.maxY - top) > 0.5 else { return }
            AppLog.write("panel: resized to \(Int(w.frame.height)), top \(Int(w.frame.maxY)) -> \(Int(top))")
            w.setFrameOrigin(NSPoint(x: w.frame.minX, y: top - w.frame.height))
        }

        deinit { tokens.forEach(NotificationCenter.default.removeObserver) }
    }

    func makeNSView(context: Context) -> PinView { PinView() }
    func updateNSView(_ nsView: PinView, context: Context) {}
}
