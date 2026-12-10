import Foundation

/// Where the blank-sheet prompt is answered: Apple Intelligence on the device, or a cloud provider using the person's own API key.
enum AIEngine: String, CaseIterable, Identifiable, Sendable {
    case onDevice, anthropic, openAI, gemini

    static let storageKey = "aiEngine"

    static var current: AIEngine {
        UserDefaults.standard.string(forKey: storageKey).flatMap(AIEngine.init(rawValue:)) ?? .onDevice
    }

    var id: String { rawValue }

    var isCloud: Bool { self != .onDevice }

    var title: String {
        switch self {
        case .onDevice: "On-device"
        case .anthropic: "Anthropic"
        case .openAI: "OpenAI"
        case .gemini: "Gemini"
        }
    }

    /// A fast, inexpensive model that handles short structured tables well. People can override it in Settings.
    var defaultModel: String {
        switch self {
        case .onDevice: ""
        case .anthropic: "claude-haiku-5-5"
        case .openAI: "gpt-6-luna"
        case .gemini: "gemini-3.5-flash-lite"
        }
    }

    /// The model to call: the person's override if they set one, otherwise the default.
    var model: String {
        let custom = UserDefaults.standard.string(forKey: modelStorageKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return custom.isEmpty ? defaultModel : custom
    }

    var usesDefaultModel: Bool { model == defaultModel }

    var modelStorageKey: String { "aiModel.\(rawValue)" }

    /// Set once the person has agreed that prompts go to this provider.
    var consentStorageKey: String { "aiConsent.\(rawValue)" }

    var keyPlaceholder: String {
        switch self {
        case .onDevice: ""
        case .anthropic: "Paste key (sk-ant-…)"
        case .openAI: "Paste key (sk-…)"
        case .gemini: "Paste key (AIza…)"
        }
    }

    var keysURL: URL? {
        switch self {
        case .onDevice: nil
        case .anthropic: URL(string: "https://console.anthropic.com/settings/keys")
        case .openAI: URL(string: "https://platform.openai.com/api-keys")
        case .gemini: URL(string: "https://aistudio.google.com/apikey")
        }
    }
}
