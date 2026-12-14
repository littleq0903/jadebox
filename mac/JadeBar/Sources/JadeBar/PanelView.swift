import SwiftUI

struct PanelView: View {
    @EnvironmentObject var model: BoxModel

    private var s: BoxStatus? { model.status }
    private var phase: Phase { model.phase }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            if model.needsKey { keyRow }
            if let ep = s?.endpoint, phase.isUp { endpoint(ep) }
            if s?.omp != nil, s?.omp != "absent" { ompRow }
            if phase == .ready { stats }
            if let line = model.busyLine ?? (phase.isTransitional ? s?.setupLine : nil) { progress(line) }
            if let err = model.lastError { errorView(err) }
            Divider()
            actions
        }
        .padding(16)
        .frame(width: 340)
    }

    // MARK: header

    private var header: some View {
        HStack(alignment: .center, spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(Color(phase.color).opacity(0.18))
                Image(systemName: "cpu.fill")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Color(phase.color))
                    .symbolEffect(.pulse, isActive: phase.isTransitional || model.busy != nil)
            }
            .frame(width: 38, height: 38)

            VStack(alignment: .leading, spacing: 2) {
                Text(s?.box ?? "jade").font(.headline)
                Text(gpuLine).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Text(model.busy ?? phase.title)
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(Capsule().fill(Color(phase.color).opacity(0.18)))
                .foregroundStyle(Color(phase.color))
        }
    }

    private var gpuLine: String {
        let gpu = (s?.gpu ?? "rtx5090").replacingOccurrences(of: "rtx", with: "RTX ")
        guard let ctx = s?.contextTokens else { return gpu }
        let c = ctx >= 1_000_000 ? "\(ctx / 1_048_576)M" : "\(ctx / 1024)K"
        return "\(gpu) · \(s?.model ?? "") · \(c)"
    }

    // MARK: endpoint

    private func endpoint(_ ep: String) -> some View {
        VStack(spacing: 6) {
            copyRow(ep, icon: "link", key: "ep")
            copyRow(s?.model ?? "", icon: "shippingbox", key: "model")
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(.quaternary.opacity(0.5)))
    }

    private func copyRow(_ text: String, icon: String, key: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon).foregroundStyle(.secondary).frame(width: 16)
            Text(text).font(.system(.callout, design: .monospaced))
                .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
            Spacer(minLength: 4)
            Button {
                model.copy(text)
                flash(key)
            } label: {
                Image(systemName: model.copied == key ? "checkmark" : "doc.on.doc")
            }
            .buttonStyle(.borderless)
            .help("Copy")
        }
    }

    // MARK: auth key / omp

    private var keyRow: some View {
        HStack(spacing: 8) {
            Image(systemName: "key.fill").foregroundStyle(.secondary).frame(width: 16)
            SecureField("Auth key or OAuth client secret", text: $model.keyDraft)
                .textFieldStyle(.roundedBorder)
                .onSubmit { model.saveKey() }
            Button("Save") { model.saveKey() }
                .disabled(!model.keyDraft.hasPrefix("tskey-"))
            if model.editingKey {
                Button { model.editingKey = false; model.keyDraft = "" } label: { Image(systemName: "xmark") }
                    .buttonStyle(.borderless)
            }
        }
    }

    private var ompRow: some View {
        Toggle(isOn: Binding(get: { model.ompOn }, set: { model.setOmp($0) })) {
            Label("omp default", systemImage: "terminal")
        }
        .toggleStyle(.switch)
        .controlSize(.small)
        .help(s?.endpoint == nil ? "Switches omp to jade once the endpoint is up" : "omp's default model")
    }

    // MARK: stats

    private var stats: some View {
        Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 8) {
            GridRow {
                stat("bolt.fill", rate(s?.lastDecodeTps), help: "Last decode speed")
                stat("text.viewfinder", rate(s?.lastPrefillTps), help: "Last prefill speed")
            }
            GridRow {
                stat("clock", duration(s?.uptimeSeconds), help: "Uptime")
                stat("dollarsign.circle", cost, help: "This session, at $\(s?.hourlyUSD ?? 0)/h")
            }
        }
    }

    private func stat(_ icon: String, _ value: String, help: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon).foregroundStyle(.secondary).frame(width: 16)
            Text(value).font(.system(.callout, design: .rounded).monospacedDigit())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .help(help)
    }

    private func rate(_ v: Double?) -> String {
        guard let v, v > 0 else { return "– tok/s" }
        return v >= 10_000 ? String(format: "%.1fk tok/s", v / 1000) : "\(Int(v)) tok/s"
    }

    private func duration(_ secs: Int?) -> String {
        guard let secs else { return "–" }
        let h = secs / 3600, m = (secs % 3600) / 60
        return h > 0 ? "\(h)h \(m)m" : "\(m)m"
    }

    private var cost: String { s?.sessionCostUSD.map { String(format: "$%.2f", $0) } ?? "–" }

    // MARK: progress / errors

    private func progress(_ line: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            ProgressView().controlSize(.small)
            Text(line).font(.system(.caption, design: .monospaced))
                .foregroundStyle(.secondary).lineLimit(2).truncationMode(.head)
        }
    }

    private func errorView(_ err: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
            Text(err).font(.caption).lineLimit(3).textSelection(.enabled)
            Spacer()
            Button { model.lastError = nil } label: { Image(systemName: "xmark") }
                .buttonStyle(.borderless)
        }
    }

    // MARK: actions

    @ViewBuilder private var actions: some View {
        if model.confirmDelete {
            HStack {
                Text("Delete \(s?.box ?? "box") and its weights?").font(.callout)
                Spacer()
                Button("Cancel") { model.confirmDelete = false }
                Button("Delete", role: .destructive) {
                    model.confirmDelete = false
                    model.delete()
                }
                .buttonStyle(.borderedProminent).tint(.red)
            }
        } else {
            HStack(spacing: 10) {
                primaryButton
                Spacer()
                iconButton("terminal", "SSH") { model.openInTerminal("ssh") }
                    .disabled(!phase.isUp)
                iconButton("text.alignleft", "Logs") { model.openInTerminal("logs") }
                    .disabled(!phase.isUp)
                iconButton("curlybraces", "Copy pi provider config") {
                    model.copyPiConfig()
                    flash("pi")
                }
                .disabled(s?.endpoint == nil)
                iconButton("trash", "Delete box") { model.confirmDelete = true }
                    .disabled(phase == .absent || model.busy != nil)
                Menu {
                    Toggle("Sounds", isOn: $model.soundsOn)
                    Toggle("Launch at Login", isOn: Binding(get: { model.launchAtLogin },
                                                            set: { _ in model.toggleLaunchAtLogin() }))
                    Button("Tailscale Key…") { model.editingKey = true }
                    if let k = s?.tsKey, k != "none" {
                        Button("Forget Tailscale Key") { model.forgetKey() }
                    }
                    Divider()
                    Button("Refresh") { Task { await model.refresh() } }
                    Divider()
                    Button("Quit JadeBar") { NSApp.terminate(nil) }
                } label: { Image(systemName: "ellipsis.circle") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            }
        }
    }

    @ViewBuilder private var primaryButton: some View {
        let disabled = model.busy != nil || phase == .starting || phase == .stopping
        switch phase {
        case .absent:
            Button { model.create() } label: { Label("Create", systemImage: "plus") }
                .buttonStyle(.borderedProminent).disabled(disabled)
        case _ where s?.state == "stopped":
            Button { model.start() } label: { Label("Start", systemImage: "play.fill") }
                .buttonStyle(.borderedProminent).tint(.green).disabled(disabled)
        default:
            Button { model.stop() } label: { Label("Stop", systemImage: "stop.fill") }
                .buttonStyle(.bordered).disabled(disabled || s?.state != "running")
        }
    }

    private func iconButton(_ icon: String, _ help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: model.copied == "pi" && icon == "curlybraces" ? "checkmark" : icon)
        }
        .buttonStyle(.borderless)
        .help(help)
    }

    private func flash(_ key: String) { model.flash(key) }
}
