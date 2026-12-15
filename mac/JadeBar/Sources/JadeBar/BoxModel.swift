import AppKit
import Foundation
import ServiceManagement
import UserNotifications

struct BoxStatus: Decodable, Equatable {
    var box: String
    var state: String
    var phase: String
    var gpu: String
    var model: String
    var endpoint: String?
    var contextTokens: Int?
    var hourlyUSD: Double?
    var uptimeSeconds: Int?
    var sessionCostUSD: Double?
    var setupLine: String?
    var completionTokens: Double?
    var lastDecodeTps: Double?
    var lastPrefillTps: Double?
    var queue: Double?
    var sshHost: String?
    var sshUser: String?
    var oomKills: Int?
    var tsKey: String?        // "none" (browser login), "authkey", "oauth"
    var omp: String?          // "absent", "on", "off"
    var queuePosition: Int?   // place in line for a free GPU
    var gpuTitle: String?
    var setupStalled: Bool?   // create/resume died before setup finished
    var runtime: String?      // "jade" or "strata"
}

struct BoxList: Decodable {
    var current: String?
    var boxes: [BoxSummary]
}

/// This Mac's tailnet state, from `jadebox tailscale`: the account boxes join under and the
/// credential `create` will use for them (auth key, OAuth client, or a browser login per box).
struct TailscaleInfo: Decodable, Equatable {
    var account: String?    // login name of the tailnet account, e.g. you@example.com
    var tailnet: String?
    var host: String?
    var state: String?      // tailscale BackendState: "Running", "Stopped", …
    var credential: String? // "none" | "authkey" | "oauth"
}

/// One row of `jadebox gpus`.
struct GpuOption: Decodable, Equatable, Identifiable {
    var gpu: String
    var title: String
    var vram: String
    var hourlyUSD: Double
    var runtime: String?
    var build: String?
    var contextTokens: Int?
    /// The id this GPU's runtime serves when nothing was chosen (optional: older `jadebox gpus`).
    var defaultModel: String?
    var id: String { gpu }
}

extension Phase {
    var color: NSColor {
        switch self {
        case .ready: NSColor(Theme.ready)
        case .queued, .starting, .setup, .loading, .stopping: NSColor(Theme.busy)
        case .error: NSColor(Theme.danger)
        case .stopped, .absent, .unknown: NSColor(Theme.stopped)
        }
    }
}

@MainActor
final class BoxModel: ObservableObject {
    @Published var status: BoxStatus?
    @Published var boxes: [BoxSummary] = []
    @Published var gpus: [GpuOption] = []
    /// GPU -> default model id chosen in the Machines tab; empty when never set (create derives it).
    /// Same file `bin/jadebox` reads and writes: ~/.config/instabox-llm/default-models.json.
    @Published var defaultModels: [String: String] = [:]
    /// GPU whose default model is being typed inline in its Model row.
    @Published var editingModelGpu: String?
    @Published var modelDraft = ""
    @Published var showBoxes = false
    /// The Models tab (per-GPU default model selection) is open.
    @Published var showModels = false
    /// Box the panel shows; every command gets `--box` it.
    @Published var selected: String? = UserDefaults.standard.string(forKey: "box") {
        didSet {
            UserDefaults.standard.set(selected, forKey: "box")
            if selected != oldValue { switched() }
        }
    }
    @Published var busyByBox: [String: String] = [:]   // box -> action in progress, e.g. "Creating"
    @Published var lineByBox: [String: String] = [:]   // box -> last stderr line of that action
    @Published var lastError: String?
    private var cancelled: Set<String> = []
    private var resumeTried: Set<String> = []

    var busy: String? { selected.flatMap { busyByBox[$0] } }
    var busyLine: String? { selected.flatMap { lineByBox[$0] } }
    @Published var launchAtLogin = SMAppService.mainApp.status == .enabled
    @Published var confirmDelete = false
    @Published var confirmDeleteBox: String?   // Machines tab: the row asking to delete
    @Published var editingKey = false
    @Published var keyDraft = ""

    // MARK: Hugging Face token (Models tab)

    /// Whether a Hugging Face token is saved: nil until checked, "saved" or "none".
    @Published var hfTokenStatus: String?
    /// The Models tab's inline token editor is open.
    @Published var editingHfToken = false
    /// Draft token text (transient view state only; never written to disk).
    @Published var hfTokenDraft = ""
    /// The "Forget token?" inline confirmation.
    @Published var confirmForgetHf = false
    /// Inline error under the Hugging Face row (invalid input, Keychain failure).
    @Published var hfTokenError: String?
    /// Status lookup failed ("Keychain unavailable"): the row shows Retry instead of a state.
    @Published var hfTokenUnavailable = false
    /// The Machines tab's pending "Use Hugging Face token" choice for a Strata GPU row.
    @Published var strataTokenChoice = StrataTokenChoice()
    /// Box omp should point at once its endpoint is up (set when toggled on before that).
    @Published var ompBox = UserDefaults.standard.string(forKey: "ompBox") {
        didSet { UserDefaults.standard.set(ompBox, forKey: "ompBox") }
    }

    var needsKey: Bool { editingKey }
    var ompOn: Bool { status?.omp == "on" || (ompBox != nil && ompBox == selected) }

    func saveKey() {
        let key = keyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            let out = try? await Self.run(jadebox, ["set-authkey", "--stdin"], input: key + "\n")
            if out?.code == 0 {
                keyDraft = ""
                editingKey = false
                lastError = nil
            } else {
                lastError = out?.stderrTail ?? "Could not save the key"
            }
            await refresh()
        }
    }

    // MARK: Hugging Face token actions

    /// Whether a saved token should make the Machines tab offer the Strata consent checkbox.
    var hfTokenSaved: Bool { hfTokenStatus == "saved" }

    /// Load the token status when the panel appears or a tab opens (not on every polling tick).
    func loadHfTokenStatus() {
        guard hfTokenStatus == nil || hfTokenUnavailable else { return }
        Task { [weak self] in
            guard let self else { return }
            let out = try? await Self.run(jadebox, ["hf-token-status"])
            if let out, out.code == 0 {
                let s = out.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
                hfTokenStatus = (s == "saved" || s == "none") ? s : nil
                hfTokenUnavailable = false
                hfTokenError = nil
                if hfTokenStatus != "saved" { strataTokenChoice.reset() }
            } else {
                hfTokenUnavailable = true
            }
        }
    }

    /// Save the draft as the Keychain token. Invalid input shows the row error and keeps the
    /// draft; success clears the draft and the editor and sets the status directly — the CLI
    /// verifies the save by private readback, so "saved" is certain without a second lookup
    /// (loadHfTokenStatus would be a no-op here: its cache guard sees the old status).
    func saveHfToken() {
        let token = hfTokenDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else {
            hfTokenError = "Enter a Hugging Face token starting with hf_."
            return
        }
        guard token.range(of: "^hf_[A-Za-z0-9]+$", options: .regularExpression) != nil else {
            hfTokenError = "Enter a Hugging Face token starting with hf_."
            return
        }
        hfTokenError = nil
        Task { [weak self] in
            guard let self else { return }
            let out = try? await Self.run(jadebox, ["set-hf-token", "--stdin"], input: token + "\n")
            if out?.code == 0 {
                hfTokenDraft = ""
                editingHfToken = false
                hfTokenStatus = "saved"
                hfTokenUnavailable = false
            } else {
                hfTokenError = out?.stderrTail ?? "Could not save to Keychain"
            }
        }
    }

    /// Forget the saved token (inline confirm already passed). Subsequent creates are anonymous.
    func forgetHfToken() {
        Task { [weak self] in
            guard let self else { return }
            let out = try? await Self.run(jadebox, ["set-hf-token", "--clear"])
            if out?.code == 0 {
                confirmForgetHf = false
                // Set the status directly: the clear is idempotent and verified by the CLI, and
                // loadHfTokenStatus would be a no-op (its cache guard sees the old "saved").
                // Reset the Machines consent so a stale choice cannot offer a dead token.
                hfTokenStatus = "none"
                strataTokenChoice.reset()
            } else {
                hfTokenError = out?.stderrTail ?? "Could not access Keychain"
            }
        }
    }

    /// Machines tab: clicking a GPU row. With a saved token on a Strata GPU, the row asks for
    /// consent inline instead of creating; otherwise the create happens as before (anonymous).
    func requestCreate(gpu: String, runtime: String?) {
        if hfTokenSaved, runtime == "strata" {
            strataTokenChoice.present(for: gpu)
            return
        }
        create(gpu: gpu)
    }

    /// Cancel the pending Strata consent choice (tab change, close, or opening another row).
    func cancelStrataChoice() {
        strataTokenChoice.reset()
    }

    /// Joins one box to the tailnet now: the saved key if there is one, else a browser login.
    /// `connectTailscale` is the no-key path that saves an OAuth client first.
    func connectTailscaleBox(_ box: String) {
        guard !connectingTailscale.contains(box) else { return }
        connectingTailscale.insert(box)
        Task { [weak self] in
            guard let self else { return }
            let out = try? await Self.run(jadebox, boxArgs(["tailscale-up"], box: box))
            if out?.code != 0 { lastError = out?.stderrTail ?? "Tailscale join failed" }
            connectingTailscale.remove(box)
            await refreshTailscale()
        }
    }

    /// Per-box tailnet state for every known box (the machine rows' status line).
    private func refreshTailscale() async {
        var out: [String: BoxTailscale] = [:]
        for b in boxes {
            guard let r = try? await Self.run(jadebox, boxArgs(["tailscale-box"], box: b.box)), r.code == 0,
                  let info = try? JSONDecoder().decode(BoxTailscale.self, from: Data(r.stdout.utf8)) else { continue }
            out[b.box] = info
        }
        tailscaleByBox = out
    }

    func setOmp(_ on: Bool) {
        ompBox = on ? selected : nil
        if on, status?.endpoint != nil { runQuiet(["omp"]) }
        if !on, status?.omp == "on" { runQuiet(["omp", "off"]) }
    }
    @Published var copied: String?       // key of the row whose copy button shows a checkmark
    @Published var decodeHistory: [Double] = []
    @Published var prefillHistory: [Double] = []
    private var lastTokens: Double?
    @Published var logsOpen = false
    @Published var logLines: [String] = []

    /// The logs page was opened from the Machines tab: Back returns there.
    @Published var logsFromMachines = false

    func openLogs(_ box: String) {
        if box != selected { select(box) }
        showBoxes = true
        logsFromMachines = true
        logLines = []
        logsOpen = true
        loadLogs()
    }

    func toggleLogs() {
        logsOpen.toggle()
        if logsOpen { logsFromMachines = false; logLines = []; loadLogs() }
    }

    private func loadLogs() {
        Task {
            guard let out = try? await Self.run(jadebox, boxArgs(["logs", "--tail", "40"])) else { return }
            logLines = out.stdout
                .replacingOccurrences(of: "\u{1B}\\[[0-9;]*[A-Za-z]", with: "", options: .regularExpression)
                .split(separator: "\n", omittingEmptySubsequences: true)
                // curl and friends redraw a line with \r: keep what it shows last
                .map { String($0.split(separator: "\r", omittingEmptySubsequences: true).last ?? "") }
                .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty
                    && !$0.contains("% Total") && !$0.contains("Dload  Upload") }
        }
    }

    /// One sample per finished request (completion counter moved), so the sparkline shows request-to-request speed.
    private func record(_ s: BoxStatus) {
        guard phase == .ready, let d = s.lastDecodeTps, d > 0 else { return }
        if decodeHistory.isEmpty || s.completionTokens != lastTokens {
            decodeHistory = Array((decodeHistory + [d]).suffix(24))
            if let p = s.lastPrefillTps, p > 0 { prefillHistory = Array((prefillHistory + [p]).suffix(24)) }
        }
        lastTokens = s.completionTokens
    }

    func flash(_ key: String) {
        copied = key
        Task {
            try? await Task.sleep(for: .seconds(1.2))
            if copied == key { copied = nil }
        }
    }

    var phase: Phase {
        if busy != nil, status?.phase == "absent" || status?.phase == "stopped" { return .starting }
        if boxes.isEmpty, busy == nil, status?.phase == nil || status?.phase == "absent" { return .absent }
        return Phase(rawValue: status?.phase ?? "unknown") ?? .unknown
    }

    /// `--box NAME` for the selected box.
    private func boxArgs(_ args: [String], box: String? = nil) -> [String] {
        guard let b = box ?? selected else { return args }
        return ["--box", b] + args
    }

    private func switched() {
        status = nil
        decodeHistory = []; prefillHistory = []; lastTokens = nil
        previousPhase = .unknown; previousState = nil
        logLines = []
        confirmDelete = false
        // A box switch never carries a pending token choice or draft into the new box's view.
        strataTokenChoice.reset()
        hfTokenDraft = ""
        editingHfToken = false
        confirmForgetHf = false
        Task { await refresh() }
    }

    func select(_ box: String) {
        selected = box
        showBoxes = false
    }

    /// jade-5090, strata-4090, then -2, -3, ... (the same names jadebox picks).
    private func newName(_ gpu: String) -> String {
        let runtime = gpus.first { $0.gpu == gpu }?.runtime ?? "jade"
        return freeBoxName(gpu: gpu, runtime: runtime, taken: Set(boxes.map(\.box)).union(busyByBox.keys))
    }

    let jadebox: String
    private var pollTask: Task<Void, Never>?
    private var previousPhase: Phase = .unknown
    private var previousState: String?
    /// What the saved Tailscale key is: "none" (browser login), "authkey" or "oauth". Not per box.
    @Published var keyKind: String?
    /// This Mac's tailnet account and the credential new boxes will use. Not per box.
    @Published var tailscale: TailscaleInfo?
    /// Boxes whose tailnet join is being fixed up (Connect on a machine row).
    @Published var connectingTailscale: Set<String> = []
    /// Per-box tailnet state, keyed by box name (from `jadebox tailscale-box`).
    @Published var tailscaleByBox: [String: BoxTailscale] = [:]

    /// Shown next to the menu bar icon.
    @Published var menuBarMetric = MenuBarMetric(rawValue: UserDefaults.standard.string(forKey: "menuBarMetric") ?? "") ?? .none {
        didSet { UserDefaults.standard.set(menuBarMetric.rawValue, forKey: "menuBarMetric") }
    }

    /// A box waiting for a GPU: its place in line, or nil when none is queued.
    var queuedBoxPosition: Int? {
        if phase == .queued {
            return status?.queuePosition ?? boxes.first { $0.phase == "queued" }?.queuePosition
        }
        return boxes.first { $0.phase == "queued" }?.queuePosition
    }

    var menuBarText: String? {
        let metricText: String?
        switch menuBarMetric {
        case .queue, .none: metricText = nil
        case .sessionCost:
            let costs = boxes.compactMap(\.sessionCostUSD)
            metricText = costs.isEmpty ? nil : String(format: "$%.2f", costs.reduce(0, +))
        case .hourly:
            metricText = runningUSDPerHour > 0 ? String(format: "$%.2f/h", runningUSDPerHour) : nil
        case .decode:
            guard phase == .ready, let t = status?.lastDecodeTps else { return nil }
            metricText = "\(Int(t.rounded())) tok/s"
        }
        return menuBarLabel(queuePosition: queuedBoxPosition, metric: menuBarMetric, metricText: metricText)
    }

    /// One click towards a Tailscale OAuth client: opens the admin console's OAuth clients page and asks for
    /// the secret it shows (tskey-client-...).
    func connectTailscale() {
        if let u = URL(string: "https://login.tailscale.com/admin/settings/oauth") { NSWorkspace.shared.open(u) }
        editingKey = true
    }

    @Published var soundsOn = UserDefaults.standard.object(forKey: "soundsOn") as? Bool ?? true {
        didSet { UserDefaults.standard.set(soundsOn, forKey: "soundsOn") }
    }

    /// GPU assigned and box booted: Glass. Model serving: Hero. Setup failed: Basso. Stopped: Submarine.
    private func play(_ name: String) {
        guard soundsOn else { return }
        NSSound(named: NSSound.Name(name))?.play()
    }

    init() {
        let fromPlist = Bundle.main.object(forInfoDictionaryKey: "JadeboxPath") as? String
        jadebox = UserDefaults.standard.string(forKey: "jadeboxPath") ?? fromPlist ?? "jadebox"
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        loadDefaultModels()
        startPolling()
    }

    /// Static model for `JadeBar --snapshot` (design QA renders without a box).
    init(preview: BoxStatus, decode: [Double] = [], prefill: [Double] = [],
         boxes: [BoxSummary] = [], gpus: [GpuOption] = [], showBoxes: Bool = false) {
        jadebox = "jadebox"
        selected = boxes.isEmpty ? nil : preview.box
        status = preview
        self.boxes = boxes
        self.gpus = gpus
        self.showBoxes = showBoxes
        decodeHistory = decode
        prefillHistory = prefill
    }

    func startPolling() {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                let fast = (self?.phase.isTransitional ?? false) || !(self?.busyByBox.isEmpty ?? true)
                let tail = self?.logsOpen ?? false
                try? await Task.sleep(for: .seconds(tail ? 3 : fast ? 5 : 15))
            }
        }
    }

    func refresh() async {
        if let out = try? await Self.run(jadebox, ["key-kind"]), out.code == 0 {
            keyKind = out.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let out = try? await Self.run(jadebox, ["tailscale"]), out.code == 0,
           let info = try? JSONDecoder().decode(TailscaleInfo.self, from: Data(out.stdout.utf8)) {
            tailscale = info
        }
        if gpus.isEmpty, let out = try? await Self.run(jadebox, ["gpus"]), out.code == 0 {
            gpus = (try? JSONDecoder().decode([GpuOption].self, from: Data(out.stdout.utf8))) ?? []
        }
        if let out = try? await Self.run(jadebox, ["ls", "--json"]), out.code == 0,
           let list = try? JSONDecoder().decode(BoxList.self, from: Data(out.stdout.utf8)) {
            boxes = list.boxes
            let names = Set(list.boxes.map(\.box)).union(busyByBox.keys)
            if selected == nil || !names.contains(selected!) {
                let next = list.current.flatMap { names.contains($0) ? $0 : nil } ?? list.boxes.first?.box
                if next != selected { selected = next; return }   // switched() refreshes again
            }
        }
        await refreshTailscale()
        let asked = selected
        guard let out = try? await Self.run(jadebox, boxArgs(["status", "--json"])), out.code == 0,
              let s = try? JSONDecoder().decode(BoxStatus.self, from: Data(out.stdout.utf8)),
              asked == selected else { return }
        status = s
        let now = phase
        // a create or resume died (JadeBar restarted, Mac slept): pick setup up again, once per box
        if s.setupStalled == true, busyByBox[s.box] == nil, !resumeTried.contains(s.box) {
            resumeTried.insert(s.box)
            perform("Setting up", ["resume"])
        }
        record(s)
        if logsOpen { loadLogs() }
        if now == .ready, ompBox == s.box, s.omp == "off", s.endpoint != nil { runQuiet(["omp"]) }
        if now == .ready, previousPhase.isTransitional {
            play("Hero")
            notify("\(s.box) is ready", s.endpoint ?? s.model)
        } else if s.state == "running", let prev = previousState, prev != "running" {
            play("Glass")
        } else if s.state == "stopped", previousState == "running" {
            play("Submarine")
        }
        if now == .error, previousPhase != .error {
            play("Basso")
            notify("\(s.box) needs attention", s.setupLine ?? "Setup failed")
        }
        if now == .queued, previousPhase != .queued, previousPhase != .unknown {
            // joined the GPU line: one chime (unless sounds are off), so the user notices the wait.
            // previousPhase == .unknown means the app just started and the box was already queued.
            play("Glass")
        }
        previousPhase = now
        previousState = s.state
    }

    // MARK: actions

    func start(_ box: String? = nil) { perform("Starting", ["start"], box: box) }
    func stop(_ box: String? = nil) { perform("Stopping", ["stop"], box: box) }
    func delete(_ box: String? = nil) { perform("Deleting", ["delete", "--yes"], box: box) }

    /// Running boxes' combined price per hour.
    var runningUSDPerHour: Double {
        boxes.filter { $0.state == "running" }.reduce(0) { $0 + $1.hourlyUSD }
    }

    /// Default model id shown for GPU `gpu`: the stored choice, else the derived one from `gpus`.
    func defaultModel(for gpu: String) -> String? {
        defaultModels[gpu] ?? gpus.first { $0.gpu == gpu }?.defaultModel
    }

    /// Set (or clear, when `id` is nil or empty) the default model for GPU `gpu`.
    func setDefaultModel(_ gpu: String, _ id: String?) {
        let trimmed = id?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed.isEmpty { defaultModels.removeValue(forKey: gpu) } else { defaultModels[gpu] = trimmed }
        persistDefaultModels()
    }

    private var defaultModelsURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/instabox-llm/default-models.json")
    }

    private func loadDefaultModels() {
        guard let data = try? Data(contentsOf: defaultModelsURL),
              let dict = try? JSONDecoder().decode([String: String].self, from: data) else { return }
        defaultModels = dict
    }

    private func persistDefaultModels() {
        do {
            let data = try JSONSerialization.data(withJSONObject: defaultModels, options: [.prettyPrinted, .sortedKeys])
            try data.write(to: defaultModelsURL, options: [.atomic])
        } catch {
            lastError = "Could not save the default model: \(error.localizedDescription)"
        }
    }

    func create(gpu: String, useHfToken: Bool = false) {
        let name = newName(gpu)
        showBoxes = false
        resumeTried.remove(name)
        loadDefaultModels()   // a create from the terminal may have changed the stored default
        var args = ["create", "--gpu", gpu, "--name", name]
        if let m = defaultModels[gpu], !m.isEmpty { args += ["--model", m] }
        // The consent rule lives in strataTokenArguments (Core.swift): only an explicit Strata
        // opt-in appends the flag, so a stray create never carries the token.
        let runtime = gpus.first { $0.gpu == gpu }?.runtime
        args += strataTokenArguments(runtime: runtime, optedIn: useHfToken)
        perform("Creating", args, box: name)
        selected = name
    }

    /// Leaves the GPU queue. The create waiting on it is stopped by jadebox; its failure is expected.
    func cancelQueue(_ which: String? = nil) {
        guard let box = which ?? selected else { return }
        cancelled.insert(box)
        Task { [weak self] in
            guard let self else { return }
            let out = try? await Self.run(jadebox, boxArgs(["cancel"], box: box))
            if out?.code != 0 { lastError = out?.stderrTail ?? "Cancel failed" }
            busyByBox[box] = nil
            lineByBox[box] = nil
            await refresh()
        }
    }

    private func perform(_ label: String, _ args: [String], box: String? = nil) {
        guard let box = box ?? selected, busyByBox[box] == nil else { return }
        busyByBox[box] = label
        lineByBox[box] = nil
        lastError = nil
        cancelled.remove(box)
        Task { [weak self] in
            guard let self else { return }
            let result = try? await Self.run(jadebox, boxArgs(args, box: box)) { [weak self] line in
                Task { @MainActor in self?.lineByBox[box] = line }
            }
            if result?.code != 0, !cancelled.contains(box) {
                lastError = result?.stderrTail ?? "\(label) failed"
            }
            busyByBox[box] = nil
            lineByBox[box] = nil
            await refresh()
        }
    }

    func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    func runQuiet(_ args: [String]) {
        Task {
            let out = try? await Self.run(jadebox, boxArgs(args))
            if out?.code != 0 { lastError = out?.stderrTail ?? "jadebox \(args.joined(separator: " ")) failed" }
            else if let line = out?.stderrTail { notify("JadeBar", line.replacingOccurrences(of: "==> ", with: "")) }
            await refresh()
        }
    }

    func forgetKey() { runQuiet(["set-authkey", "--clear"]) }

    func copyPiConfig() {
        Task {
            if let out = try? await Self.run(jadebox, boxArgs(["pi-config"])), out.code == 0 { copy(out.stdout) }
        }
    }

    /// `jadebox diag` for the selected box, then shows the report in Finder.
    func collectDiagnostics() {
        guard let box = selected else { return }
        busyByBox[box] = "Collecting logs"
        Task { [weak self] in
            guard let self else { return }
            let out = try? await Self.run(jadebox, boxArgs(["diag"], box: box))
            busyByBox[box] = nil
            let path = out?.stdout.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if out?.code == 0, !path.isEmpty {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
            } else {
                lastError = out?.stderrTail ?? "Could not collect logs"
            }
        }
    }

    /// jadebox's action log, else the logs folder.
    func openLog() {
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/instabox-llm/logs")
        let file = dir.appendingPathComponent("jadebox.log")
        NSWorkspace.shared.open(FileManager.default.fileExists(atPath: file.path) ? file : dir)
    }

    func openDashboard() {
        let url = UserDefaults.standard.string(forKey: "dashboardURL") ?? "https://dashboard.instabox.sh/dashboard"
        if let u = URL(string: url) { NSWorkspace.shared.open(u) }
    }

    func openInTerminal(_ sub: String) {
        let box = selected.map { " --box '\($0)'" } ?? ""
        let cmd = "'\(jadebox)'\(box) \(sub)".replacingOccurrences(of: "\"", with: "\\\"")
        let script = """
        tell application "Terminal"
            activate
            do script "\(cmd)"
        end tell
        """
        var err: NSDictionary?
        NSAppleScript(source: script)?.executeAndReturnError(&err)
    }

    func toggleLaunchAtLogin() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() }
            else { try SMAppService.mainApp.register() }
        } catch { lastError = error.localizedDescription }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    private func notify(_ title: String, _ body: String) {
        let c = UNMutableNotificationContent()
        c.title = title
        c.body = body
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
    }

    // MARK: process

    struct Output: Sendable {
        var code: Int32
        var stdout: String
        var stderrTail: String?
    }

    nonisolated static func run(_ exe: String, _ args: [String],
                                input: String? = nil,
                                onLine: (@Sendable (String) -> Void)? = nil) async throws -> Output {
        let polling = args.contains("status") || args.contains("ls") || args.contains("gpus") || args.contains("key-kind")
        // Credential commands never log their input or stderr: a Keychain failure must not put a
        // secret (or a Keychain echo) into ~/Library/Logs/JadeBar.log.
        let credential = args.contains("set-authkey") || args.contains("set-hf-token")
        if !polling && !credential { AppLog.write("$ jadebox \(args.joined(separator: " "))") }
        do {
            let out = try await runProcess(exe, args, input: input, onLine: onLine)
            if !polling, !credential {
                AppLog.write("  exit \(out.code)\(out.stderrTail.map { ": " + $0 } ?? "")  [jadebox \(args.joined(separator: " "))]")
            } else if credential, out.code != 0, AppLog.due(args.first { !$0.hasPrefix("-") } ?? "") {
                AppLog.write("  exit \(out.code)  [jadebox \(args.first { !$0.hasPrefix("-") } ?? "?")]")
            }
            return out
        } catch {
            AppLog.write("  could not run \(exe): \(error.localizedDescription)")
            throw error
        }
    }

    private nonisolated static func runProcess(_ exe: String, _ args: [String], input: String?,
                                               onLine: (@Sendable (String) -> Void)?) async throws -> Output {
        try await withCheckedThrowingContinuation { cont in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: exe)
            p.arguments = args
            let out = Pipe(), err = Pipe()
            p.standardOutput = out
            p.standardError = err
            let errBuf = LineBuffer()
            err.fileHandleForReading.readabilityHandler = { h in
                let d = h.availableData
                guard !d.isEmpty, let s = String(data: d, encoding: .utf8) else { return }
                if let line = errBuf.append(s) { onLine?(line) }
            }
            p.terminationHandler = { proc in
                err.fileHandleForReading.readabilityHandler = nil
                let stdout = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                cont.resume(returning: Output(code: proc.terminationStatus, stdout: stdout, stderrTail: errBuf.last))
            }
            let inPipe = input.map { _ in Pipe() }
            if let inPipe { p.standardInput = inPipe }
            do {
                try p.run()
                if let inPipe, let input {
                    inPipe.fileHandleForWriting.write(Data(input.utf8))
                    try? inPipe.fileHandleForWriting.close()
                }
            } catch { cont.resume(throwing: error) }
        }
    }
}

/// ~/Library/Logs/JadeBar.log: every jadebox action JadeBar runs, its exit code and last message,
/// and failures to run jadebox at all. Status polls are logged only when they fail, at most once a minute.
enum AppLog {
    private static let queue = DispatchQueue(label: "JadeBar.log")
    nonisolated(unsafe) private static var lastFailure: [String: Date] = [:]
    static let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/JadeBar.log")

    nonisolated static func write(_ line: String) {
        let stamp = ISO8601DateFormatter().string(from: Date())
        queue.async {
            let data = Data("\(stamp) \(line)\n".utf8)
            if let h = try? FileHandle(forWritingTo: url) {
                h.seekToEndOfFile(); h.write(data); try? h.close()
            } else {
                try? data.write(to: url)
            }
        }
    }

    /// True once a minute per key: rate limit for repeating failures.
    nonisolated static func due(_ key: String) -> Bool {
        queue.sync {
            if let t = lastFailure[key], Date().timeIntervalSince(t) < 60 { return false }
            lastFailure[key] = Date()
            return true
        }
    }
}

