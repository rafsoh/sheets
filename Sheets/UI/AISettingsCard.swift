import SwiftUI

/// Settings card for choosing who answers the blank-sheet prompt, and for adding your own API key for a cloud provider.
struct AISettingsCard: View {
    @Environment(\.openURL) private var openURL
    @AppStorage(AIEngine.storageKey) private var engine: AIEngine = .onDevice
    @State private var pendingEngine: AIEngine?
    @State private var savedKey: String?
    @State private var keyDraft = ""
    @State private var modelDraft = ""
    @State private var test: TestState = .idle

    private enum TestState: Equatable {
        case idle, running, passed
        case failed(String)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            GroupedCard {
                engineRow
                if engine.isCloud {
                    RowDivider()
                    keyRow
                    RowDivider()
                    modelRow
                    RowDivider()
                    testRow
                    if let url = engine.keysURL {
                        RowDivider()
                        Button {
                            openURL(url)
                        } label: {
                            RowLabel(icon: "person.badge.key", title: "Get a \(engine.title) key", accessory: "arrow.up.right")
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            Text(footer)
                .font(.allo(13))
                .foregroundStyle(Color.ink3)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 16)
        }
        .onAppear(perform: load)
        .onChange(of: engine) { load() }
        .onChange(of: modelDraft) { _, next in saveModel(next) }
        .alert(
            "Send prompts to \(pendingEngine?.title ?? "")?",
            isPresented: Binding(get: { pendingEngine != nil }, set: { if !$0 { pendingEngine = nil } }),
            presenting: pendingEngine
        ) { choice in
            Button("Cancel", role: .cancel) {}
            Button("Continue") {
                UserDefaults.standard.set(true, forKey: choice.consentStorageKey)
                engine = choice
            }
        } message: { choice in
            Text("When you describe a sheet, your prompt goes from this device to \(choice.title) with your own API key, under \(choice.title)’s privacy policy. Your existing sheets are never sent.")
        }
    }

    // MARK: - Rows

    private var engineRow: some View {
        HStack(spacing: 12) {
            RowIcon(name: "sparkles")
            Text("AI")
                .font(.allo(16, .semibold))
                .foregroundStyle(Color.ink)
            Spacer(minLength: 8)
            Menu {
                Picker("AI", selection: Binding(get: { engine }, set: choose)) {
                    ForEach(AIEngine.allCases) { Text($0.title).tag($0) }
                }
            } label: {
                HStack(spacing: 4) {
                    Text(engine.title)
                    Image(systemName: "chevron.up.chevron.down").font(.system(size: 11, weight: .semibold))
                }
                .font(.allo(15, .medium))
                .foregroundStyle(Color.ink2)
            }
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 56)
    }

    private var keyRow: some View {
        HStack(spacing: 12) {
            RowIcon(name: "key")
            if let savedKey {
                Text("Key ••••\(String(savedKey.suffix(4)))")
                    .font(.allo(16, .semibold))
                    .foregroundStyle(Color.ink)
                Spacer(minLength: 8)
                Button("Remove", role: .destructive) {
                    APIKeyStore.removeKey(for: engine)
                    self.savedKey = nil
                    test = .idle
                }
                .font(.allo(15, .medium))
                .foregroundStyle(Color.red)
            } else {
                SecureField(engine.keyPlaceholder, text: $keyDraft)
                    .font(.allo(16))
                    .foregroundStyle(Color.ink)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.done)
                    .onSubmit(saveKey)
                if !keyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Button("Save", action: saveKey)
                        .font(.allo(15, .semibold))
                        .foregroundStyle(Color.accentBlue)
                }
            }
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 56)
    }

    private var modelRow: some View {
        HStack(spacing: 12) {
            RowIcon(name: "cpu")
            Text("Model")
                .font(.allo(16, .semibold))
                .foregroundStyle(Color.ink)
            Spacer(minLength: 8)
            TextField(engine.defaultModel, text: $modelDraft)
                .font(.allo(15))
                .foregroundStyle(Color.ink2)
                .multilineTextAlignment(.trailing)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.done)
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 56)
    }

    private var testRow: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: runTest) {
                HStack(spacing: 12) {
                    RowIcon(name: "checkmark.seal")
                    Text("Test key")
                        .font(.allo(16, .semibold))
                        .foregroundStyle(savedKey == nil ? Color.ink3 : Color.ink)
                    Spacer(minLength: 8)
                    switch test {
                    case .idle:
                        EmptyView()
                    case .running:
                        ProgressView()
                    case .passed:
                        Label("Works", systemImage: "checkmark.circle.fill")
                            .font(.allo(15, .medium))
                            .foregroundStyle(Color.green)
                    case .failed:
                        Label("Failed", systemImage: "xmark.circle.fill")
                            .font(.allo(15, .medium))
                            .foregroundStyle(Color.red)
                    }
                }
                .padding(.horizontal, 16)
                .frame(minHeight: 56)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .disabled(savedKey == nil || test == .running)

            if case .failed(let message) = test {
                Text(message)
                    .font(.allo(13.5))
                    .foregroundStyle(Color.ink2)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 60)
                    .padding(.trailing, 16)
                    .padding(.bottom, 12)
            }
        }
    }

    private var footer: String {
        if engine.isCloud {
            return "Prompts go straight from this device to \(engine.title) with your key and are billed to your account. Sheets never sees your key or prompts. The key stays in this device’s Keychain and isn’t synced. Tip: give the key a spending limit."
        }
        if SheetGenerator.isOnDeviceAvailable {
            return "Sheets uses Apple Intelligence on this device. Your prompts never leave it."
        }
        return "Apple Intelligence isn’t available on this device. Pick a provider and add your own API key to describe sheets with AI."
    }

    // MARK: - Actions

    private func choose(_ next: AIEngine) {
        guard next != engine else { return }
        if next.isCloud, !UserDefaults.standard.bool(forKey: next.consentStorageKey) {
            pendingEngine = next
        } else {
            engine = next
        }
    }

    private func load() {
        savedKey = APIKeyStore.key(for: engine)
        keyDraft = ""
        modelDraft = engine.isCloud ? (UserDefaults.standard.string(forKey: engine.modelStorageKey) ?? "") : ""
        test = .idle
    }

    private func saveKey() {
        let key = keyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, APIKeyStore.setKey(key, for: engine) else { return }
        savedKey = key
        keyDraft = ""
        runTest()
    }

    private func saveModel(_ raw: String) {
        guard engine.isCloud else { return }
        let model = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let stored = UserDefaults.standard.string(forKey: engine.modelStorageKey) ?? ""
        guard model != stored else { return }
        if model.isEmpty {
            UserDefaults.standard.removeObject(forKey: engine.modelStorageKey)
        } else {
            UserDefaults.standard.set(model, forKey: engine.modelStorageKey)
        }
        test = .idle
    }

    private func runTest() {
        guard let key = savedKey else { return }
        let tested = engine
        test = .running
        Task {
            let outcome: TestState
            do {
                try await CloudSheetGenerator.test(engine: tested, apiKey: key)
                outcome = .passed
            } catch {
                outcome = .failed(error.localizedDescription)
            }
            if engine == tested { test = outcome }
        }
    }
}
