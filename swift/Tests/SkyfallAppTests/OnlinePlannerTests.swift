import Foundation
import Testing
import SkyfallCore
@testable import SkyfallApp

@Suite struct OnlinePlannerTests {
    @Test("Off until turned on, and nothing goes out without a key")
    func offByDefault() throws {
        let suite = NSTemporaryDirectory() + "skyfall.online.tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var settings = OnlinePlannerSettings.load(from: defaults)
        #expect(!settings.enabled)
        #expect(settings.planner { Issue.record("read the key while off"); return "k" } == nil)
        settings.enabled = true
        #expect(settings.planner { nil } == nil)
        #expect(settings.planner { "" } == nil)
        settings.model = "some/model"
        settings.save(to: defaults)
        #expect(OnlinePlannerSettings.load(from: defaults) == settings)
        #expect(settings.planner { "k" }?.settings.model == "some/model")
        // The key is nowhere in the preferences.
        #expect(defaults.dictionaryRepresentation().keys.filter { $0.hasPrefix("skyfall.") }.sorted()
            == [OnlinePlannerSettings.enabledKey, OnlinePlannerSettings.modelKey])
    }
}
