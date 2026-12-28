import Foundation
import Synchronization
import Testing
@testable import SkyfallCore

@Suite struct CloudPlannerTests {
    private func control(_ label: String, _ role: String = "AXButton", x: Double = 100, y: Double = 100) -> Element {
        Element(id: "?", role: role, label: label, x: x, y: y, width: 80, height: 20, enabled: true)
    }

    private func answer(_ step: String, tokens: [(String, Double)] = []) -> Data {
        let content = JSON.stringify(.string(step))
        let logprobs = tokens.map { "{\"token\": \(JSON.stringify(.string($0.0))), \"logprob\": \($0.1)}" }.joined(separator: ",")
        return Data(#"{"choices": [{"message": {"content": \#(content)}, "logprobs": {"content": [\#(logprobs)]}}]}"#.utf8)
    }

    private func read(_ step: String, _ choices: [Element] = [], canLook: Bool = true, sawPicture: Bool = false) throws -> CloudStep {
        try readCloudStep(answer(step), choices: choices, canLook: canLook, sawPicture: sawPicture)
    }

    @Test("Only providers that keep nothing are asked, and the key stays out of the body")
    func body() throws {
        let screen = CloudScreen(appName: "Mail", elements: [control("Reply")])
        let body = JSON.stringify(cloudBody(
            CloudSettings(apiKey: "sk-secret", model: CloudSettings.fastModel), CloudGoal(request: "답장해줘"), screen, suggestions: [], canLook: true
        ))
        let sent = try #require(try JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any])
        let provider = try #require(sent["provider"] as? [String: Any])
        #expect(provider["data_collection"] as? String == "deny")
        #expect(provider["zdr"] as? Bool == true)
        #expect(sent["model"] as? String == "deepseek/deepseek-v4.1-flash-1214")
        #expect(body.contains("답장해줘"))
        #expect(!body.contains("sk-secret"))
        #expect(!body.contains("image_url"))
    }

    @Test("Claude is asked without the options it does not take")
    func claude() throws {
        let body = JSON.stringify(cloudBody(
            CloudSettings(apiKey: "k"), CloudGoal(request: "x"),
            CloudScreen(appName: "Mail", elements: []), suggestions: [], canLook: true
        ))
        let sent = try #require(try JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any])
        #expect(sent["model"] as? String == "anthropic/claude-sonnet-5.6")
        #expect((sent["reasoning"] as? [String: Any])?["effort"] as? String == "low")
        #expect(sent["temperature"] == nil && sent["logprobs"] == nil)
        let provider = try #require(sent["provider"] as? [String: Any])
        #expect(provider["data_collection"] as? String == "deny")
        #expect(provider["zdr"] == nil)
        #expect(CloudSettings(apiKey: "k", model: "anthropic/claude-haiku-5.5").effort == nil)
        #expect(CloudSettings(apiKey: "k", model: "anthropic/claude-haiku-5.5", effort: "low").effort == "low")
    }

    @Test("A fence around the answer does no harm")
    func fenced() throws {
        let step = try read("```json\n{\"action\": \"done\", \"element\": null, \"text\": null, \"last\": true}\n```")
        guard case .done = step.action else { Issue.record("not done"); return }
    }

    @Test("The prompt tells switches, same names, fields and history apart")
    func prompt() {
        var toggle = control("Wi-Fi", "AXCheckBox")
        toggle.on = true
        var screen = CloudScreen(appName: "Settings", elements: [
            toggle, control("Ann", "AXStaticText", x: 0, y: 200), control("Open", x: 200, y: 200),
            control("Ben", "AXStaticText", x: 0, y: 300), control("Open", x: 200, y: 300), control("Name", "AXTextField", y: 400),
        ], menus: [control("Quit", "AXMenuItem")])
        screen.fieldTexts = [5: "Kim"]
        let text = cloudPrompt(
            CloudGoal(request: "turn it off", done: ["click Network"], lastStepChanged: false), screen, suggestions: ["a", "b"],
            canLook: true
        )
        #expect(text.contains("\"Wi-Fi\" @140,110 [on]"))
        #expect(text.contains("beside \"Ann\"") && text.contains("beside \"Ben\""))
        #expect(text.contains("holds \"Kim\""))
        #expect(text.contains("6 Quit") || text.contains("6 \"Quit\""))
        #expect(text.contains("1. click Network") && text.contains("changed nothing"))
        #expect(text.contains("A: a") && text.contains("B: b"))
    }

    @Test("A list seen from top to end is not offered for more scrolling")
    func walkedLists() {
        var row = control("Printers", "AXRow")
        row.area = ScrollArea(x: 0, y: 0, width: 200, height: 400, above: true, below: false)
        let screen = CloudScreen(appName: "Settings", elements: [row])
        var goal = CloudGoal(request: "open Game Center")
        #expect(cloudPrompt(goal, screen, suggestions: [], canLook: true).contains("more items out of view: scroll up"))
        goal.walked = [ScrollArea(x: 0, y: 0, width: 200, height: 400, above: false, below: true)]
        let text = cloudPrompt(goal, screen, suggestions: [], canLook: true)
        #expect(text.contains("You have seen all of the list") && !text.contains("more items out of view"))
    }

    @Test("Each answer becomes an action of the usual vocabulary")
    func reading() throws {
        let choices = [control("Send"), control("Name", "AXTextField")]
        guard case .act(let click) = try read(#"{"action": "click", "element": 0, "text": null, "last": true}"#, choices).action,
            case .click(let element, _, _)? = click.first
        else { Issue.record("no click"); return }
        #expect(element.label == "Send")
        guard case .act(let keys) = try read(#"{"action": "press", "element": null, "text": "1 2 + 7 * 3 =", "last": false}"#).action
        else { Issue.record("no keys"); return }
        #expect(keys.count == 7)
        guard case .done = try read(#"{"action": "done", "element": null, "text": null, "last": true}"#).action
        else { Issue.record("not done"); return }
    }

    @Test("An answer that makes no sense is not carried out", arguments: [
        #"{"action": "click", "element": 9, "text": null, "last": false}"#,
        #"{"action": "click", "element": null, "text": "Send", "last": false}"#,
        #"{"action": "type", "element": 0, "text": "", "last": false}"#,
        #"{"action": "open_url", "element": null, "text": "file:///etc/passwd", "last": false}"#,
        #"{"action": "approve", "element": null, "text": null, "last": false}"#,
        #"{"action": "click_picture", "element": null, "text": "x", "x": 5, "y": 5, "last": false}"#,
        "I would click Send.",
    ])
    func nonsense(_ step: String) {
        #expect(throws: CloudError.self) { try read(step, [control("Send")]) }
    }

    @Test("A disabled control is not clicked")
    func disabled() {
        var send = control("Send")
        send.enabled = false
        #expect(throws: CloudError.self) { try read(#"{"action": "click", "element": 0, "text": null, "last": false}"#, [send]) }
    }

    @Test("How sure the model was is read from the action and the control alone")
    func confidence() throws {
        let p = cloudConfidence([
            ("{\"parts\": \"", -3), ("x\", \"action\": \"", 0), ("click", -0.1), ("\", \"element\": ", 0), ("1", -0.7), ("2", 0),
            (", \"text\": ", 0), ("null", -5), ("}", 0),
        ])
        #expect(abs(try #require(p) - exp(-0.7)) < 0.001)
        #expect(cloudConfidence([]) == nil)
    }

    @Test("Text and addresses the person did not give are noticed")
    func provenance() {
        #expect(isFromRequest("fresh milk", request: "write Fresh milk, please"))
        #expect(!isFromRequest("4417", request: "write the code"))
        #expect(!carriesMore("https://www.youtube.com/results?search_query=lofi", than: "search lofi on youtube")
            || !carriesMore("https://www.google.com/search?q=lofi", than: "google lofi"))
        #expect(carriesMore("https://example.com/?d=secret123", than: "open example.com"))
    }

    @Test("Each way to fail says why", arguments: [(401, "key"), (402, "credit"), (429, "busy"), (500, "error")])
    func refusals(_ status: Int, _ word: String) async {
        let planner = CloudPlanner(CloudSettings(apiKey: "k")) { _ in (Data(#"{"error": {"message": "no"}}"#.utf8), status) }
        do {
            _ = try await planner.nextStep(CloudGoal(request: "x"), on: CloudScreen(appName: "Mail", elements: []))
            Issue.record("no error")
        } catch {
            #expect((error as? CloudError)?.reason.contains(word) == true)
        }
    }
}
