import Foundation
import Synchronization
import Testing
@testable import SkyfallCore
@testable import SkyfallSession

/// The online planner in the live loop. The network is scripted; the rules
/// that follow an answer are the production ones.
@Suite struct CloudStepTests {
    private final class Network: Sendable {
        private let state: Mutex<(answers: [String], bodies: [String])>
        init(_ answers: [String]) { state = Mutex((answers, [])) }
        var bodies: [String] { state.withLock { $0.bodies } }

        func planner(p: Double = 1) -> CloudPlanner {
            CloudPlanner(CloudSettings(apiKey: "test")) { [self] request in
                guard let body = request.httpBody else { return (Data(), 200) } // the warm-up
                let answer = state.withLock { state -> String? in
                    state.bodies.append(String(decoding: body, as: UTF8.self))
                    return state.answers.isEmpty ? nil : state.answers.removeFirst()
                }
                guard let answer else { throw URLError(.notConnectedToInternet) }
                let whole = JSON.stringify(.string(answer))
                return (Data("""
                    {"choices": [{"message": {"content": \(whole)}, "logprobs": {"content": [{"token": \(whole), "logprob": \(log(p))}]}}]}
                    """.utf8), 200)
            }
        }
    }

    private static func step(_ action: String, _ element: Int? = nil, _ text: String? = nil, last: Bool = false) -> String {
        let text = text.map { "\"\($0)\"" } ?? "null"
        return #"{"parts": "", "action": "\#(action)", "element": \#(element.map(String.init) ?? "null"), "text": \#(text), "note": null, "last": \#(last)}"#
    }

    private func harness(
        _ network: Network, p: Double = 1, app: String = "Notepad", compares: Bool = false, local: String? = nil,
        controls: [(String, String)] = [("New Note", "AXButton"), ("Body", "AXTextArea"), ("Delete", "AXButton")]
    ) throws -> LiveHarness {
        let elements = controls.enumerated().map {
            Element(id: "?", role: $0.element.1, label: $0.element.0, x: 100, y: 100 + 40 * Double($0.offset), width: 80,
                height: 20, enabled: true)
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("skyfall-cloud-\(UUID().uuidString).txt")
        try elements.map { "\($0.role)|\($0.label)|\($0.x)|\($0.y)|\($0.width)|\($0.height)" }
            .joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
        let model = FakeModel()
        model.picker = { options, _ in options.firstIndex { $0.label == local } }
        let harness = LiveHarness(tree: url, elements: elements, appName: app, model: model)
        harness.driver.cloudPlanner = network.planner(p: p)
        harness.driver.comparesCloudSteps = compares
        // The scripted answers are instant; the point is what is made of them.
        harness.driver.localOpinionMs = 10_000
        harness.driver.secondLookMs = 20_000
        harness.enableLive()
        return harness
    }

    private func run(_ harness: LiveHarness, _ request: String) async throws -> ResponseStatus? {
        harness.driver.submitRequest(request)
        try await harness.collector.waitUntil(timeout: 15) { $0.lastResponse() != nil }
        return harness.collector.all.lastResponse()
    }

    private func clicks(_ harness: LiveHarness) -> [String] {
        harness.poster.events.filter { $0.hasPrefix("mouseDown") }
    }

    private func asked(_ harness: LiveHarness) -> Bool {
        harness.collector.all.contains { if case .confirmRequest = $0 { true } else { false } }
    }

    @Test("Being shown where something is stays on this Mac, which can point", arguments: [
        "Where is Delete?", "Montre-moi le bouton Delete",
    ])
    func pointsHere(request: String) async throws {
        let network = Network([Self.step("click", 2, last: true)])
        let harness = try harness(network, local: "Delete")
        _ = try await run(harness, request)
        #expect(network.bodies.isEmpty)
        #expect(clicks(harness).isEmpty)
    }

    @Test("Steps come from the online model until it says done")
    func plansOnline() async throws {
        let network = Network([Self.step("click", 0), Self.step("type", 1, "우유"), Self.step("done", last: true)])
        let harness = try harness(network)
        #expect(try await run(harness, "우유라고 메모해줘") == .completed)
        #expect(clicks(harness).first == "mouseDown 140,110")
        #expect(harness.poster.events.contains("text 우유"))
        #expect(network.bodies.count == 3)
        #expect(network.bodies.last?.contains("click New Note, a ") == true)
    }

    @Test("Without a connection this Mac plans alone")
    func fallsBack() async throws {
        let network = Network([])
        let harness = try harness(network, local: "New Note")
        harness.driver.submitRequest("Make me a note")
        try await harness.collector.waitUntil(timeout: 15) { _ in !self.clicks(harness).isEmpty }
        #expect(clicks(harness).first == "mouseDown 140,110")
        #expect(!network.bodies.isEmpty)
    }

    @Test("An answer that cannot be used is asked for again, once, with the reason")
    func asksAgain() async throws {
        let bad = Self.step("open_url", nil, "x-apple.systempreferences:com.apple.Game-Center")
        let network = Network([bad, Self.step("cannot", nil, "There is no such pane.")])
        let harness = try harness(network, local: "New Note")
        _ = try await run(harness, "Open the Game Center settings")
        #expect(network.bodies.count == 2)
        #expect(network.bodies.first?.contains("could not be used") == false)
        #expect(network.bodies.last?.contains("could not be used: open_url takes only a web address") == true)
        #expect(clicks(harness).isEmpty)

        let stubborn = Network([bad, bad, Self.step("click", 2)])
        let other = try self.harness(stubborn, local: "New Note")
        other.driver.submitRequest("Make me a note")
        try await other.collector.waitUntil(timeout: 15) { _ in !self.clicks(other).isEmpty }
        // This Mac took over after the second one.
        #expect(clicks(other).first == "mouseDown 140,110")
    }

    @Test("Nothing is sent while a password app is in front")
    func passwordApps() async throws {
        let network = Network([Self.step("click", 0)])
        let harness = try harness(network, app: "1Password", local: "New Note")
        harness.driver.submitRequest("Make me a note")
        try await harness.collector.waitUntil(timeout: 15) { $0.lastResponse() != nil || !self.clicks(harness).isEmpty }
        #expect(network.bodies.isEmpty)
    }

    @Test("The online model cannot approve a risky step")
    func riskyStep() async throws {
        let network = Network([Self.step("click", 2)])
        let harness = try harness(network)
        harness.driver.submitRequest("clean this up")
        try await harness.collector.waitUntil(timeout: 15) { _ in self.asked(harness) }
        #expect(clicks(harness).isEmpty)
    }

    @Test("It is not asked again when it is sure, and is when it is not")
    func secondLook() async throws {
        for (p, outcome, calls) in [(1.0, CloudStepReport.Outcome.kept, 1), (0.8, .switched, 2)] {
            let network = Network([Self.step("click", 1), Self.step("click", 0)])
            let harness = try harness(network, p: p, compares: true, local: "New Note")
            let reports = Mutex<[CloudStepReport]>([])
            harness.driver.cloudStepReported = { report in reports.withLock { $0.append(report) } }
            harness.driver.submitRequest("Make me a note")
            try await harness.collector.waitUntil(timeout: 15) { _ in reports.withLock { !$0.isEmpty } }
            let first = try #require(reports.withLock { $0.first })
            #expect(first.outcome == outcome)
            #expect(first.calls == calls)
            harness.driver.cancelCurrentRequest()
        }
    }

    @Test("When a third answer comes out, the person is asked")
    func unsettled() async throws {
        let network = Network([Self.step("click", 1), Self.step("click", 3)])
        let harness = try harness(network, p: 0.8, compares: true, local: "New Note", controls: [
            ("New Note", "AXButton"), ("Body", "AXTextArea"), ("Delete", "AXButton"), ("Share", "AXButton"),
        ])
        harness.driver.submitRequest("Make me a note")
        try await harness.collector.waitUntil(timeout: 15) { _ in self.asked(harness) }
        #expect(clicks(harness).isEmpty)
    }

    @Test("\"Done\" and \"I don't know\" from this Mac are no objection")
    func weakObjections() {
        #expect(CloudNextStep(local: .complete) == nil)
        #expect(CloudNextStep(local: .blocked("stuck")) == nil)
    }

    @Test("Looking around needs no yes; a click nobody is sure of does")
    func confirmed() {
        let button = Element(id: "?", role: "AXButton", label: "Share", x: 0, y: 0, width: 9, height: 9, enabled: true)
        func confirms(_ action: PlannedAction, p: Double) -> Bool {
            var step = CloudNextStep(next: .act(Decision(task: "", stage: .model, p: p, actions: [action])), isLast: false, p: p)
            step.askWhenUnsure()
            if case .act(let decision) = step.next { return decision.needsConfirmation }
            return false
        }
        #expect(confirms(.click(element: button, x: 0, y: 0), p: 0.4))
        #expect(!confirms(.click(element: button, x: 0, y: 0), p: 0.6))
        #expect(!confirms(.scroll(direction: .down, amount: 1, at: nil), p: 0.1))
    }
}
