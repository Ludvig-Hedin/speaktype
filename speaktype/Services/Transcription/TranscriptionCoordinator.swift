import Foundation

/// Single entry point every transcription call site goes through (mirrors `TranscriptionFinalizer`).
/// Resolves the provider chain for the current mode + machine state and executes it with fallback,
/// so the UI never calls `WhisperService.transcribe` directly.
enum TranscriptionCoordinator {

    enum CoordinatorError: LocalizedError {
        case noProviderAvailable
        var errorDescription: String? {
            "No transcription engine is available. Download a model or add a cloud API key in Settings."
        }
    }

    static func transcribe(
        audioFile: URL, language: String, allowRemote: Bool = true
    ) async throws -> TranscriptionOutcome {
        let chain = resolveChain().filter { allowRemote || !$0.isRemote }
        guard !chain.isEmpty else { throw CoordinatorError.noProviderAvailable }

        var lastError: Error?
        var retryableCloudError: RemoteTranscriptionClient.ClientError?
        var humCloudFailure: HumAccount.CloudResult?
        // Results count only for the account that was signed in when this dictation started.
        let session = HumCloudAccess.state.session
        for kind in chain {
            guard let provider = makeProvider(kind) else { continue }
            do {
                let outcome = try await provider.transcribeDetailed(audioFile: audioFile, language: language)
                if kind == .humCloud {
                    HumAccount.reportCloudResult(.success, session: session)
                } else if let humCloudFailure {
                    // Hum Cloud said no or was unreachable; the Mac's model saved the dictation.
                    HumAccount.reportCloudResult(humCloudFailure, session: session)
                }
                return outcome
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try Task.checkCancellation()
                print("Transcription via \(kind.rawValue) failed, trying fallback: \(error.localizedDescription)")
                if kind == .humCloud { humCloudFailure = humCloudResult(for: error) }
                if let cloud = error as? RemoteTranscriptionClient.ClientError, cloud.allowsBackgroundRetry {
                    retryableCloudError = cloud
                }
                lastError = error
                continue
            }
        }
        // Refusals (hours used, trial over) matter even when no local model could take over.
        if case .refused? = humCloudFailure { HumAccount.reportCloudResult(humCloudFailure!, session: session) }
        if let retryableCloudError { throw retryableCloudError }
        throw lastError ?? CoordinatorError.noProviderAvailable
    }

    static func humCloudResult(for error: Error) -> HumAccount.CloudResult? {
        guard let client = error as? RemoteTranscriptionClient.ClientError else { return nil }
        switch client {
        case .humCloud(let api):
            if api.isEntitlementRefusal || api == .invalidToken { return .refused(api) }
            switch api {
            case .upstream, .offline, .network: return .unreachable
            default: return nil  // busy or too large: this Mac's model takes it quietly
            }
        case .network: return .unreachable
        case .httpStatus(let code) where (500...599).contains(code): return .unreachable
        default: return nil
        }
    }

    /// Whether the next transcription will go to the cloud — drives the recorder privacy hint.
    static func willUseRemoteNextTranscript() -> (isRemote: Bool, providerLabel: String?) {
        guard let first = resolveChain().first else { return (false, nil) }
        return (first.isRemote, first.isRemote ? first.displayName : nil)
    }

    // MARK: - Internals

    private static func resolveChain() -> [TranscriptionProviderKind] {
        let mode = TranscriptionModeUserDefaults.mode
        let localVariant = UserDefaults.standard.string(forKey: SelectedModelPreference.storageKey) ?? ""
        let localAvailable = !localVariant.isEmpty
            && (ModelDownloadService.shared.downloadProgress[localVariant] ?? 0) >= 1.0

        let inputs = TranscriptionRouter.Inputs(
            mode: mode,
            localAvailable: localAvailable,
            remoteProvider: TranscriptionModeUserDefaults.selectedRemoteProvider?.providerKind,
            remoteConfigured: mode.canUseRemote && TranscriptionModeUserDefaults.isRemoteConfigured
                && TranscriptionModeUserDefaults.selectedRemoteModel != nil,
            networkAvailable: NetworkReachability.shared.isOnline,
            availableRAMGB: SystemMemory.availableMemoryGB(),
            localFootprintGB: localVariant.isEmpty ? 0 : ModelMemoryPolicy.estimatedFootprintGB(variant: localVariant),
            cpuLoadPerCore: SystemMemory.loadAveragePerCore(),
            remoteFallsBackToLocal: TranscriptionModeUserDefaults.selectedRemoteProvider == .humCloud
        )
        return TranscriptionRouter.resolveChain(inputs)
    }

    private static func makeProvider(_ kind: TranscriptionProviderKind) -> TranscriptionProvider? {
        switch kind {
        case .localWhisper:
            return WhisperService.shared
        case .openRouter, .openAI, .groq, .gemini, .humCloud:
            guard let provider = TranscriptionModeUserDefaults.selectedRemoteProvider,
                  provider.providerKind == kind,
                  let model = TranscriptionModeUserDefaults.selectedRemoteModel else {
                return nil
            }
            return RemoteTranscriptionClient(provider: provider, model: model)
        }
    }
}
