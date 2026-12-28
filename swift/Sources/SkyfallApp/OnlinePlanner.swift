import AppKit
import Security
import SkyfallCore
import SkyfallL10n
import SwiftUI

// ---------------------------------------------------------------------------
// Settings of the online planner: off until the person turns it on and gives
// a key. The key is kept in the login keychain, nowhere else.
// ---------------------------------------------------------------------------

struct OnlinePlannerSettings: Equatable, Sendable {
    static let enabledKey = "skyfall.onlinePlanner"
    static let modelKey = "skyfall.onlinePlannerModel"

    var enabled = false
    var model = CloudSettings.defaultModel

    static func load(from defaults: UserDefaults = .standard) -> OnlinePlannerSettings {
        OnlinePlannerSettings(
            enabled: defaults.bool(forKey: enabledKey),
            model: defaults.string(forKey: modelKey) ?? CloudSettings.defaultModel
        )
    }

    func save(to defaults: UserDefaults = .standard) {
        defaults.set(enabled, forKey: Self.enabledKey)
        if model == CloudSettings.defaultModel {
            defaults.removeObject(forKey: Self.modelKey)
        } else {
            defaults.set(model, forKey: Self.modelKey)
        }
    }

    /// The planner these settings ask for; nil keeps everything on this Mac.
    func planner(key: () -> String?) -> CloudPlanner? {
        guard enabled, let key = key(), !key.isEmpty else { return nil }
        return CloudPlanner(CloudSettings(apiKey: key, model: model))
    }
}

/// The OpenRouter key in the login keychain. Each bundle id has its own, so a
/// development build never asks for the key of the released app.
struct OnlinePlannerKey: Sendable {
    var service = (Bundle.main.bundleIdentifier ?? "skyfall") + ".openrouter"

    private var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
            kSecAttrAccount as String: "api-key",
        ]
    }

    /// Without reading it, so that macOS has nothing to ask.
    var exists: Bool { SecItemCopyMatching(query as CFDictionary, nil) == errSecSuccess }

    func read() -> String? {
        var result: CFTypeRef?
        let wanted = query.merging([kSecReturnData as String: true]) { $1 }
        guard SecItemCopyMatching(wanted as CFDictionary, &result) == errSecSuccess, let data = result as? Data
        else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// False when the keychain refused. An empty key removes it.
    @discardableResult
    func save(_ key: String) -> Bool {
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else {
            let status = SecItemDelete(query as CFDictionary)
            return status == errSecSuccess || status == errSecItemNotFound
        }
        let data = [kSecValueData as String: Data(key.utf8)]
        let status = SecItemUpdate(query as CFDictionary, data as CFDictionary)
        if status != errSecItemNotFound { return status == errSecSuccess }
        return SecItemAdd(query.merging(data) { $1 } as CFDictionary, nil) == errSecSuccess
    }

    /// `SkyfallApp --save-openrouter-key`: takes the key from stdin, never from
    /// the arguments, which every process can read.
    static func saveFromInput() -> Never {
        let saved = readLine().map { !$0.isEmpty && OnlinePlannerKey().save($0) } ?? false
        exit(saved ? 0 : 1)
    }
}

struct OnlinePlannerSection: View {
    @Environment(\.l10n) private var l10n
    @Binding var settings: OnlinePlannerSettings
    /// The key was saved or removed.
    let onKeyChange: () -> Void
    var key = OnlinePlannerKey()

    @State private var hasKey = false
    @State private var entry = ""
    @State private var model = ""
    @State private var result: (text: String, good: Bool)?
    @State private var checking = false

    var body: some View {
        Section {
            Toggle(isOn: $settings.enabled) {
                Text(l10n.string("online.use", table: .settings))
                Text(l10n.string("online.use.detail", table: .settings))
            }
            LabeledContent(l10n.string("online.key", table: .settings)) {
                if hasKey {
                    HStack {
                        Text(l10n.string("online.key.saved", table: .settings)).foregroundStyle(.secondary)
                        Button(l10n.string("online.check", table: .settings), action: check).disabled(checking)
                        Button(l10n.string("remove", table: .settings)) { store("") }
                    }
                } else {
                    HStack {
                        SecureField(l10n.string("online.key", table: .settings), text: $entry, prompt: Text(verbatim: "sk-or-…"))
                            .labelsHidden()
                            .onSubmit { store(entry) }
                        Button(l10n.string("online.key.save", table: .settings)) { store(entry) }
                            .disabled(entry.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
            }
            TextField(l10n.string("online.model", table: .settings), text: $model, prompt: Text(verbatim: CloudSettings.defaultModel))
                .onSubmit(applyModel)
            if let result {
                Label(result.text, systemImage: result.good ? "checkmark.circle" : "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(result.good ? AnyShapeStyle(.secondary) : AnyShapeStyle(.red))
            } else if settings.enabled, !hasKey {
                Label(l10n.string("online.key.missing", table: .settings), systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        } header: {
            Text(l10n.string("online.title", table: .settings))
        } footer: {
            Text(l10n.string("online.detail", table: .settings))
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onAppear {
            hasKey = key.exists
            model = settings.model
        }
        .onDisappear(perform: applyModel)
    }

    private func applyModel() {
        let wanted = model.trimmingCharacters(in: .whitespaces)
        model = wanted.isEmpty ? CloudSettings.defaultModel : wanted
        if model != settings.model { settings.model = model }
    }

    private func store(_ value: String) {
        guard key.save(value) else {
            result = (l10n.string("online.key.failed", table: .settings), false)
            return
        }
        entry = ""
        result = nil
        hasKey = key.exists
        onKeyChange()
        if hasKey { check() }
    }

    private func check() {
        checking = true
        Task {
            defer { checking = false }
            guard let stored = key.read() else {
                result = (l10n.string("online.key.failed", table: .settings), false)
                return
            }
            do {
                try await CloudPlanner(CloudSettings(apiKey: stored, timeout: 10)).checkKey()
                result = (l10n.string("online.key.good", table: .settings), true)
            } catch {
                let reason = (error as? CloudError)?.reason ?? CloudError.unreachable("").reason
                result = (SessionDisplay(l10n).reason(reason), false)
            }
        }
    }
}
