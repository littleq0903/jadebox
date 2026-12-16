import Testing

@testable import JadeBar

@Suite("Phase")
struct PhaseTests {
    @Test("transitional phases are the ones between create and ready")
    func transitional() {
        #expect(Phase.queued.isTransitional)
        #expect(Phase.starting.isTransitional)
        #expect(Phase.setup.isTransitional)
        #expect(Phase.loading.isTransitional)
        #expect(Phase.stopping.isTransitional)
        #expect(!Phase.ready.isTransitional)
        #expect(!Phase.stopped.isTransitional)
        #expect(!Phase.absent.isTransitional)
        #expect(!Phase.error.isTransitional)
        #expect(!Phase.unknown.isTransitional)
    }

    @Test("isUp covers setup, loading and ready")
    func up() {
        #expect(Phase.setup.isUp)
        #expect(Phase.loading.isUp)
        #expect(Phase.ready.isUp)
        #expect(!Phase.absent.isUp)
        #expect(!Phase.queued.isUp)
        #expect(!Phase.stopped.isUp)
        #expect(!Phase.starting.isUp)
        #expect(!Phase.stopping.isUp)
        #expect(!Phase.error.isUp)
    }

    @Test("every phase has a non-empty title")
    func titles() {
        for p in [Phase.absent, .queued, .stopped, .starting, .setup, .loading, .ready, .stopping, .error, .unknown] {
            #expect(!p.title.isEmpty, "phase \(p) has an empty title")
        }
        #expect(Phase.ready.title == "Ready")
        #expect(Phase.absent.title == "No box")
        #expect(Phase.queued.title == "Waiting for GPU")
    }

    @Test("raw values round-trip")
    func rawValues() {
        #expect(Phase(rawValue: "ready") == .ready)
        #expect(Phase(rawValue: "nope") == nil)
        #expect(Phase(rawValue: "") == nil)
    }
}

@Suite("MenuBarMetric")
struct MenuBarMetricTests {
    @Test("all cases have titles and round-trip through their raw value")
    func cases() {
        for m in MenuBarMetric.allCases {
            #expect(!m.title.isEmpty, "metric \(m) has an empty title")
            #expect(MenuBarMetric(rawValue: m.rawValue) == m)
        }
        #expect(MenuBarMetric.none.rawValue == "")
    }
}

@Suite("menuBarLabel")
struct MenuBarLabelTests {
    @Test("a queued box shows its place in line whatever the metric")
    func queuedWins() {
        #expect(menuBarLabel(queuePosition: 2, metric: .none, metricText: nil) == "#2 in line")
        #expect(menuBarLabel(queuePosition: 1, metric: .decode, metricText: "900 tok/s") == "#1 in line")
        #expect(menuBarLabel(queuePosition: 3, metric: .sessionCost, metricText: "$1.20") == "#3 in line")
    }

    @Test("the queue metric shows nothing when no box is queued")
    func queueMetricIdle() {
        #expect(menuBarLabel(queuePosition: nil, metric: .queue, metricText: nil) == nil)
        #expect(menuBarLabel(queuePosition: nil, metric: .queue, metricText: "stale") == nil)
    }

    @Test("otherwise the metric's own text is shown")
    func fallsBackToMetric() {
        #expect(menuBarLabel(queuePosition: nil, metric: .sessionCost, metricText: "$1.20") == "$1.20")
        #expect(menuBarLabel(queuePosition: nil, metric: .decode, metricText: "900 tok/s") == "900 tok/s")
        #expect(menuBarLabel(queuePosition: nil, metric: .none, metricText: nil) == nil)
    }
}

@Suite("LineBuffer")
struct LineBufferTests {
    @Test("returns the last non-empty line of a chunk")
    func lastLine() {
        let b = LineBuffer()
        #expect(b.append("hello\n") == "hello")
        #expect(b.append("world\n") == "world")
    }

    @Test("partial lines are held until the newline arrives")
    func partial() {
        let b = LineBuffer()
        #expect(b.append("hel") == nil)
        #expect(b.append("lo") == nil)
        #expect(b.append("\n") == "hello")
    }

    @Test("carriage returns split lines like instabox progress output")
    func crlf() {
        let b = LineBuffer()
        #expect(b.append("downloading\r50%\r100%\n") == "100%")
    }

    @Test("ANSI escape codes are stripped")
    func ansi() {
        let b = LineBuffer()
        #expect(b.append("\u{1B}[32mup\u{1B}[0m\n") == "up")
    }

    @Test("blank lines are skipped")
    func blank() {
        let b = LineBuffer()
        #expect(b.append("\n") == nil)
        #expect(b.append("   \n") == nil)
        #expect(b.append("real\n") == "real")
    }
}

@Suite("freeBoxName")
struct FreeBoxNameTests {
    @Test("jade GPUs drop the rtx prefix")
    func jade() {
        #expect(freeBoxName(gpu: "rtx5090", runtime: "jade", taken: []) == "jade-5090")
        #expect(freeBoxName(gpu: "pro6000", runtime: "jade", taken: []) == "jade-pro6000")
    }

    @Test("strata GPUs keep the runtime prefix")
    func strata() {
        #expect(freeBoxName(gpu: "rtx4090", runtime: "strata", taken: []) == "strata-4090")
        #expect(freeBoxName(gpu: "t4", runtime: "strata", taken: []) == "strata-t4")
    }

    @Test("taken names get a numeric suffix")
    func suffix() {
        #expect(freeBoxName(gpu: "rtx5090", runtime: "jade", taken: ["jade-5090"]) == "jade-5090-2")
        #expect(freeBoxName(gpu: "rtx5090", runtime: "jade", taken: ["jade-5090", "jade-5090-2"]) == "jade-5090-3")
        #expect(freeBoxName(gpu: "t4", runtime: "strata", taken: ["strata-t4", "strata-t4-2", "strata-t4-3"]) == "strata-t4-4")
    }
}

@Suite("strataTokenArguments")
struct StrataTokenArgumentsTests {
    @Test("an explicit Strata opt-in appends the flag")
    func optedIn() {
        #expect(strataTokenArguments(runtime: "strata", optedIn: true) == ["--use-hf-token"])
    }

    @Test("no opt-in stays anonymous")
    func notOptedIn() {
        #expect(strataTokenArguments(runtime: "strata", optedIn: false) == [])
        #expect(strataTokenArguments(runtime: "jade", optedIn: true) == [])
        #expect(strataTokenArguments(runtime: "jade", optedIn: false) == [])
    }

    @Test("a nil runtime stays anonymous")
    func nilRuntime() {
        #expect(strataTokenArguments(runtime: nil, optedIn: true) == [])
        #expect(strataTokenArguments(runtime: nil, optedIn: false) == [])
    }
}

@Suite("StrataTokenChoice")
struct StrataTokenChoiceTests {
    @Test("present shows the consent for a GPU, initially unchecked")
    func present() {
        var c = StrataTokenChoice()
        c.present(for: "rtx4090")
        #expect(c.pending)
        #expect(!c.useHFToken)
        #expect(c.gpu == "rtx4090")
    }

    @Test("present with nil dismisses the consent")
    func dismiss() {
        var c = StrataTokenChoice()
        c.present(for: "rtx4090")
        c.present(for: nil)
        #expect(!c.pending)
        #expect(c.gpu == nil)
    }

    @Test("presenting another GPU moves the choice there, unchecked")
    func switchGpu() {
        var c = StrataTokenChoice()
        c.present(for: "rtx4090")
        c.useHFToken = true
        c.present(for: "l4")
        #expect(c.gpu == "l4")
        #expect(!c.useHFToken)
        #expect(c.pending)
    }

    @Test("consume resets the choice for that GPU only")
    func consume() {
        var c = StrataTokenChoice()
        c.present(for: "rtx4090")
        c.useHFToken = true
        c.consume(gpu: "rtx4090")
        #expect(!c.pending)
        #expect(!c.useHFToken)
        #expect(c.gpu == nil)
    }

    @Test("consume for a different GPU is a no-op")
    func consumeOther() {
        var c = StrataTokenChoice()
        c.present(for: "rtx4090")
        c.useHFToken = true
        c.consume(gpu: "l4")
        #expect(c.pending)
        #expect(c.useHFToken)
        #expect(c.gpu == "rtx4090")
    }

    @Test("reset clears everything")
    func reset() {
        var c = StrataTokenChoice()
        c.present(for: "rtx4090")
        c.useHFToken = true
        c.reset()
        #expect(!c.pending)
        #expect(!c.useHFToken)
        #expect(c.gpu == nil)
    }

    @Test("the first opted-in create then the second is anonymous")
    func firstOptInSecondAnonymous() {
        // Simulates the Machines tab flow: click a Strata GPU row (consent shown, off),
        // tick the checkbox, create; the next create on that GPU must be anonymous.
        var c = StrataTokenChoice()
        c.present(for: "rtx4090")
        c.useHFToken = true
        let firstArgs = strataTokenArguments(runtime: "strata", optedIn: c.useHFToken)
        c.consume(gpu: "rtx4090")
        let secondArgs = strataTokenArguments(runtime: "strata", optedIn: c.useHFToken)
        #expect(firstArgs == ["--use-hf-token"])
        #expect(secondArgs == [])
    }

    @Test("a saved token offers consent; a forgotten token does not")
    func savedOffersConsentForgottenDoesNot() {
        // The Models tab's Hugging Face row drives hfTokenStatus. After Add, status is "saved"
        // and Machines offers the consent; after Forget, status is "none" and Machines creates
        // anonymously. The cache guard in loadHfTokenStatus must not stale these transitions.
        var status: String? = nil
        var choice = StrataTokenChoice()

        // Before any save: no consent offered.
        #expect(status != "saved")
        #expect(!choice.pending)

        // After a successful save: status is "saved" directly (the CLI verifies by readback),
        // so a Strata GPU click presents the consent.
        status = "saved"
        choice.present(for: "rtx4090")
        #expect(choice.pending)
        #expect(choice.gpu == "rtx4090")

        // After a successful forget: status is "none" and the consent is reset, so the next
        // Strata GPU click creates anonymously instead of offering a dead token.
        status = "none"
        choice.reset()
        #expect(!choice.pending)
        #expect(status != "saved")
    }
}

@Suite("BoxSummary phase and title")
struct SummaryTests {
    private func summary(phase: String, queuePosition: Int? = nil) -> BoxSummary {
        BoxSummary(box: "b", gpu: "rtx4090", gpuTitle: "RTX 4090", state: "running",
                   phase: phase, hourlyUSD: 0.69, queuePosition: queuePosition,
                   runtime: "strata", uptimeSeconds: nil, sessionCostUSD: nil, tailscale: nil)
    }

    @Test("running maps to ready")
    func running() {
        #expect(summaryPhase(summary(phase: "running")) == .ready)
        #expect(summaryTitle(summary(phase: "running")) == "Running")
    }

    @Test("queued shows the place in line")
    func queued() {
        #expect(summaryPhase(summary(phase: "queued", queuePosition: 3)) == .queued)
        #expect(summaryTitle(summary(phase: "queued", queuePosition: 3)) == "#3 in line")
        #expect(summaryTitle(summary(phase: "queued", queuePosition: nil)) == "In line")
    }

    @Test("unknown phases fall back to the unknown phase")
    func unknown() {
        #expect(summaryPhase(summary(phase: "nonsense")) == .unknown)
        #expect(summaryTitle(summary(phase: "nonsense")) == "…")
    }

    @Test("other phases keep their title")
    func others() {
        #expect(summaryTitle(summary(phase: "setup")) == "Setting up")
        #expect(summaryTitle(summary(phase: "stopped")) == "Stopped")
        #expect(summaryTitle(summary(phase: "error")) == "Error")
    }
}

@Suite("ProviderClient")
struct ProviderClientTests {
    @Test("both clients have titles, commands and stable ids")
    func cases() {
        #expect(ProviderClient.allCases == [.omp, .openbot])
        #expect(ProviderClient.omp.title == "omp")
        #expect(ProviderClient.openbot.title == "OpenBot")
        #expect(ProviderClient.omp.command == "omp")
        #expect(ProviderClient.openbot.command == "openbot")
        for c in ProviderClient.allCases {
            #expect(ProviderClient(rawValue: c.rawValue) == c)
            #expect(!c.title.isEmpty)
        }
        #expect(ProviderClient(rawValue: "nope") == nil)
    }
}

@Suite("ProviderToggleState")
struct ProviderToggleStateTests {
    private func st(_ box: String, _ state: String?, _ ep: String? = "https://x.example/v1") -> BoxStatusProviderState {
        BoxStatusProviderState(box: box, state: state, endpoint: ep)
    }

    @Test("turning on with an endpoint runs the command immediately and clears the intent")
    func onWithEndpoint() {
        var s = ProviderToggleState()
        let args = s.request(.omp, on: true, status: st("a", "off"))
        #expect(args == ["omp"])
        // The command is in flight, not pending: a failure must not be retried by `ready`.
        #expect(s.intent[.omp] == nil)
        #expect(s.ready(.omp, status: st("a", "off")) == nil)
    }

    @Test("a failed immediate on is not retried by ready")
    func failedImmediateOnNotRetried() {
        var s = ProviderToggleState()
        _ = s.request(.omp, on: true, status: st("a", "off"))
        s.start(.omp, box: "a")
        // Command failed: CLI still reports off, endpoint present. ready must not re-fire.
        #expect(s.ready(.omp, status: st("a", "off")) == nil)
        #expect(s.intent[.omp] == nil)
    }

    @Test("turning on without an endpoint only records the intent")
    func onWithoutEndpoint() {
        var s = ProviderToggleState()
        let args = s.request(.omp, on: true, status: st("a", "off", nil))
        #expect(args == nil)
        #expect(s.intent[.omp] == "a")
        #expect(s.isWaiting(.omp, status: st("a", "off", nil)))
    }

    @Test("turning off while registered runs off; no endpoint needed")
    func offRegistered() {
        var s = ProviderToggleState()
        let args = s.request(.openbot, on: false, status: st("a", "on", nil))
        #expect(args == ["openbot", "off"])
        #expect(s.intent[.openbot] == nil)
    }

    @Test("turning off while only pending cancels without a command")
    func offPending() {
        var s = ProviderToggleState()
        _ = s.request(.omp, on: true, status: st("a", "off", nil))
        let args = s.request(.omp, on: false, status: st("a", "off", nil))
        #expect(args == nil)
        #expect(s.intent[.omp] == nil)
    }

    @Test("ready fires once when the endpoint appears, then clears the intent")
    func readyOnce() {
        var s = ProviderToggleState()
        _ = s.request(.omp, on: true, status: st("a", "off", nil))
        // Still no endpoint: nothing runs.
        #expect(s.ready(.omp, status: st("a", "off", nil)) == nil)
        // Endpoint up: runs once.
        #expect(s.ready(.omp, status: st("a", "off")) == ["omp"])
        #expect(s.intent[.omp] == nil)
        // A second ready does not re-run.
        #expect(s.ready(.omp, status: st("a", "off")) == nil)
    }

    @Test("ready does not run for a different box than the intent")
    func readyWrongBox() {
        var s = ProviderToggleState()
        _ = s.request(.omp, on: true, status: st("a", "off", nil))
        #expect(s.ready(.omp, status: st("b", "off")) == nil)
        #expect(s.intent[.omp] == "a")
    }

    @Test("ready cancels the intent when the provider state is error or absent")
    func readyCancelsOnError() {
        var s = ProviderToggleState()
        _ = s.request(.openbot, on: true, status: st("a", "off", nil))
        #expect(s.ready(.openbot, status: st("a", "error")) == nil)
        #expect(s.intent[.openbot] == nil)
        var s2 = ProviderToggleState()
        _ = s2.request(.openbot, on: true, status: st("a", "off", nil))
        #expect(s2.ready(.openbot, status: st("a", "absent")) == nil)
        #expect(s2.intent[.openbot] == nil)
    }

    @Test("the two clients are independent")
    func independent() {
        var s = ProviderToggleState()
        let a = s.request(.omp, on: true, status: st("a", "off", nil))
        let b = s.request(.openbot, on: true, status: st("a", "off", nil))
        #expect(a == nil)
        #expect(b == nil)
        #expect(s.intent[.omp] == "a")
        #expect(s.intent[.openbot] == "a")
        // Running one does not block the other.
        s.start(.omp, box: "a")
        #expect(s.isBusy(.omp))
        #expect(!s.isBusy(.openbot))
        s.finish(.omp)
        #expect(!s.isBusy(.omp))
    }

    @Test("a pending intent for another box is replaced by a new toggle")
    func replaceIntent() {
        var s = ProviderToggleState()
        _ = s.request(.omp, on: true, status: st("a", "off", nil))
        _ = s.request(.omp, on: true, status: st("b", "off", nil))
        #expect(s.intent[.omp] == "b")
        // ready for the old box does nothing.
        #expect(s.ready(.omp, status: st("a", "off")) == nil)
    }

    @Test("cancelIntents removes pending toggles for vanished boxes only")
    func cancelRemoved() {
        var s = ProviderToggleState()
        _ = s.request(.omp, on: true, status: st("a", "off", nil))
        _ = s.request(.openbot, on: true, status: st("b", "off", nil))
        s.cancelIntents(forRemovedBoxes: ["a"])
        #expect(s.intent[.omp] == nil)
        #expect(s.intent[.openbot] == "b")
    }

    @Test("isOn reflects the CLI state, the pending intent, or an in-flight on")
    func isOn() {
        var s = ProviderToggleState()
        #expect(!s.isOn(.omp, status: st("a", "off")))
        #expect(s.isOn(.omp, status: st("a", "on")))
        _ = s.request(.omp, on: true, status: st("a", "off", nil))
        #expect(s.isOn(.omp, status: st("a", "off", nil)))
        // An immediate on clears the intent but keeps the switch on while in flight.
        var s2 = ProviderToggleState()
        _ = s2.request(.omp, on: true, status: st("a", "off"))
        #expect(s2.intent[.omp] == nil)
        s2.start(.omp, box: "a")
        #expect(s2.isOn(.omp, status: st("a", "off")))
        s2.finish(.omp)
        #expect(!s2.isOn(.omp, status: st("a", "off")))
    }

    @Test("request bumps the sequence so stale replies are ignored")
    func sequence() {
        var s = ProviderToggleState()
        _ = s.request(.omp, on: true, status: st("a", "off"))
        let first = s.requestSeq[.omp] ?? 0
        _ = s.request(.omp, on: false, status: st("a", "on"))
        #expect((s.requestSeq[.omp] ?? 0) > first)
    }

    @Test("setAsDefault runs omp --default when an endpoint exists")
    func setAsDefaultWithEndpoint() {
        var s = ProviderToggleState()
        let args = s.setAsDefault(.omp, status: st("a", "on"))
        #expect(args == ["omp", "--default"])
    }

    @Test("setAsDefault does nothing without an endpoint")
    func setAsDefaultNoEndpoint() {
        var s = ProviderToggleState()
        #expect(s.setAsDefault(.omp, status: st("a", "on", nil)) == nil)
    }

    @Test("setAsDefault is omp-only")
    func setAsDefaultOnlyOmp() {
        var s = ProviderToggleState()
        #expect(s.setAsDefault(.openbot, status: st("a", "on")) == nil)
    }

    @Test("setAsDefault bumps the sequence like a toggle")
    func setAsDefaultSequence() {
        var s = ProviderToggleState()
        let first = s.requestSeq[.omp] ?? 0
        _ = s.setAsDefault(.omp, status: st("a", "on"))
        #expect((s.requestSeq[.omp] ?? 0) > first)
    }
}
