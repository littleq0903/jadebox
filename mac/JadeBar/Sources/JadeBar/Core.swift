import Foundation

// Pure logic with no AppKit/SwiftUI dependency, so a test target can compile and exercise it
// without the menu bar app. Everything here is also used by BoxModel/PanelView/JadeBarApp.

/// One row of `jadebox ls --json`.
struct BoxSummary: Decodable, Equatable, Identifiable {
    var box: String
    var gpu: String
    var gpuTitle: String
    var state: String
    var phase: String
    var hourlyUSD: Double
    var queuePosition: Int?
    var runtime: String?
    var uptimeSeconds: Int?
    var sessionCostUSD: Double?
    /// This box's tailnet state, from `jadebox tailscale-box`: null until the box exists.
    var tailscale: BoxTailscale?
    var id: String { box }
}

/// One box's tailnet state: is it on the tailnet, and which credential it joined with.
struct BoxTailscale: Decodable, Equatable {
    var state: String?    // instabox state: running, stopped, …
    var online: Bool?     // online as a tailscale peer
    var credential: String? // "none" | "authkey" | "oauth"
}

enum Phase: String {
    case absent, queued, stopped, starting, setup, loading, ready, stopping, error, unknown

    var isTransitional: Bool { [.queued, .starting, .setup, .loading, .stopping].contains(self) }
    var isUp: Bool { [.setup, .loading, .ready].contains(self) }

    var title: String {
        switch self {
        case .absent: "No box"
        case .queued: "Waiting for GPU"
        case .stopped: "Stopped"
        case .starting: "Starting"
        case .setup: "Setting up"
        case .loading: "Loading model"
        case .ready: "Ready"
        case .stopping: "Stopping"
        case .error: "Error"
        case .unknown: "…"
        }
    }
}

enum MenuBarMetric: String, CaseIterable, Identifiable {
    case queue, none = "", sessionCost, hourly, decode
    var id: String { rawValue }
    var title: String {
        switch self {
        case .queue: "Queue Position"
        case .none: "Icon Only"
        case .sessionCost: "Session Cost"
        case .hourly: "Cost per Hour"
        case .decode: "Decode Speed"
        }
    }
}

/// Menu bar text: while a box waits for a GPU, its place in line is always shown (next to the icon),
/// whatever the chosen metric. Otherwise the metric's value.
func menuBarLabel(queuePosition: Int?, metric: MenuBarMetric, metricText: String?) -> String? {
    if let p = queuePosition { return "#\(p) in line" }
    switch metric {
    case .queue: return nil
    default: return metricText
    }
}

/// Keeps the last non-empty stderr line (instabox progress lines end in \r or \n).
final class LineBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var pending = ""
    private(set) var last: String?

    func append(_ s: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        pending += s
        let parts = pending.components(separatedBy: CharacterSet(charactersIn: "\r\n"))
        pending = parts.last ?? ""
        let line = parts.dropLast().map { $0.trimmingCharacters(in: .whitespaces) }.last { !$0.isEmpty }
        if let line {
            last = line.replacingOccurrences(of: "\u{1B}\\[[0-9;]*[A-Za-z]", with: "", options: .regularExpression)
            return last
        }
        return nil
    }
}

/// jade-5090, strata-4090, then jade-5090-2, -3, ... (the names jadebox picks).
/// `runtime` is the GPU's runtime; `taken` the names already in use.
func freeBoxName(gpu: String, runtime: String, taken: Set<String>) -> String {
    let base = runtime + "-" + (gpu.hasPrefix("rtx") ? String(gpu.dropFirst(3)) : gpu)
    var name = base, n = 1
    while taken.contains(name) { n += 1; name = "\(base)-\(n)" }
    return name
}

/// The phase a Machines-tab row shows for a box summary.
func summaryPhase(_ b: BoxSummary) -> Phase {
    b.phase == "running" ? .ready : Phase(rawValue: b.phase) ?? .unknown
}

/// The row title for a box summary: a queued box shows its place in line.
func summaryTitle(_ b: BoxSummary) -> String {
    switch b.phase {
    case "running": return "Running"
    case "queued": return b.queuePosition.map { "#\($0) in line" } ?? "In line"
    default: return summaryPhase(b).title
    }
}

/// The create arguments for a GPU row's Hugging Face token consent.
///
/// The token reaches the box only when the user explicitly opted in (a Strata GPU row with the
/// checkbox ticked), so non-Strata rows and unticked rows stay anonymous. The CLI enforces the
/// same rule; this keeps the app from even offering a stray `--use-hf-token`.
func strataTokenArguments(runtime: String?, optedIn: Bool) -> [String] {
    guard optedIn, runtime == "strata" else { return [] }
    return ["--use-hf-token"]
}

/// The two model providers JadeBar can point a box at: omp (default model) and OpenBot
/// (custom provider entry). Each has its own independent switch and pending-toggle state.
enum ProviderClient: String, CaseIterable, Identifiable {
    case omp, openbot
    var id: String { rawValue }

    /// The display name shown next to the switch.
    var title: String {
        switch self {
        case .omp: "omp"
        case .openbot: "OpenBot"
        }
    }

    /// The `jadebox` subcommand for this provider.
    var command: String { rawValue }
}

/// Per-provider toggle bookkeeping for the panel's Model providers row.
///
/// Each client tracks the box the user wants registered (`intent`), the box whose command is
/// currently running (`running`), and whether the CLI status for that client is in an error or
/// absent state that should cancel a pending toggle. `request` decides what to do when the
/// switch is flipped; `ready` is called when a fresh status arrives and decides whether the
/// pending intent for a box that now has an endpoint should execute (once); `finish` clears
/// the running marker after the command completes.
struct ProviderToggleState: Equatable {
    /// The box the user asked to register for this provider, or nil when the switch is off.
    /// Persisted across launches so a toggle made before the endpoint exists survives a restart.
    var intent: [ProviderClient: String] = [:]
    /// The box whose `jadebox <provider>` command is running, per client.
    var running: [ProviderClient: String] = [:]
    /// Monotonic request counter: a status reply older than the latest request is ignored.
    var requestSeq: [ProviderClient: Int] = [:]

    /// True when the switch for `client` should show on: the CLI says it is registered for
    /// the selected box, a toggle is pending for it, or an "on" command for it is in
    /// flight (so the switch does not flicker off between the flip and the refresh).
    func isOn(_ client: ProviderClient, status: BoxStatusProviderState) -> Bool {
        if status.state == "on" { return true }
        if intent[client] != nil { return true }
        // An on-command in flight: show on until the CLI confirms (or the command fails).
        if running[client] != nil, status.state != "on" { return true }
        return false
    }

    /// True while a command for `client` is running (the switch is disabled).
    func isBusy(_ client: ProviderClient) -> Bool { running[client] != nil }

    /// The user flipped the switch for `client` to `on`/`off` for `status.box`.
    ///
    /// Returns the CLI arguments to run now, or nil when nothing should run:
    /// - turning off while registered runs `[provider, "off"]`
    /// - turning off while only pending cancels the pending intent (no command)
    /// - turning on with an endpoint runs `[provider]` immediately
    /// - turning on without an endpoint only records the intent (the switch shows on,
    ///   the panel says "Waiting for endpoint"); `ready` executes it later, once.
    mutating func request(_ client: ProviderClient, on: Bool, status: BoxStatusProviderState) -> [String]? {
        requestSeq[client, default: 0] += 1
        let box = status.box
        if !on {
            intent[client] = nil
            if status.state == "on" {
                // Registered: remove it. An off never needs an endpoint.
                return [client.rawValue, "off"]
            }
            return nil // was only pending: cancelled
        }
        if let ep = status.endpoint, !ep.isEmpty {
            // Dispatch now: the command is in flight (tracked by `running`), so the
            // intent is cleared. A failure must NOT be retried by `ready` — the user
            // flips the switch again to retry. Only the pending case keeps the intent.
            intent[client] = nil
            return [client.rawValue]
        }
        // No endpoint yet: record the intent; `ready` executes it once later.
        intent[client] = box
        return nil
    }

    /// A fresh status arrived. If the pending intent for this client matches the status box
    /// and the box now has an endpoint, return the command to run once (and clear the intent
    /// so it does not loop). Error or absent cancels the pending toggle. Returns nil otherwise.
    mutating func ready(_ client: ProviderClient, status: BoxStatusProviderState) -> [String]? {
        guard let box = intent[client], box == status.box else { return nil }
        // Error or absent: cancel the pending toggle rather than retry forever.
        if status.state == "error" || status.state == "absent" {
            intent[client] = nil
            return nil
        }
        guard let ep = status.endpoint, !ep.isEmpty else { return nil }
        // The CLI state is authoritative: already on means nothing to do.
        guard status.state != "on" else {
            intent[client] = nil
            return nil
        }
        intent[client] = nil
        return [client.rawValue]
    }

    /// The user asked to make `client`'s registered model the app's global default
    /// (`jadebox omp --default`). Returns the command to run now, or nil when nothing
    /// should run: only omp has a global default, and the command needs an endpoint.
    /// Unlike `request`, a failure is simply not retried — the user clicks again.
    mutating func setAsDefault(_ client: ProviderClient, status: BoxStatusProviderState) -> [String]? {
        guard client == .omp else { return nil }
        requestSeq[client, default: 0] += 1
        guard let ep = status.endpoint, !ep.isEmpty else { return nil }
        return [client.rawValue, "--default"]
    }

    /// The command for `client` finished (success or failure): clear the running marker.
    mutating func finish(_ client: ProviderClient) {
        running[client] = nil
    }

    /// The box whose command is running for `client`, if any.
    func runningBox(_ client: ProviderClient) -> String? { running[client] }

    /// Mark a command as running for `client` on `box`.
    mutating func start(_ client: ProviderClient, box: String) {
        running[client] = box
    }

    /// Cancel pending intents for boxes that no longer exist or whose provider state is
    /// error/absent in a way that should not keep retrying. Called when the box list changes.
    mutating func cancelIntents(forRemovedBoxes removed: Set<String>) {
        for (client, box) in intent where removed.contains(box) {
            intent[client] = nil
        }
    }

    /// True when the pending intent for `client` is waiting for an endpoint (no command yet).
    func isWaiting(_ client: ProviderClient, status: BoxStatusProviderState) -> Bool {
        intent[client] == status.box && status.endpoint == nil
    }
}

/// The slice of BoxStatus the toggle state needs (kept separate so Core.swift stays free of
/// the AppKit-bound BoxStatus and tests can build it without a full panel).
struct BoxStatusProviderState: Equatable {
    var box: String
    var state: String?   // "on", "off", "error", "absent", or nil
    var endpoint: String?

    init(box: String, state: String?, endpoint: String?) {
        self.box = box
        self.state = state
        self.endpoint = endpoint
    }
}

/// The Machines tab's pending "use the Hugging Face token" choice for one GPU row.
///
/// Set when a Strata GPU row is clicked while a token is saved; the checkbox starts off, and the
/// choice is consumed (reset) when the create starts, so the next create on that GPU is anonymous
/// unless the user opts in again. `pending` is the value the view reads; `useHFToken` is what the
/// checkbox shows.
struct StrataTokenChoice: Equatable {
    var pending = false
    var useHFToken = false

    /// The GPU whose row is showing the consent UI, or nil.
    var gpu: String?

    /// Clicking a GPU row offers the consent (initially unchecked); nil dismisses it.
    mutating func present(for newGpu: String?) {
        gpu = newGpu
        useHFToken = false
        pending = newGpu != nil
    }

    /// Starting the create consumes this GPU's choice; a nil `gpu` resets everything.
    mutating func consume(gpu: String?) {
        guard let gpu, gpu == self.gpu else { return }
        self.gpu = nil
        useHFToken = false
        pending = false
    }

    /// The saved token disappeared (or was never saved): no row can show the consent UI.
    mutating func reset() {
        gpu = nil
        useHFToken = false
        pending = false
    }
}
