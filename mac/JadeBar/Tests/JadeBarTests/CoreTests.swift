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
