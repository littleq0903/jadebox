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
    @Published var busy: String?          // action in progress, e.g. "Creating"
    @Published var busyLine: String?      // last stderr line of that action
    @Published var lastError: String?
    @Published var launchAtLogin = SMAppService.mainApp.status == .enabled
    @Published var confirmDelete = false
    @Published var editingKey = false
    @Published var keyDraft = ""
    /// omp should point at jade as soon as the endpoint is up (set when toggled on before that).
    @Published var ompWanted = UserDefaults.standard.bool(forKey: "ompWanted") {
        didSet { UserDefaults.standard.set(ompWanted, forKey: "ompWanted") }
    }

    var needsKey: Bool { editingKey }
    var ompOn: Bool { status?.omp == "on" || ompWanted }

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

    func setOmp(_ on: Bool) {
        ompWanted = on
        if on, status?.endpoint != nil { runQuiet(["omp"]) }
        if !on, status?.omp == "on" { runQuiet(["omp", "off"]) }
    }
    @Published var copied: String?       // key of the row whose copy button shows a checkmark
    @Published var decodeHistory: [Double] = []
    @Published var prefillHistory: [Double] = []
    private var lastTokens: Double?
    @Published var logsOpen = false
    @Published var logLines: [String] = []

    func toggleLogs() {
        logsOpen.toggle()
        if logsOpen { loadLogs() }
    }

    private func loadLogs() {
        Task {
            guard let out = try? await Self.run(jadebox, ["logs", "--tail", "40"]) else { return }
            logLines = out.stdout
                .replacingOccurrences(of: "\u{1B}\\[[0-9;]*[A-Za-z]", with: "", options: .regularExpression)
                .split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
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
        return Phase(rawValue: status?.phase ?? "unknown") ?? .unknown
    }

    let jadebox: String
    private var pollTask: Task<Void, Never>?
    private var previousPhase: Phase = .unknown
    private var previousState: String?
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
        startPolling()
    }

    /// Static model for `JadeBar --snapshot` (design QA renders without a box).
    init(preview: BoxStatus, decode: [Double] = [], prefill: [Double] = []) {
        jadebox = "jadebox"
        status = preview
        decodeHistory = decode
        prefillHistory = prefill
    }

    func startPolling() {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                let fast = (self?.phase.isTransitional ?? false) || self?.busy != nil
                try? await Task.sleep(for: .seconds(fast ? 5 : 15))
            }
        }
    }

    func refresh() async {
        guard let out = try? await Self.run(jadebox, ["status", "--json"]), out.code == 0,
              let s = try? JSONDecoder().decode(BoxStatus.self, from: Data(out.stdout.utf8)) else { return }
        status = s
        let now = phase
        record(s)
        if logsOpen { loadLogs() }
        if now == .ready, ompWanted, s.omp == "off", s.endpoint != nil { runQuiet(["omp"]) }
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
        previousPhase = now
        previousState = s.state
    }

    // MARK: actions

    func start() { perform("Starting", ["start"]) }
    func stop() { perform("Stopping", ["stop"]) }
    func create() { perform("Creating", ["create"]) }
    func delete() { perform("Deleting", ["delete", "--yes"]) }

    private func perform(_ label: String, _ args: [String]) {
        guard busy == nil else { return }
        busy = label
        busyLine = nil
        lastError = nil
        Task { [weak self] in
            guard let self else { return }
            let result = try? await Self.run(jadebox, args) { [weak self] line in
                Task { @MainActor in self?.busyLine = line }
            }
            if result?.code != 0 {
                lastError = result?.stderrTail ?? "\(label) failed"
            }
            busy = nil
            busyLine = nil
            await refresh()
        }
    }

    func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    func runQuiet(_ args: [String]) {
        Task {
            let out = try? await Self.run(jadebox, args)
            if out?.code != 0 { lastError = out?.stderrTail ?? "jadebox \(args.joined(separator: " ")) failed" }
            else if let line = out?.stderrTail { notify("JadeBar", line.replacingOccurrences(of: "==> ", with: "")) }
            await refresh()
        }
    }

    func forgetKey() { runQuiet(["set-authkey", "--clear"]) }

    func copyPiConfig() {
        Task {
            if let out = try? await Self.run(jadebox, ["pi-config"]), out.code == 0 { copy(out.stdout) }
        }
    }

    func openDashboard() {
        let url = UserDefaults.standard.string(forKey: "dashboardURL") ?? "https://dashboard.instabox.sh/dashboard"
        if let u = URL(string: url) { NSWorkspace.shared.open(u) }
    }

    func openInTerminal(_ sub: String) {
        let cmd = "'\(jadebox)' \(sub)".replacingOccurrences(of: "\"", with: "\\\"")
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
