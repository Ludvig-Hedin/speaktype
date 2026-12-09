import AppKit
import Combine
import SwiftUI

/// Everything AI in one place: which engine turns speech into text, which model polishes it,
/// and the API keys that unlock cloud models. A key is added once and used everywhere.
struct AIModelsView: View {
    @StateObject private var downloadService = ModelDownloadService.shared
    @StateObject private var keys = ProviderKeyState()
    /// Dev snapshots pass a preview account.
    @ObservedObject var account: HumAccount = .shared

    var body: some View {
        PageScaffold(
            title: "AI Models",
            subtitle: "How Hum hears you, and how it cleans up your words.",
            spacing: 32
        ) {
            PipelineSummary(keys: keys, account: account)
            APIKeysSection()
            SpeechToTextSection(keys: keys, account: account)
            WritingPolishSection(keys: keys, account: account)
        }
        .onAppear {
            keys.refresh()
            Task { await downloadService.refreshDownloadedModels() }
        }
        .onReceive(NotificationCenter.default.publisher(for: RemoteAPIKeyStore.didChangeNotification)) { _ in
            keys.refresh()
        }
    }
}

// MARK: - Key state (read off the main thread)

/// Which companies have a key. Keychain reads can block, so they run in the background and
/// the page redraws when the answer arrives.
@MainActor
final class ProviderKeyState: ObservableObject {
    @Published private(set) var connected: Set<AIProvider> = []

    init() {
        #if DEBUG
        if DebugSnapshotRenderer.isActive { connected = Set(AIProvider.allCases.filter { $0.hasKey }) }
        #endif
    }

    func has(_ provider: AIProvider) -> Bool { connected.contains(provider) }

    func refresh() {
        #if DEBUG
        if DebugSnapshotRenderer.isActive {
            connected = Set(AIProvider.allCases.filter { $0.hasKey })
            return
        }
        #endif
        Task {
            let found = await Task.detached(priority: .userInitiated) {
                Set(AIProvider.allCases.filter { $0.hasKey })
            }.value
            if found != connected { connected = found }
        }
    }
}

// MARK: - Section header

private struct AISectionHeader<Trailing: View>: View {
    let title: String
    let subtitle: String
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(alignment: .bottom, spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                MonoLabel(title, color: .textSecondary)
                Text(subtitle)
                    .font(Typography.caption)
                    .foregroundStyle(Color.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            trailing()
        }
    }
}

extension AISectionHeader where Trailing == EmptyView {
    init(title: String, subtitle: String) {
        self.title = title
        self.subtitle = subtitle
        self.trailing = { EmptyView() }
    }
}

// MARK: - Pipeline summary

/// The three steps of a dictation with what runs each one right now:
/// your voice → speech to text → polish → typed where your cursor is.
private struct PipelineSummary: View {
    @ObservedObject var keys: ProviderKeyState
    @ObservedObject var account: HumAccount

    @AppStorage(TranscriptionModeUserDefaults.modeKey) private var modeRaw = TranscriptionMode.localOnly.rawValue
    @AppStorage(TranscriptionModeUserDefaults.remoteProviderKey) private var providerRaw = ""
    @AppStorage(TranscriptionModeUserDefaults.remoteModelKey) private var remoteModelId = ""
    @AppStorage(SelectedModelPreference.storageKey) private var localVariant = ""
    @AppStorage(WritingPolishUserDefaults.enabledKey) private var polishEnabled = true
    @AppStorage(WritingPolishUserDefaults.cleanupProviderKey) private var cleanupProviderRaw =
        WritingPolishUserDefaults.defaultCleanupProvider
    @AppStorage(WritingPolishUserDefaults.cleanupModelKey) private var cleanupModelID =
        WritingPolishUserDefaults.defaultCleanupModel
    @AppStorage(WritingPolishUserDefaults.ollamaModelKey) private var ollamaModel =
        WritingPolishUserDefaults.defaultOllamaModel

    private var mode: TranscriptionMode { TranscriptionMode(rawValue: modeRaw) ?? .localOnly }

    private var remoteModel: RemoteTranscriptionModel? {
        guard let provider = RemoteProvider(rawValue: providerRaw) else { return nil }
        if let m = RemoteTranscriptionModel.model(id: remoteModelId), m.provider == provider { return m }
        return RemoteTranscriptionModel.defaultModel(for: provider)
    }

    @ObservedObject private var downloads = ModelDownloadService.shared

    private var localDownloaded: Bool { (downloads.downloadProgress[localVariant] ?? 0) >= 1 }

    private var localName: String {
        AIModel.availableModels.first { $0.variant == localVariant }?.name ?? "No model yet"
    }

    var body: some View {
        HStack(spacing: 0) {
            stop(icon: .symbol("mic"), title: "You speak", subtitle: "Hold your hotkey")
            arrow
            speechStop
            arrow
            polishStop
            arrow
            stop(icon: .symbol("text.cursor"), title: "Text appears", subtitle: "Where your cursor is")
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 16)
        .themedCard(padding: 0)
    }

    @ViewBuilder private var speechStop: some View {
        switch mode {
        case .localOnly:
            if localDownloaded {
                stop(icon: .symbol("laptopcomputer"), title: localName, subtitle: "On this Mac")
            } else {
                stop(icon: .symbol("laptopcomputer"), title: "On this Mac", subtitle: "Download a model below", warning: true)
            }
        case .remoteOnly, .auto:
            if let model = remoteModel, model.provider == .humCloud {
                let ready = account.canUseCloud
                stop(
                    icon: .asset(model.logoAsset),
                    title: model.name,
                    subtitle: !account.isSignedIn ? "Sign in to Hum"
                        : !ready ? "Using this Mac for now"
                        : (mode == .auto ? "Cloud or this Mac" : "No key needed"),
                    warning: !ready
                )
            } else if let model = remoteModel, let company = model.provider.aiProvider {
                let ready = keys.has(company)
                stop(
                    icon: .asset(model.logoAsset),
                    title: model.name,
                    subtitle: !ready ? "Add your \(company.shortName) key"
                        : (mode == .auto ? "Cloud or this Mac" : "via \(company.shortName)"),
                    warning: !ready
                )
            } else {
                stop(icon: .symbol("cloud"), title: "Speech to text", subtitle: "Choose a model below", warning: true)
            }
        }
    }

    @ViewBuilder private var polishStop: some View {
        if !polishEnabled {
            stop(icon: .symbol("text.badge.xmark"), title: "No polish", subtitle: "Raw transcript")
        } else if cleanupProviderRaw == CleanupProvider.ollama.rawValue {
            stop(icon: .asset("LogoOllama"), title: ollamaModel, subtitle: "Polish on this Mac")
        } else if cleanupProviderRaw == CleanupProvider.humCloud.rawValue {
            let ready = account.canUseCloud
            stop(
                icon: .asset("AppLogo"), title: "Hum Cloud",
                subtitle: !account.isSignedIn ? "Sign in to Hum" : (ready ? "No key needed" : "Raw text for now"),
                warning: !ready)
        } else if let model = CleanupModel.model(id: cleanupModelID), let company = model.provider.aiProvider {
            let ready = keys.has(company)
            stop(
                icon: .asset(model.logoAsset),
                title: model.label,
                subtitle: ready ? "Polish via \(company.shortName)" : "Add your \(company.shortName) key",
                warning: !ready
            )
        } else {
            stop(icon: .symbol("sparkles"), title: "Polish", subtitle: "Choose a model below")
        }
    }

    private var arrow: some View {
        Image(systemName: "chevron.right")
            .font(.app(size: 10, weight: .semibold))
            .foregroundStyle(Color.textMuted.opacity(0.6))
            .padding(.horizontal, 6)
    }

    private enum StopIcon {
        case symbol(String)
        case asset(String)
    }

    private func stop(icon: StopIcon, title: String, subtitle: String, warning: Bool = false) -> some View {
        HStack(spacing: 9) {
            Group {
                switch icon {
                case .symbol(let name):
                    Image(systemName: name)
                        .font(.app(size: 14, weight: .regular))
                        .foregroundStyle(Color.textSecondary)
                case .asset(let name):
                    ProviderLogo(asset: name, size: 18)
                }
            }
            .frame(width: 20, height: 20)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(Typography.labelMedium)
                    .foregroundStyle(Color.textPrimary)
                    .lineLimit(1)
                HStack(spacing: 3) {
                    if warning {
                        Image(systemName: "exclamationmark.circle.fill")
                            .font(.app(size: 9))
                            .foregroundStyle(Color.accentWarning)
                    }
                    Text(subtitle)
                        .font(Typography.captionSmall)
                        .foregroundStyle(warning ? Color.textSecondary : Color.textMuted)
                        .lineLimit(1)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Speech to text

private struct SpeechToTextSection: View {
    @ObservedObject var keys: ProviderKeyState
    @ObservedObject var account: HumAccount
    @State private var showUpgrade = false

    @AppStorage(TranscriptionModeUserDefaults.modeKey) private var modeRaw = TranscriptionMode.localOnly.rawValue
    @AppStorage(TranscriptionModeUserDefaults.remoteProviderKey) private var providerRaw = ""
    @AppStorage(TranscriptionModeUserDefaults.remoteModelKey) private var modelId = ""
    @AppStorage(TranscriptionModeUserDefaults.consentKey) private var consent = false
    @AppStorage(DictationHints.dictionaryKey) private var dictionary = ""
    @AppStorage(wrappedValue: SelectedModelPreference.recommendedVariant(), SelectedModelPreference.storageKey)
    private var selectedLocal: String

    @State private var localModels = AIModel.availableModels
    @State private var addingKeyFor: AIProvider?
    @State private var pendingModel: RemoteTranscriptionModel?
    @State private var expandedGroups: Set<AIProvider> = []

    private var mode: TranscriptionMode { TranscriptionMode(rawValue: modeRaw) ?? .localOnly }
    private var provider: RemoteProvider? { RemoteProvider(rawValue: providerRaw) }

    private var selectedCloudModel: RemoteTranscriptionModel? {
        guard let provider else { return nil }
        if let m = RemoteTranscriptionModel.model(id: modelId), m.provider == provider { return m }
        return RemoteTranscriptionModel.defaultModel(for: provider)
    }

    private static let cloudOrder: [RemoteProvider] = [.humCloud, .openAI, .gemini, .openRouter, .groq]

    /// Hum Cloud only shows in builds that have a real backend.
    private static var visibleCloudOrder: [RemoteProvider] {
        HumBackend.isAvailable ? cloudOrder : cloudOrder.filter { $0 != .humCloud }
    }

    private var shortExplanation: String {
        switch mode {
        case .localOnly: return "Audio never leaves your Mac."
        case .auto: return "Uses this Mac, and the cloud when your Mac is busy."
        case .remoteOnly:
            return provider == .humCloud
                ? "Sent to Hum Cloud. Needs internet."
                : "Sent to the cloud model you pick. Needs its key and internet."
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            AISectionHeader(title: "Speech to text", subtitle: shortExplanation) {
                AppSegmentedControl(
                    options: [
                        (TranscriptionMode.localOnly, "On this Mac"),
                        (TranscriptionMode.auto, "Automatic"),
                        (TranscriptionMode.remoteOnly, "Cloud"),
                    ],
                    selection: Binding(get: { mode }, set: { modeRaw = $0.rawValue })
                )
                .fixedSize()
            }

            if mode.canUseRemote {
                cloudList
                cloudExtras
            }
            if mode != .remoteOnly {
                localList
            }
        }
        .onChange(of: mode) { _, mode in
            ModelStorage.startMigrationIfNeeded(for: mode)
        }
        .sheet(isPresented: $showUpgrade) {
            UpgradeSheet(account: account) { activated in
                showUpgrade = false
                if activated { selectHumCloud() }
            }
        }
    }

    /// A free user gets the upgrade sheet each time; closing it keeps the previous choice.
    private func pickHumCloud() {
        if account.needsUpgradeForCloud {
            showUpgrade = true
        } else {
            selectHumCloud()
        }
    }

    private func selectHumCloud() {
        HumCloudSelection.select { keys.has($0) }
        HumCloudSelection.ensureLocalFallback()
    }

    // MARK: Cloud

    private var cloudList: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Self.visibleCloudOrder) { remote in
                if remote != Self.visibleCloudOrder.first { RowDivider() }
                if let company = remote.aiProvider {
                    providerGroup(remote, company: company)
                } else {
                    HumCloudChoiceRow(isSelected: provider == .humCloud, action: pickHumCloud)
                        .padding(.vertical, 2)
                }
            }
        }
        .padding(.bottom, 6)
        .themedCard(padding: 0)
    }

    @ViewBuilder
    private func providerGroup(_ remote: RemoteProvider, company: AIProvider) -> some View {
                let hasKey = keys.has(company)
                let models = RemoteTranscriptionModel.models(for: remote)
                let open = hasKey || expandedGroups.contains(company) || addingKeyFor == company
                    || models.contains(where: { $0 == selectedCloudModel })
                ProviderGroupHeader(
                    provider: company, hasKey: hasKey, modelCount: models.count, isExpanded: open,
                    onToggle: { toggle(company) }
                ) {
                    withAnimation(.easeOut(duration: 0.2)) { addingKeyFor = company }
                }
                if addingKeyFor == company {
                    APIKeyEntry(
                        provider: company,
                        onSaved: {
                            if let pendingModel, pendingModel.provider.aiProvider == company { select(pendingModel) }
                            withAnimation(.easeOut(duration: 0.2)) { addingKeyFor = nil; pendingModel = nil }
                            keys.refresh()
                        },
                        onCancel: { withAnimation(.easeOut(duration: 0.18)) { addingKeyFor = nil; pendingModel = nil } }
                    )
                    .padding(.horizontal, 16)
                    .padding(.bottom, 10)
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }
                if open { ForEach(models) { model in
                    ModelChoiceRow(
                        logo: model.logoAsset,
                        name: model.name,
                        note: !hasKey && selectedCloudModel == model
                            ? "Chosen, but needs your \(company.shortName) key to work" : model.note,
                        rating: model.rating,
                        cost: CostFormat.perHour(model.pricePerMinuteUSD),
                        isSelected: selectedCloudModel == model,
                        isAvailable: hasKey,
                        badge: model.id == "openai/gpt-transcribe" ? "Recommended" : nil
                    ) {
                        if hasKey {
                            select(model)
                        } else {
                            pendingModel = model
                            withAnimation(.easeOut(duration: 0.2)) { addingKeyFor = company }
                        }
                    }
                } }
    }

    private func toggle(_ company: AIProvider) {
        withAnimation(.easeOut(duration: 0.2)) {
            if expandedGroups.contains(company) { expandedGroups.remove(company) } else { expandedGroups.insert(company) }
        }
    }

    private func select(_ model: RemoteTranscriptionModel) {
        providerRaw = model.provider.rawValue
        modelId = model.id
    }

    @ViewBuilder private var cloudExtras: some View {
        let isHumCloud = selectedCloudModel?.provider == .humCloud
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Send my audio to \(selectedCloudModel?.provider.displayName ?? "the cloud") to transcribe it")
                        .font(Typography.bodyMedium)
                        .foregroundStyle(Color.textPrimary)
                    Text(isHumCloud ? SpeechToTextConsent.humCloud
                         : "Audio only leaves your Mac when this is on. Keys stay in your Keychain.")
                        .font(Typography.caption)
                        .foregroundStyle(Color.textMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Toggle("Send audio to the cloud", isOn: $consent)
                    .labelsHidden()
                    .toggleStyle(.appSwitch)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

        }
        .themedCard(padding: 0)

        if selectedCloudModel?.supportsDictationHints == true || selectedCloudModel?.provider == .gemini || isHumCloud {
            dictionaryField
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .themedCard(padding: 0)
        }
    }

    private var dictionaryField: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Personal dictionary")
                    .font(Typography.bodyMedium)
                    .foregroundStyle(Color.textPrimary)
                Text("Names and words it should spell your way, one per line.")
                    .font(Typography.caption)
                    .foregroundStyle(Color.textMuted)
            }
            TextEditor(text: $dictionary)
                .help("Up to \(DictationHints.maximumTerms) names or terms.")
                .font(Typography.bodySmall)
                .foregroundStyle(Color.textPrimary)
                .scrollContentBackground(.hidden)
                .padding(.horizontal, 5)
                .padding(.vertical, 6)
                .frame(height: 84)
                .background(
                    RoundedRectangle(cornerRadius: Constants.UI.radiusControl, style: .continuous)
                        .fill(Color.bgCard)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: Constants.UI.radiusControl, style: .continuous)
                        .strokeBorder(Color.border, lineWidth: 0.5)
                        .allowsHitTesting(false)
                }
                .overlay(alignment: .topLeading) {
                    if dictionary.isEmpty {
                        Text("Hum\nOpenRouter\nKubernetes")
                            .font(Typography.bodySmall)
                            .foregroundStyle(Color.textMuted.opacity(0.7))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .allowsHitTesting(false)
                    }
                }
                .accessibilityLabel("Personal dictionary")
                .accessibilityIdentifier("dictationDictionary")
        }
    }

    // MARK: Local

    private var localList: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "laptopcomputer")
                    .font(.app(size: 12))
                    .foregroundStyle(Color.textSecondary)
                Text("On this Mac")
                    .font(Typography.labelSmall)
                    .foregroundStyle(Color.textSecondary)
                Text("Free and private. Recommended for your \(WhisperService.deviceRAMGB) GB Mac: \(AIModel.recommendedModel(forDeviceRAMGB: WhisperService.deviceRAMGB).name)")
                    .font(Typography.caption)
                    .foregroundStyle(Color.textMuted)
                    .lineLimit(1)
            }
            .padding(.leading, 2)

            VStack(spacing: 0) {
                ForEach(Array($localModels.enumerated()), id: \.element.id) { index, $model in
                    if index > 0 { RowDivider().padding(.horizontal, 16) }
                    ModelRow(model: $model, selectedModel: $selectedLocal)
                }
            }
            .themedCard(padding: 0)
        }
    }
}

// MARK: - Writing polish

private struct WritingPolishSection: View {
    @ObservedObject var keys: ProviderKeyState
    @ObservedObject var account: HumAccount
    @State private var showUpgrade = false

    @AppStorage(WritingPolishUserDefaults.enabledKey) private var enabled = true
    @AppStorage(WritingPolishUserDefaults.presetKey) private var presetRaw = WritingPolishPreset.clean.rawValue
    @AppStorage(WritingPolishUserDefaults.removeFillersKey) private var removeFillers = true
    @AppStorage(WritingPolishUserDefaults.cleanupProviderKey) private var providerRaw =
        WritingPolishUserDefaults.defaultCleanupProvider
    @AppStorage(WritingPolishUserDefaults.cleanupModelKey) private var modelID =
        WritingPolishUserDefaults.defaultCleanupModel
    @AppStorage(WritingPolishUserDefaults.ollamaBaseURLKey) private var ollamaBaseURL =
        WritingPolishUserDefaults.defaultOllamaBaseURL
    @AppStorage(WritingPolishUserDefaults.ollamaModelKey) private var ollamaModel =
        WritingPolishUserDefaults.defaultOllamaModel
    @AppStorage(WritingPolishUserDefaults.ollamaTemperatureKey) private var ollamaTemperature = 0.2

    @State private var addingKeyFor: AIProvider?
    @State private var pendingModel: CleanupModel?
    @State private var expandedGroups: Set<AIProvider> = []
    @State private var showOllamaAdvanced = false
    @State private var ollamaPingResult: String?
    @State private var isPingingOllama = false

    private var provider: CleanupProvider { CleanupProvider(rawValue: providerRaw) ?? .openRouter }
    private var preset: WritingPolishPreset { WritingPolishPreset(rawValue: presetRaw) ?? .clean }

    private static let order: [CleanupProvider] = [.openAI, .anthropic, .gemini, .openRouter]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            AISectionHeader(
                title: "Writing polish",
                subtitle: "Fixes punctuation, removes ums and keeps your words. If it's slow, you get the raw text."
            ) {
                Toggle("Polish", isOn: $enabled.animation(.easeOut(duration: 0.2)))
                    .labelsHidden()
                    .toggleStyle(.appSwitch)
                    .accessibilityLabel("Polish my words")
            }

            if enabled {
                styleCard
                modelList
                if provider == .ollama { ollamaDetails }
            }
        }
        .sheet(isPresented: $showUpgrade) {
            UpgradeSheet(account: account) { activated in
                showUpgrade = false
                if activated { providerRaw = CleanupProvider.humCloud.rawValue }
            }
        }
    }

    // MARK: Style

    private var styleCard: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Style")
                        .font(Typography.bodyMedium)
                        .foregroundStyle(Color.textPrimary)
                    Text(preset.menuDescription)
                        .font(Typography.caption)
                        .foregroundStyle(Color.textMuted)
                }
                Spacer()
                Menu {
                    ForEach(WritingPolishPreset.allCases) { option in
                        Button(option.displayName) { presetRaw = option.rawValue }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Text(preset.displayName)
                            .font(Typography.bodySmall)
                            .foregroundStyle(Color.textPrimary)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.app(size: 9))
                            .foregroundStyle(Color.textMuted)
                    }
                    .menuCapsule()
                }
                .appMenuStyle()
                .fixedSize()
                .clickActionPointerCursor()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 11)

            RowDivider()

            HStack {
                Text("Remove filler words")
                    .font(Typography.bodyMedium)
                    .foregroundStyle(Color.textPrimary)
                Spacer()
                Toggle("Remove filler words", isOn: $removeFillers)
                    .labelsHidden()
                    .toggleStyle(.appSwitch)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 11)
        }
        .themedCard(padding: 0)
    }

    // MARK: Models

    private func isSelected(_ model: CleanupModel) -> Bool {
        provider == model.provider && modelID == model.id
    }

    private var modelList: some View {
        VStack(alignment: .leading, spacing: 0) {
            if HumBackend.isAvailable {
                HumCloudChoiceRow(isSelected: provider == .humCloud, note: "No key needed. Included with Pro. Hum keeps nothing.") {
                    if account.needsUpgradeForCloud {
                        showUpgrade = true
                    } else {
                        providerRaw = CleanupProvider.humCloud.rawValue
                    }
                }
                .padding(.vertical, 2)
                RowDivider()
            }
            ForEach(Self.order) { cloud in
                if let company = cloud.aiProvider {
                    let hasKey = keys.has(company)
                    if cloud != Self.order.first { RowDivider() }
                    let models = CleanupModel.models(for: cloud)
                    let open = hasKey || expandedGroups.contains(company) || addingKeyFor == company
                        || models.contains(where: isSelected)
                    ProviderGroupHeader(
                        provider: company, hasKey: hasKey, modelCount: models.count, isExpanded: open,
                        onToggle: { toggle(company) }
                    ) {
                        withAnimation(.easeOut(duration: 0.2)) { addingKeyFor = company }
                    }
                    if addingKeyFor == company {
                        APIKeyEntry(
                            provider: company,
                            onSaved: {
                                if let pendingModel, pendingModel.provider == cloud { select(pendingModel) }
                                withAnimation(.easeOut(duration: 0.2)) { addingKeyFor = nil; pendingModel = nil }
                                keys.refresh()
                            },
                            onCancel: { withAnimation(.easeOut(duration: 0.18)) { addingKeyFor = nil; pendingModel = nil } }
                        )
                        .padding(.horizontal, 16)
                        .padding(.bottom, 10)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                    }
                    if open { ForEach(models) { model in
                        ModelChoiceRow(
                            logo: model.logoAsset,
                            name: model.label,
                            note: unavailableNote(model)
                                ?? (!hasKey && isSelected(model) ? "Chosen, but needs your \(company.shortName) key to work" : model.note),
                            rating: model.rating,
                            cost: CostFormat.perThousand(model.costPerThousand),
                            isSelected: isSelected(model),
                            isAvailable: hasKey && unavailableNote(model) == nil,
                            badge: model.id == CleanupModel.defaultModelID ? "Recommended" : nil
                        ) {
                            if hasKey {
                                select(model)
                            } else {
                                pendingModel = model
                                withAnimation(.easeOut(duration: 0.2)) { addingKeyFor = company }
                            }
                        }
                    } }
                }
            }

            RowDivider()
            HStack(spacing: 8) {
                Image(systemName: "laptopcomputer")
                    .font(.app(size: 11))
                    .foregroundStyle(Color.textSecondary)
                Text("On this Mac")
                    .font(Typography.labelSmall)
                    .foregroundStyle(Color.textSecondary)
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .padding(.bottom, 6)
            ModelChoiceRow(
                logo: "LogoOllama",
                name: "Ollama",
                note: "Free and private. Needs the Ollama app and about 2 GB of memory.",
                rating: ModelRating(quality: 2, speed: 3),
                cost: "Free",
                isSelected: provider == .ollama
            ) {
                providerRaw = CleanupProvider.ollama.rawValue
                Task { await runOllamaPing() }
            }
        }
        .padding(.bottom, 6)
        .themedCard(padding: 0)
    }

    private func unavailableNote(_ model: CleanupModel) -> String? {
        guard model.provider == .openRouter else { return nil }
        let resolved = ModelValidationService.resolvedCleanupIDs
        return !resolved.isEmpty && !resolved.contains(model.id) ? "Not available on OpenRouter right now" : nil
    }

    private func toggle(_ company: AIProvider) {
        withAnimation(.easeOut(duration: 0.2)) {
            if expandedGroups.contains(company) { expandedGroups.remove(company) } else { expandedGroups.insert(company) }
        }
    }

    private func select(_ model: CleanupModel) {
        providerRaw = model.provider.rawValue
        modelID = model.id
    }

    // MARK: Ollama

    private var ollamaDetails: some View {
        VStack(alignment: .leading, spacing: 14) {
            OllamaRecommendedModelsView(
                ollamaBaseURL: $ollamaBaseURL,
                selectedModelTag: $ollamaModel,
                layout: .settings
            )

            DisclosureGroup(isExpanded: $showOllamaAdvanced) {
                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Ollama address")
                            .font(Typography.bodyMedium)
                            .foregroundStyle(Color.textPrimary)
                        TextField("http://127.0.0.1:11434", text: $ollamaBaseURL)
                            .textFieldStyle(.app)
                    }
                    HStack(spacing: 12) {
                        Button {
                            Task { await runOllamaPing() }
                        } label: {
                            HStack(spacing: 6) {
                                if isPingingOllama {
                                    ProgressView().scaleEffect(0.6).frame(width: 12, height: 12)
                                }
                                Text(isPingingOllama ? "Checking…" : "Check Ollama")
                            }
                        }
                        .buttonStyle(.stSecondary)
                        .disabled(isPingingOllama)
                        if let ping = ollamaPingResult {
                            Text(ping)
                                .font(Typography.caption)
                                .foregroundStyle(ping.hasPrefix("Ollama is running") ? Color.accentSuccess : Color.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer()
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Custom model")
                            .font(Typography.bodyMedium)
                            .foregroundStyle(Color.textPrimary)
                        TextField(WritingPolishUserDefaults.defaultOllamaModel, text: $ollamaModel)
                            .textFieldStyle(.app)
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("Creativity")
                                .font(Typography.bodyMedium)
                                .foregroundStyle(Color.textPrimary)
                            Spacer()
                            Text(String(format: "%.2f", ollamaTemperature))
                                .font(Typography.caption.monospacedDigit())
                                .foregroundStyle(Color.textMuted)
                        }
                        Slider(value: $ollamaTemperature, in: 0...1, step: 0.05)
                            .help("Lower stays closer to your words.")
                    }
                }
                .padding(.top, 12)
            } label: {
                Text("Advanced")
                    .font(Typography.labelMedium)
                    .foregroundStyle(Color.textSecondary)
            }
            .tint(Color.textSecondary)
        }
        .padding(16)
        .themedCard(padding: 0)
    }

    private func runOllamaPing() async {
        isPingingOllama = true
        ollamaPingResult = nil
        do {
            try await OllamaPolishClient.ping(baseURLString: ollamaBaseURL)
            ollamaPingResult = "Ollama is running."
        } catch {
            ollamaPingResult = "Can't reach Ollama. Open the Ollama app and try again."
        }
        isPingingOllama = false
    }
}

// MARK: - API keys

private struct APIKeysSection: View {
    @State private var expanded: AIProvider?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            AISectionHeader(
                title: "API keys",
                subtitle: "Add a key once and Hum uses it for everything that company can do. Keys stay in your Mac's Keychain."
            )
            VStack(spacing: 0) {
                ForEach(AIProvider.displayOrder) { provider in
                    if provider != AIProvider.displayOrder.first { RowDivider().padding(.leading, 56) }
                    APIKeyRow(provider: provider, expanded: $expanded)
                }
            }
            .themedCard(padding: 0)
        }
    }
}
