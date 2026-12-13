import AVFoundation
import XCTest
@testable import speaktype

/// Live check of the Mac client against the Hum **dev** deployment. Skipped unless the
/// runner passes `HUM_LIVE_E2E_FILE`: a JSON file with a fresh `code` and `verifier` from the
/// account site (the code lives 60 seconds), plus the path of a short spoken clip.
/// Run it with `TEST_RUNNER_HUM_LIVE_E2E_FILE=<file> xcodebuild test-without-building
/// -only-testing:speaktypeTests/HumLiveE2ETests`. It uses only a test account on the dev
/// deployment and this build's own test Keychain item, never real user data.
@MainActor
final class HumLiveE2ETests: XCTestCase {
    private struct Input: Decodable { let code: String; let verifier: String; let audio: String }

    func testMacClientAgainstDevDeployment() async throws {
        guard let path = ProcessInfo.processInfo.environment["HUM_LIVE_E2E_FILE"] else {
            throw XCTSkip("Live Hum check runs only when HUM_LIVE_E2E_FILE is set.")
        }
        let input = try JSONDecoder().decode(Input.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
        continueAfterFailure = false
        // Hard stop: this test may only ever talk to the dev deployment with the test Keychain item.
        try XCTSkipUnless(AppStorageIsolation.isRunningTests && HumBackend.apiBase == HumBackend.developmentAPIBase)
        let api = HumAPI.live
        let store = HumDeviceTokenStore.live
        try XCTSkipIf(store.service == HumBackend.productionKeychainService)
        let saved = store.read()
        defer { if let saved { store.save(saved) } else { _ = store.delete() } }

        // Redeem the link code exactly as the app does after the browser callback.
        let macHash = String(repeating: "ab", count: 32)
        var credential = try await api.redeem(
            code: input.code, verifier: input.verifier, deviceName: "Live Test Mac", macHash: macHash)
        var revoked = false
        do {
            try await exerciseClient(api: api, store: store, audio: input.audio, credential: &credential, revoked: &revoked)
        } catch {
            if !revoked { try? await api.signOut(token: credential.token) }
            throw error
        }
    }

    private func exerciseClient(
        api: HumAPI, store: HumDeviceTokenStore, audio: String,
        credential: inout HumDeviceCredential, revoked: inout Bool
    ) async throws {
        let me = try await api.me(token: credential.token)
        if let rotated = me.rotatedToken { credential = rotated }
        XCTAssertFalse(me.profile.email.isEmpty)
        XCTAssertTrue(store.save(credential))
        // What HumAccount publishes after a sign-in, so the polish gate lets Hum Cloud through.
        let savedAccess = HumCloudAccess.state
        defer { HumCloudAccess.state = savedAccess }
        HumCloudAccess.state = .init(signedIn: true, planAllowsCloud: me.profile.canUseCloud, session: savedAccess.session + 1)

        // Dictate through Hum Cloud with the app's real transcription client.
        let client = RemoteTranscriptionClient(
            provider: .humCloud, model: try XCTUnwrap(RemoteTranscriptionModel.catalog.first { $0.id == RemoteTranscriptionModel.humCloudID }))
        let outcome = try await client.transcribeDetailed(
            audioFile: URL(fileURLWithPath: audio), language: "en")
        print("HUM_LIVE transcript:", outcome.text, "time:", outcome.transcriptionTime)
        let transcript = outcome.text
        XCTAssertTrue(transcript.localizedCaseInsensitiveContains("test"))

        // Polish through Hum Cloud with the app's real cleanup client.
        let polished = try await RemoteCleanupClient.cleanup(
            provider: .humCloud, modelID: CleanupModel.defaultModelID, transcript: transcript)
        print("HUM_LIVE polished:", polished)
        XCTAssertFalse(polished.isEmpty)

        // Usage reached the account.
        let after = try await api.me(token: credential.token)
        if let rotated = after.rotatedToken {
            credential = rotated
            XCTAssertTrue(store.save(rotated))
        }
        print("HUM_LIVE plan:", after.profile.plan, "used:", after.profile.usage.usedSeconds)

        // Sync round trip when the account has Pro.
        let token = credential.token
        if after.profile.syncEnabled {
            let now = Date()
            let sent = HumSyncDocument(
                settings: ["removeFillerWords": HumSyncSetting(value: .bool(true), updatedAt: now)],
                dictionary: ["Hum Cloud": HumSyncWord(deleted: false, updatedAt: now)])
            _ = try await api.putSync(token: token, changes: sent)
            let pulled = try await api.getSync(token: token)
            XCTAssertEqual(pulled.settings["removeFillerWords"]?.value, .bool(true))
            XCTAssertEqual(pulled.dictionary["Hum Cloud"]?.deleted, false)
        }

        // Sign out revokes the token.
        try await api.signOut(token: token)
        revoked = true
        do {
            _ = try await api.me(token: token)
            XCTFail("A signed-out token must stop working.")
        } catch let error as HumAPIError {
            XCTAssertEqual(error, .invalidToken)
        }
    }
}
