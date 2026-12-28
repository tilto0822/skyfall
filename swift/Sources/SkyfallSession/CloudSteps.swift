import Foundation
import SkyfallCore

// ---------------------------------------------------------------------------
// Steps planned online, next to the answer of this Mac
// ---------------------------------------------------------------------------

/// A step from either side, in a form that can be compared.
struct CloudNextStep: Sendable {
    var next: LiveNextStep
    /// Nothing is left to look at after this step.
    var isLast: Bool
    var p: Double?

    init(next: LiveNextStep, isLast: Bool, p: Double?) {
        (self.next, self.p) = (next, p)
        // A click or a text may have missed: the screen has the last word.
        // The other steps report themselves whether they worked.
        var reports = true
        if case .act(let decision) = next {
            switch decision.actions.first {
            case .open?, .openURL?, .scroll?, .press?: reports = true
            default: reports = false
            }
        }
        self.isLast = isLast && reports
    }

    /// The answer of this Mac; nil when it has none. "I don't know" is no
    /// objection to a step, but one of two buttons with the same name is.
    init?(local: LiveNextStep) {
        switch local {
        // Nor is "done": it often misses a part, and then a request would end
        // early and be reported as finished.
        case .blocked, .complete: return nil
        case .act(let decision):
            switch decision.actions.first {
            case nil, .answer?, .decline?: return nil
            case .ask(let question)? where twinLabel(inQuestion: question) == nil: return nil
            default: break
            }
        }
        self.init(next: local, isLast: false, p: nil)
    }

    /// The very step that was just done, as the history has it.
    func repeatsStep(_ last: String) -> Bool {
        guard let first = actions.first, !isRepeatableStep(first) else { return false }
        return livePerformedSummary(first).replacingOccurrences(of: " (was on)", with: "")
            .replacingOccurrences(of: " (was off)", with: "")
            == last.replacingOccurrences(of: " (was on)", with: "").replacingOccurrences(of: " (was off)", with: "")
    }

    private var actions: [PlannedAction] {
        if case .act(let decision) = next { return decision.actions }
        return []
    }

    var isDone: Bool {
        if case .complete = next { return true }
        return false
    }

    func isSame(as other: CloudNextStep) -> Bool {
        switch (next, other.next) {
        case (.complete, .complete): return true
        case (.act, .act):
            guard let mine = actions.first, let others = other.actions.first else { return false }
            if case .ask = mine, case .ask = others { return true }
            return isSameStep(mine, others)
        default: return false
        }
    }

    /// Both say so. Rules on this Mac can plan several keys at once.
    func agreed(with other: CloudNextStep) -> CloudNextStep {
        guard case .act(var decision) = other.next else { return self }
        guard decision.actions.count > actions.count || decision.element?.context != nil else {
            // A question of this Mac about two of a name can be answered by naming one.
            if case .ask? = actions.first { return other }
            return self
        }
        decision.p = p
        decision.continues = false
        return CloudNextStep(next: .act(decision), isLast: false, p: p)
    }

    /// Nobody confirmed this step, and the model itself was in two minds.
    mutating func askWhenUnsure() {
        if let p, p < 0.5 { self = confirmed() }
    }

    /// The person is asked first. Looking around changes nothing and needs no yes.
    func confirmed() -> CloudNextStep {
        guard case .act(var decision) = next else { return self }
        switch decision.actions.first {
        case .click?, .type?, .press?, .openURL?: decision.needsConfirmation = true
        default: return self
        }
        var step = self
        step.next = .act(decision)
        return step
    }

    /// The step in words, for the second look and the log.
    var summary: String {
        switch next {
        case .complete: return "done: nothing is left to do"
        case .blocked(let reason): return "cannot: \(reason)"
        case .act: return actions.map(\.description).joined(separator: ", then ")
        }
    }

    /// The first step of a request, as the cascade would return it.
    func decision(for goal: String) -> Decision {
        switch next {
        case .act(let decision): return decision
        case .complete: return Decision(task: goal, stage: .model, p: p, actions: [.answer(text: "That is already done.")])
        case .blocked(let reason): return Decision(task: goal, stage: .model, p: p, actions: [.decline(reason: reason)])
        }
    }
}

extension PlannedAction {
    /// What tells the clicked control from others of its name.
    var beside: String? {
        if case .click(let element, _, _) = self { return element.context }
        return nil
    }
}

/// What this Mac would do, once it is known.
final class LocalOpinion: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: LiveNextStep?
    private var ready = false

    var isReady: Bool { lock.withLock { ready } }
    var value: LiveNextStep? { lock.withLock { stored } }
    func set(_ step: LiveNextStep?) { lock.withLock { (stored, ready) = (step, true) } }
}

/// How one step was planned online.
public struct CloudStepReport: Sendable {
    public enum Outcome: String, Sendable, CaseIterable {
        /// Both answers were the same.
        case agreed
        /// This Mac had no answer, or not in time.
        case alone
        /// They differed; the second look kept the online answer...
        case kept
        /// ...or took the one of this Mac...
        case switched
        /// ...or neither: the person is asked.
        case unsettled
        case failed
    }

    public var outcome = Outcome.failed
    /// Until the first online answer, and until the step was settled.
    public var firstMs: Double = 0
    public var totalMs: Double = 0
    public var calls = 0
    public var online = ""
    public var local: String?
    public var settled: String?
    public var p: Double?

    public var line: String {
        "\(outcome.rawValue) \(Int(firstMs))/\(Int(totalMs)) ms, \(calls) call\(calls == 1 ? "" : "s")"
            + (p.map { String(format: " p=%.2f", $0) } ?? "") + ": \(online)"
            + (local.map { " | this Mac: \($0)" } ?? "") + (settled.map { " | then: \($0)" } ?? "")
    }
}
