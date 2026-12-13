import AppKit
import SwiftUI

// MARK: - Small pieces

/// "PRO", "TRIAL", "USING THIS MAC": small mono capitals on a soft pill. Blue only for the
/// info badge, as in the design system.
struct HumBadge: View {
    enum Style { case info, neutral, warn }
    let text: String
    var style: Style = .neutral

    var body: some View {
        Text(text.uppercased())
            .font(Typography.badge)
            .foregroundStyle(foreground)
            .padding(.horizontal, 7)
            .padding(.vertical, 2.5)
            .background(Capsule(style: .continuous).fill(background))
            .fixedSize()
    }

    private var foreground: Color {
        switch style {
        case .info: return .controlAccent
        case .neutral: return .textSecondary
        case .warn: return .accentWarning
        }
    }

    private var background: Color {
        switch style {
        case .info: return Color.controlAccent.opacity(0.12)
        case .neutral: return .bgHover
        case .warn: return Color.accentWarning.opacity(0.12)
        }
    }
}

/// Usage bar: ink on a soft track.
struct HumMeter: View {
    let fraction: Double

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule(style: .continuous).fill(Color.bgHover)
                Capsule(style: .continuous)
                    .fill(Color.textPrimary.opacity(0.75))
                    .frame(width: max(6, geo.size.width * min(1, max(0, fraction))))
            }
        }
        .frame(height: 6)
        .accessibilityElement()
        .accessibilityLabel("\(Int((min(1, max(0, fraction)) * 100).rounded())) percent used")
    }
}

private struct HumAvatar: View {
    let email: String

    var body: some View {
        Text(String(email.first ?? "H").uppercased())
            .font(.inter(13, 550))
            .foregroundStyle(Color.textSecondary)
            .frame(width: 30, height: 30)
            .background(Circle().fill(Color.bgHover))
            .accessibilityHidden(true)
    }
}

// MARK: - Settings › Account

/// The Account section at the top of Settings (plan frames 1, 2 and 5).
struct AccountSection: View {
    @ObservedObject var account: HumAccount
    @ObservedObject var sync: HumSync
    @State private var showUpgrade = false

    init(account: HumAccount? = nil, sync: HumSync? = nil) {
        self.account = account ?? .shared
        self.sync = sync ?? .shared
    }

    var body: some View {
        SettingsSection(title: "Account") {
            VStack(alignment: .leading, spacing: 0) {
                if let profile = account.profile, account.isSignedIn {
                    signedIn(profile)
                } else {
                    signedOut
                }
            }
        }
        .sheet(isPresented: $showUpgrade) {
            UpgradeSheet(account: account) { _ in showUpgrade = false }
        }
    }

    // MARK: Signed out (frame 2, left)

    private var signedOut: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Use Hum without an API key")
                .font(Typography.titleMedium)
                .foregroundStyle(Color.textPrimary)
            Text("Sign in to try Hum Cloud free. Hum keeps working without an account.")
                .font(Typography.caption)
                .foregroundStyle(Color.textMuted)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Button {
                    Task { await account.signIn() }
                } label: {
                    HStack(spacing: 6) {
                        if account.phase == .signingIn {
                            ProgressView().controlSize(.small).scaleEffect(0.6).frame(width: 12, height: 12)
                        }
                        Text(account.phase == .signingIn ? "Signing in" : "Sign in")
                    }
                }
                .buttonStyle(.stAction)
                .disabled(account.phase == .signingIn)
            }
            .padding(.top, 8)
            if let problem = account.signInProblem {
                Text(Self.problemText(problem))
                    .font(Typography.caption)
                    .foregroundStyle(problem == .failed ? Color.accentError : Color.textSecondary)
                    .padding(.top, 4)
                    .transition(.opacity)
            }
        }
        .padding(.vertical, 12)
    }

    static func problemText(_ problem: HumAccount.SignInProblem) -> String {
        switch problem {
        case .cancelled: return "Sign-in was closed. Hum keeps working without an account."
        case .failed: return "Sign-in didn't work. Check your connection and try again."
        }
    }

    // MARK: Signed in

    @ViewBuilder
    private func signedIn(_ profile: HumAccountProfile) -> some View {
        if account.cloudUnreachable {
            problemRow(
                title: "Can't reach Hum Cloud",
                detail: "Your last dictation used your Mac's model instead. Nothing was lost.",
                trailing: AnyView(
                    Button("Try again") { Task { await account.retryConnection() } }
                        .buttonStyle(.stSecondary)))
            RowDivider()
        }
        if let notice = visibleNotice(profile) {
            noticeRow(notice, profile: profile)
            RowDivider()
        }
        identityRow(profile)
        if profile.plan == .trial && profile.notice == nil {
            RowDivider()
            usageRow(
                title: nil,
                fraction: fraction(profile.usage),
                detail: "\(Int(profile.usage.usedSeconds / 60)) of \(Int(profile.usage.limitSeconds / 60)) trial minutes used")
        } else if (profile.plan == .pro || profile.plan == .grace) && !profile.quotaUsedUp {
            RowDivider()
            usageRow(title: "Hum Cloud this period", fraction: fraction(profile.usage), detail: proUsageText(profile))
        }
        if showsActionsRow(profile) {
            RowDivider()
            actionsRow(profile)
        }
        if profile.syncEnabled {
            RowDivider()
            HumSyncRows(sync: sync)
        }
    }

    private func visibleNotice(_ profile: HumAccountProfile) -> HumAccountProfile.Notice? {
        if let notice = profile.notice { return notice }
        if profile.hasCloudPlan && profile.quotaUsedUp && profile.plan != .trial { return .quotaReached }
        return nil
    }

    private func identityRow(_ profile: HumAccountProfile) -> some View {
        HStack(spacing: 10) {
            HumAvatar(email: profile.email)
            VStack(alignment: .leading, spacing: 2) {
                Text(profile.email)
                    .font(Typography.titleMedium)
                    .foregroundStyle(Color.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(identityDetail(profile))
                    .font(Typography.caption)
                    .foregroundStyle(Color.textMuted)
            }
            Spacer(minLength: 8)
            switch profile.plan {
            case .pro, .grace: HumBadge(text: "Pro", style: .info)
            case .trial: HumBadge(text: "Trial")
            case .free: EmptyView()
            }
            // Trial over or Pro ended: the problem row holds Get Pro, so Sign out sits here.
            if !showsActionsRow(profile) {
                Button("Sign out") { Task { await account.signOut() } }
                    .buttonStyle(.stGhost)
                    .padding(.trailing, -12)  // text lines up with the row's right edge
            }
        }
        .padding(.vertical, 12)
    }

    private func showsActionsRow(_ profile: HumAccountProfile) -> Bool {
        profile.plan == .pro || profile.plan == .grace || visibleNotice(profile) == nil
    }

    private func identityDetail(_ profile: HumAccountProfile) -> String {
        if profile.plan == .trial, let ends = profile.trialEndsAt {
            let days = HumAccountFormat.daysLeft(until: ends, now: account.now())
            return days == 1 ? "Pro trial, 1 day left" : "Pro trial, \(days) days left"
        }
        return "Signed in with \(Self.methodName(profile.signInMethod))"
    }

    static func methodName(_ method: String?) -> String {
        switch method?.lowercased() {
        case "apple": return "Apple"
        case "google": return "Google"
        case nil, "": return "email"
        default: return "email"
        }
    }

    private func usageRow(title: String?, fraction: Double, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            if let title {
                Text(title)
                    .font(Typography.bodyMedium)
                    .foregroundStyle(Color.textPrimary)
            }
            HumMeter(fraction: fraction)
            Text(detail)
                .font(Typography.caption.monospacedDigit())
                .foregroundStyle(Color.textMuted)
        }
        .padding(.vertical, 12)
    }

    private func fraction(_ usage: HumAccountProfile.Usage) -> Double {
        usage.limitSeconds > 0 ? usage.usedSeconds / usage.limitSeconds : 0
    }

    private func proUsageText(_ profile: HumAccountProfile) -> String {
        var text = "\(HumAccountFormat.duration(seconds: profile.usage.usedSeconds)) of \(HumAccountFormat.duration(seconds: profile.usage.limitSeconds))."
        if let resets = profile.usage.resetsAt ?? profile.periodEnd {
            text += " Resets \(HumAccountFormat.dayMonth(resets))."
        }
        return text
    }

    @ViewBuilder
    private func actionsRow(_ profile: HumAccountProfile) -> some View {
        HStack(spacing: 8) {
            if profile.plan == .pro || profile.plan == .grace {
                Text(planText(profile))
                    .font(Typography.bodyMedium)
                    .foregroundStyle(Color.textPrimary)
                Spacer(minLength: 8)
                Button("Manage") { Task { await account.openPortal() } }
                    .buttonStyle(.stSecondary)
                    .disabled(account.isOpeningBilling)
                Button("Sign out") { Task { await account.signOut() } }
                    .buttonStyle(.stGhost)
                    .padding(.trailing, -12)  // text lines up with the row's right edge
            } else {
                // Trial and free: Get Pro and Sign out side by side (frame 2).
                Button("Get Pro") { showUpgrade = true }
                    .buttonStyle(.stAction)
                Button("Sign out") { Task { await account.signOut() } }
                    .buttonStyle(.stGhost)
                Spacer(minLength: 0)
            }
        }
        .padding(.vertical, 10)
    }

    private func planText(_ profile: HumAccountProfile) -> String {
        let price = profile.interval == .year ? "$72 a year." : "$8 a month."
        guard let end = profile.periodEnd, profile.plan == .pro else { return price }
        return "\(price) Renews \(HumAccountFormat.dayMonth(end))."
    }

    // MARK: Problems (frame 5)

    @ViewBuilder
    private func noticeRow(_ notice: HumAccountProfile.Notice, profile: HumAccountProfile) -> some View {
        switch notice {
        case .quotaReached:
            problemRow(
                title: "\(Int((profile.usage.limitSeconds / 3600).rounded())) hours used",
                detail: quotaDetail(profile),
                trailing: AnyView(HumBadge(text: "Using this Mac", style: .warn)))
        case .trialOver:
            problemRow(
                title: "Trial over",
                detail: "Hum now uses your Mac's model. Your history is untouched.",
                trailing: AnyView(Button("Get Pro") { showUpgrade = true }.buttonStyle(.stAction)))
        case .paymentFailed:
            problemRow(
                title: "Payment didn't go through",
                detail: profile.periodEnd.map { "Pro keeps working until \(HumAccountFormat.dayMonth($0))." }
                    ?? "Pro keeps working for now.",
                trailing: AnyView(
                    Button("Fix payment") { Task { await account.openPortal() } }
                        .buttonStyle(.stAction)
                        .disabled(account.isOpeningBilling)))
        case .proEnded:
            problemRow(
                title: "Pro ended",
                detail: "Hum now uses your Mac's model. Your history is untouched.",
                trailing: AnyView(Button("Get Pro") { showUpgrade = true }.buttonStyle(.stAction)))
        }
    }

    private func quotaDetail(_ profile: HumAccountProfile) -> String {
        if let back = profile.usage.resetsAt ?? profile.periodEnd {
            return "Hum Cloud is back on \(HumAccountFormat.dayMonth(back)). Until then Hum uses your Mac's model."
        }
        return "Until your hours reset, Hum uses your Mac's model."
    }

    private func problemRow(title: String, detail: String, trailing: AnyView) -> some View {
        // Title and description stay together at the normal row gap; the action sits beside them.
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(Typography.titleMedium)
                    .foregroundStyle(Color.textPrimary)
                Text(detail)
                    .font(Typography.caption)
                    .foregroundStyle(Color.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            trailing
        }
        .padding(.vertical, 12)
    }
}

// MARK: - Sync (free with an account, owner 2026-12-13)

/// Settings and dictionary sync, and the opt-in history sync, inside the Account section.
struct HumSyncRows: View {
    @ObservedObject var sync: HumSync

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text("Sync settings and dictionary")
                        .font(Typography.bodyMedium)
                        .foregroundStyle(Color.textPrimary)
                    Spacer(minLength: 8)
                    if sync.status == .syncing {
                        ProgressView().controlSize(.small).scaleEffect(0.6).frame(width: 14, height: 14)
                    }
                }
                Text(statusText)
                    .font(Typography.caption)
                    .foregroundStyle(Color.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
                if sync.status == .needsFirstChoice {
                    HStack(spacing: 8) {
                        Button("Use this Mac's") { Task { await sync.chooseFirstSync(keepThisMac: true) } }
                            .buttonStyle(.stSecondary)
                        Button("Use the account's") { Task { await sync.chooseFirstSync(keepThisMac: false) } }
                            .buttonStyle(.stSecondary)
                    }
                    .padding(.top, 6)
                }
            }
            .padding(.vertical, 12)

            RowDivider()

            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Sync history")
                        .font(Typography.bodyMedium)
                        .foregroundStyle(Color.textPrimary)
                    Text("Text only, never audio.")
                        .font(Typography.caption)
                        .foregroundStyle(Color.textMuted)
                }
                Spacer(minLength: 8)
                Toggle("Sync history", isOn: Binding(
                    get: { sync.historyEnabled },
                    set: { value in Task { await sync.setHistoryEnabled(value) } }
                ))
                .labelsHidden()
                .toggleStyle(.appSwitch)
                .disabled(sync.isDeletingHistory)
            }
            .padding(.vertical, 12)

            // This Mac may not know about history uploaded by another device.
            RowDivider()
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("History in your account")
                        .font(Typography.bodyMedium)
                        .foregroundStyle(Color.textPrimary)
                    Text("Deleting it also turns history sync off on your other Macs.")
                        .font(Typography.caption)
                        .foregroundStyle(Color.textMuted)
                }
                Spacer(minLength: 8)
                Button(sync.isDeletingHistory ? "Deleting" : "Delete synced history") {
                    Task { await sync.deleteSyncedHistory() }
                }
                .buttonStyle(.stSecondary)
                .disabled(sync.isDeletingHistory)
            }
            .padding(.vertical, 12)
        }
    }

    private var statusText: String {
        switch sync.status {
        case .off, .idle: return "Hotkey, language, polish style, filler words and your dictionary."
        case .syncing: return "Syncing…"
        case .needsFirstChoice: return "Your account already has settings from another Mac. Which should Hum keep?"
        case .synced(let date):
            let minutes = Int(Date().timeIntervalSince(date) / 60)
            return minutes < 1 ? "Synced just now." : "Synced \(minutes) min ago."
        case .failed: return "Couldn't sync. Hum tries again in a few minutes."
        }
    }
}

// MARK: - Hum Cloud row (AI Models)

/// The Hum Cloud choice at the top of the cloud lists (plan frame 3).
struct HumCloudChoiceRow: View {
    let isSelected: Bool
    var note: String = "No key needed. Audio goes to OpenAI to be transcribed. Hum keeps nothing."
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(alignment: .center, spacing: 12) {
                ChoiceRadio(isSelected: isSelected)
                Image("AppLogo")
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 20, height: 20)
                    .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text("Hum Cloud")
                            .font(Typography.titleMedium)
                            .foregroundStyle(Color.textPrimary)
                        HumBadge(text: "Pro", style: .info)
                    }
                    Text(note)
                        .font(Typography.caption)
                        .foregroundStyle(Color.textMuted)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(Rectangle().fill(isHovered ? Color.bgHover.opacity(0.55) : Color.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.stPlain)
        .onHover { hovering in withAnimation(.easeOut(duration: 0.12)) { isHovered = hovering } }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityLabel("Hum Cloud, Pro")
    }
}

/// The consent line for Hum Cloud (plan section 7), shown with the existing consent switch.
enum SpeechToTextConsent {
    static let humCloud =
        "Your audio is sent to OpenAI to be transcribed. OpenAI may keep it for up to 30 days for safety checks. Hum keeps nothing."
}

/// What picking Hum Cloud does once the account allows it: speech goes to Hum Cloud, and
/// polish too when the current polish choice has no working key.
enum HumCloudSelection {
    /// `hasKey` answers from the page's cached key state, so no Keychain read on the main thread.
    static func select(defaults: UserDefaults = .standard, hasKey: (AIProvider) -> Bool) {
        defaults.set(RemoteProvider.humCloud.rawValue, forKey: TranscriptionModeUserDefaults.remoteProviderKey)
        defaults.set(RemoteTranscriptionModel.humCloudID, forKey: TranscriptionModeUserDefaults.remoteModelKey)
        let polish = defaults.string(forKey: WritingPolishUserDefaults.cleanupProviderKey).flatMap(CleanupProvider.init(rawValue:))
        if let polish, polish != .humCloud, polish.isRemote, let company = polish.aiProvider, !hasKey(company) {
            defaults.set(CleanupProvider.humCloud.rawValue, forKey: WritingPolishUserDefaults.cleanupProviderKey)
        }
    }

    /// Hum Cloud falls back to the Mac's model, so make sure there is one: keep a downloaded
    /// pick, otherwise pick and download the recommended model for this Mac.
    @MainActor
    static func ensureLocalFallback(downloads service: ModelDownloadService? = nil, defaults: UserDefaults = .standard) {
        #if DEBUG
        if DebugSnapshotRenderer.isActive { return }
        #endif
        let downloads = service ?? .shared
        Task {
            await downloads.waitForModelInventory()
            guard defaults.string(forKey: TranscriptionModeUserDefaults.remoteProviderKey) == RemoteProvider.humCloud.rawValue else {
                return
            }
            let selected = defaults.string(forKey: SelectedModelPreference.storageKey) ?? ""
            if (downloads.downloadProgress[selected] ?? 0) >= 1.0 || downloads.isDownloading[selected] == true {
                return
            }
            let variant = AIModel.recommendedModel(forDeviceRAMGB: WhisperService.deviceRAMGB).variant
            defaults.set(variant, forKey: SelectedModelPreference.storageKey)
            guard (downloads.downloadProgress[variant] ?? 0) < 1.0, downloads.isDownloading[variant] != true else { return }
            downloads.downloadModel(variant: variant)
        }
    }
}
