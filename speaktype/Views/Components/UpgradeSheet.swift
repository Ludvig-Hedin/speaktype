import SwiftUI

/// Shown each time a free user picks Hum Cloud (plan frame 4), never by itself. Closing it
/// leaves the previous choice selected.
struct UpgradeSheet: View {
    @ObservedObject var account: HumAccount
    /// Closes the sheet. `activated` is true when Hum Cloud can be used right away.
    var onClose: (_ activated: Bool) -> Void
    /// Dev snapshots only.
    var previewInterval: HumAccountProfile.Interval = .year

    @State private var interval: HumAccountProfile.Interval = .year
    @State private var started = false

    init(
        account: HumAccount, previewInterval: HumAccountProfile.Interval = .year,
        onClose: @escaping (_ activated: Bool) -> Void
    ) {
        self.account = account
        self.onClose = onClose
        self.previewInterval = previewInterval
        _interval = State(initialValue: previewInterval)
    }

    /// The account can still start the free trial (signed out, or signed in and never trialled).
    private var offersTrial: Bool {
        guard account.isSignedIn, let profile = account.profile else { return true }
        return profile.plan == .free && profile.trialEndsAt == nil && profile.notice == nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Spacer()
                Button { onClose(false) } label: {
                    Image(systemName: "xmark")
                        .font(.app(size: 11, weight: .semibold))
                        .foregroundStyle(Color.textMuted)
                        .frame(width: 26, height: 26)
                        .background(Circle().fill(Color.bgHover))
                }
                .buttonStyle(.stPlain)
                .keyboardShortcut(.cancelAction)
                .accessibilityLabel("Close")
            }

            Text("Dictate without an API key")
                .font(.inter(22, 550))
                .tracking(-0.4)
                .foregroundStyle(Color.textPrimary)
                .padding(.top, 2)

            VStack(alignment: .leading, spacing: 8) {
                benefit("Hum Cloud works the moment you sign in")
                benefit("15 hours a month, more than most people talk")
            }
            .padding(.top, 16)

            AppSegmentedControl(
                options: [
                    (HumAccountProfile.Interval.month, "$8 a month"),
                    (HumAccountProfile.Interval.year, "$72 a year"),
                ],
                selection: $interval
            )
            .fixedSize()
            .padding(.top, 22)

            Button(action: primary) {
                HStack(spacing: 6) {
                    if busy {
                        ProgressView().controlSize(.small).scaleEffect(0.6).frame(width: 12, height: 12)
                    }
                    Text(offersTrial ? "Try free for 14 days" : "Get Pro")
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.stPrimary)
            .disabled(busy)
            .keyboardShortcut(.defaultAction)
            .padding(.top, 16)

            Text(offersTrial ? "No card for the trial. Cancel anytime." : "Cancel anytime.")
                .font(Typography.caption)
                .foregroundStyle(Color.textMuted)
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.top, 10)

            if let problem = account.signInProblem {
                Text(AccountSection.problemText(problem))
                    .font(Typography.caption)
                    .foregroundStyle(problem == .failed ? Color.accentError : Color.textSecondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .multilineTextAlignment(.center)
                    .padding(.top, 6)
            }
        }
        .padding(.horizontal, 28)
        .padding(.top, 16)
        .padding(.bottom, 26)
        .frame(width: 400)
        .background(Color.bgContent)
    }

    private var busy: Bool { account.phase == .signingIn || account.isOpeningBilling }

    private func benefit(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "checkmark")
                .font(.app(size: 11, weight: .semibold))
                .foregroundStyle(Color.textSecondary)
            Text(text)
                .font(Typography.bodyMedium)
                .foregroundStyle(Color.textPrimary)
        }
    }

    private func primary() {
        Task {
            if !account.isSignedIn {
                // Signing in starts the free trial for an account that never had one.
                await account.signIn()
                guard account.isSignedIn else { return }
                if account.profile?.hasCloudPlan == true {
                    onClose(true)
                    return
                }
            }
            await account.openCheckout(interval: interval)
            onClose(false)
        }
    }
}
