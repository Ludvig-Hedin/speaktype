---
stage: brainstorm
priority: P1
owner:
created: 2026-12-08
artifact: docs/plans/assets/P1-2026-12-08-hum-pro-accounts-sync-iphone.html
reviewed: 2026-12-08 by GPT-6.2 Sol (engineering, high) and Grok 4.7 (product); findings folded in
---

# Hum Pro: dictate without an API key

Hum stays free to download and free to use with a model on your Mac or your
own API key. **Hum Pro** is a subscription for people who do not want to deal
with keys: sign in, pay, dictate. This plan is **phase 1 only, on the Mac**.
Sync between Macs and the iPhone keyboard are separate follow-up plans,
summarised at the end so the owner can see where this goes.

## Owner decisions

- 2026-12-09: The cloud notetaker (a bot that joins Meet and Zoom, about 6–7 kr per recorded hour) is part of Hum Pro; its hours count against Pro's monthly allowance at two Pro hours per bot hour (2026-12-10). Cloud recordings kept 90 days (2026-12-10). Engine reused from the owner's own meetings app, rebuilt in Hum's style without its original branding. Plan: `P1-2026-12-09-hum-wispr-parity.md`.

- 2026-12-09: Price $8/month or $72/year, 15 hours of Hum Cloud a month.
- 2026-12-09: Buy an own Hum domain (agents propose free names, owner pays).
- 2026-12-09: Site copy in section 8 approved, plus a sync mention ("Or sync with your other devices" or similar). Final FAQ line: "Hum Pro is $8 a month. It adds Hum Cloud, so you don't need a key, and keeps your settings and dictionary in sync on all your Macs."
- 2026-12-09: Version one includes all three: Hum Cloud on Mac, sync between Macs (section 11) in the same release, and a parallel one-day iPhone keyboard feasibility test on a real device.
- 2026-12-13: **Sync is free.** Accounts and sync between devices are free for everyone; only Hum Cloud is paid. One Hum account shared by Mac and iPhone, like Wispr Flow, and using Hum with no account (local only) stays possible. Backend `syncEnabled` is now true for every account (PR #8), the Mac shows sync to every signed-in account (PR #9). The approved FAQ line above still says Pro "keeps your settings and dictionary in sync"; it needs new wording before the site ships (draft: "Hum Pro is $8 a month. It adds Hum Cloud, so you don't need a key. Sync between your devices is free with a Hum account.").
- 2026-12-13: **Hum for iPhone is a full app**, same look as the Mac app with Apple's own glass tab bar. Version one has all four parts: dictation and history (plus the keyboard), meetings (put the phone on the table and record), transcribe audio files, and settings with local or cloud models. Synced with the Mac through the Hum account. Plan: `docs/plans/open/P1-2026-12-13-hum-iphone-app.md` (PR #7).
- 2026-12-13: **Phone calls** come in through Apple's own call recording: the user shares the recording into Hum. No own call recorder.
- 2026-12-13: **Google Calendar** comes in through the Mac's Calendar (System Settings, Internet Accounts). Hum already reads every calendar on the Mac and knows Google Meet links; no Google sign-in in Hum.

## 1. Summary

| | |
|---|---|
| What | Optional Hum account. Pro subscribers get "Hum Cloud": cloud dictation and polish with no API key. Everything free today stays free. |
| Why now | The app is stable (v1.0.50). Getting an API key is where normal people give up, and Wispr Flow charges $12 to $15 a month for exactly this. |
| Effort | About a week of agent work for the Mac app, backend, sign-in page, payment and site copy. Then owner-only setup (below) before the first real payment. |
| The ask | Price and hours included, domain, scope of version one, and the new site wording. |

## 2. Before anyone can pay (owner only, once)

1. **Polar account approval**: identity, bank details, a support email. Polar reviews the account before payouts.
2. **A sole trader or company** to declare the income. Polar handles VAT and sales tax, not income tax.
3. **A domain** (about 150 kr a year). Production sign-in and payment need one.
4. **The overdue Vercel bill** (2026-12-03) blocks deploys of the site, which now carries the sign-in page. Alternative: any static host.

Agents do the rest with his signed-in browser: Clerk app, Convex project,
OpenRouter workspace, Polar products and webhooks, DNS records.

## 3. What I assumed (riskiest first)

1. **Audio leaves the Mac with Hum Cloud, and we say so.** Hum Cloud sends audio to OpenAI's GPT Transcribe through OpenRouter, US processing; that route is not on OpenRouter's zero-retention list, so OpenAI may keep the audio for up to 30 days for abuse checks (its standard API terms; not used for training). Hum and OpenRouter never store it. Verify OpenAI's current API retention terms in slice 1.4 and adjust the copy if they differ. The site and the app must say this plainly before launch (draft copy in section 8). The free modes keep today's promise.
2. **This replaces the October Pro idea.** Then: Pro unlocked cleanup and cloud engines with your own key. Now: own key and local stay free forever; Pro is "we run the AI for you". No lifetime price, because hosting costs money every month.
3. **No account for free use.** Nothing ever asks a free user to sign in. A quiet "Sign in" sits in Settings, Account, and the sign-in flow starts when someone picks Hum Cloud.
4. **Polar is the seller** (merchant of record). Fee 5% + $0.50 per payment on the current plan.
5. **Pro includes 15 hours of Hum Cloud a month** (a heavy user dictates about 10). When it runs out Hum tells you once and switches to Automatic (your Mac's model) until the billing date. 15 hours keeps the worst case profitable; 25 hours would not be (section 6).
6. **Trial: 14 days or 90 minutes of Hum Cloud, whichever ends first, no card.** One trial per account and per Mac. Email sign-ups from throwaway-mail domains get no trial. Total trial spend is capped per month; past the cap new trials wait.
7. **Cancelling keeps Pro until the paid period ends.** Failed renewal: 7 days grace with a banner in Account, then free.
8. **Sign in with Apple, Google or an email code.** No passwords.
9. **Signing out** removes the Hum Cloud access from that Mac. Dictation moves to Automatic (local), and Hum says so once.
10. **The upgrade sheet appears whenever a free user picks Hum Cloud**, never by itself, no banners.

## 4. What changes

| What | Where | Why |
|---|---|---|
| Backend: accounts, plans, usage, Hum Cloud relay | new `backend/convex/` (personal Convex account, EU region) | Knows who is Pro and passes audio to the AI with our key, so no key ever sits on a user's Mac. |
| Sign-in page | new `site/account/` (ClerkJS on the static site) | The Mac app opens it in a sign-in window. Also shows plan, usage, "Manage subscription", "Delete account". |
| Payment | Polar products + webhook into Convex | Checkout, receipts, VAT, cancel, refunds. |
| Account section in Settings | `speaktype/Views/Screens/Settings/SettingsView.swift` | Sign in, plan, usage, manage, sign out. |
| Hum Cloud provider | `RemoteTranscriptionModel.swift` (`RemoteProvider`), `TranscriptionCoordinator.swift`, `TranscriptionRouter.swift`, `Cleanup/CleanupProvider.swift`, `AIModelsView.swift` | A new first group in the Cloud list, next to OpenAI, Gemini, OpenRouter and Groq. Works in Cloud and Automatic mode, for dictation, polish, meetings and History retry. |
| Upgrade sheet | new `speaktype/Views/Components/UpgradeSheet.swift` | Shown when a free user picks Hum Cloud. |
| Onboarding | `speaktype/Views/Screens/Onboarding/OnboardingView.swift` | The "add a key" step gets "No key? Try Hum Cloud free". Onboarding also makes sure a local model exists, so the fallback works. |
| Old license code | `LicenseManager*.swift`, `TrialManager.swift`, `ProFeatureGate.swift`, `LicenseView.swift`, `TrialBanner.swift` and their references in app, dashboard and clipboard code | Replaced by the account. |
| Site copy | `site/index.html` | Headline, privacy block, FAQ and meta description stop saying "every feature is free" and "nothing leaves your Mac" without the Hum Cloud exception. Pricing block. Ships with phase 1, not later. |

## 5. What it looks like

Frames on the plan page:

1. Settings, Account section, Pro active.
2. Account section: signed out, and trial.
3. AI Models, Speech to text, Cloud mode: Hum Cloud as the first group.
4. Upgrade sheet.
5. Problem states: trial over, monthly hours used, payment failed, Hum Cloud unreachable.

Not drawn: the sign-in page (Clerk's standard sign-in, in Hum's colours) and
the onboarding step (same layout as today's key step with one extra choice).
They get screenshots in the build PR.

## 6. What it costs

Per minute of Hum Cloud: GPT Transcribe $0.0045 + polish about $0.0005
(Haiku 5.5 at $0.10/M in, $0.50/M out; measure in slice 1.4) + OpenRouter's
5.5% on credit purchases = **about $0.0053 per minute**, $0.32 per hour.

| User | Hours a month | AI cost | Polar fee on $8 | Left over |
|---|---|---|---|---|
| Light | 2 | $0.64 | $0.90 | $6.46 |
| Typical | 5 | $1.60 | $0.90 | $5.50 |
| Heavy | 10 | $3.20 | $0.90 | $3.90 |
| At the 15 h cap | 15 | $4.80 | $0.90 | $2.30 |

Yearly ($72): fee $4.10 once, so about $5.66 a month before AI.
Trial user at the full 90 minutes: about $0.48.

Fixed: domain about 150 kr a year. Clerk free up to 50,000 monthly users.
Convex free tier, personal account. Apple developer already paid. Upfront: about
$20 of OpenRouter credit with auto top-up and a monthly ceiling.

## 7. What could go wrong

| Risk | What we do |
|---|---|
| Users feel misled about privacy | Copy changes ship with phase 1. The app shows "Your audio is sent to OpenAI to be transcribed. OpenAI may keep it for up to 30 days for safety checks. Hum keeps nothing." the first time Hum Cloud is picked, using the existing consent switch. |
| Relay makes dictation slower | Measured in slice 1.4 against own-key OpenRouter. Budget: under 300 ms extra. If over, move the relay to an edge function in the same region as OpenRouter. |
| Hum Cloud down or our AI balance empty | Hum falls back to the Mac's model and keeps the recording, as today in Automatic mode. Alert to owner when balance is under $10. |
| Trial abuse | Per account and per Mac limit, throwaway-mail block, monthly trial spend cap. |
| Webhooks arrive late or out of order | Plan state comes from Polar's customer state, not from the order of events. |

## 8. Site copy drafts (owner approves)

- Title: "Hum: private voice typing for Mac" (unchanged)
- Hero line: "Talk, and it types. Runs on your Mac, or in Hum Cloud if you'd rather."
- Privacy block, new last line: "Choose Hum Cloud and your audio goes to OpenAI to be turned into text. OpenAI may keep it for up to 30 days for safety checks; Hum keeps nothing."
- FAQ "Is Hum free?": "Yes. Dictation on your Mac and with your own API key is free, with no account and no word limit. Hum Pro is $8 a month. It adds Hum Cloud, so you don't need a key, and keeps your settings and dictionary in sync on all your Macs."
- FAQ new, "Where does my voice go?": "With a model on your Mac, nowhere. With your own key, to that company. With Hum Cloud, to OpenAI through OpenRouter to turn it into text. OpenAI may keep it for up to 30 days for safety checks and does not train on it. Hum keeps nothing."

## 9. How it is built

### Decisions taken (not for the owner)

- **Relay, not client keys.** The reviewer showed per-user OpenRouter keys break on a second Mac or a reinstall (the key is shown once), allow reuse outside Hum, and meter dollars instead of minutes. So: Convex HTTP actions `/v1/transcribe` and `/v1/polish` take the same request formats the app already sends (`RemoteTranscriptionClient.swift:199`, `Cleanup/CleanupProvider.swift:31`), check the device token and entitlement, forward with our OpenRouter key, and record exact audio seconds and tokens. Our key lives only in Convex env, in a dedicated OpenRouter workspace with a monthly spend ceiling.
- **Auth handoff.** Mac starts `ASWebAuthenticationSession` with callback scheme `speaktype` (existing, `Info.plist:23`) to `https://<domain>/account/connect?state=<nonce>&challenge=<pkce>`. After Clerk sign-in the page calls Convex `devices.startLink` (Clerk JWT) and redirects to `speaktype://connected?code=<single-use, 60 s>&state=<nonce>`. The app redeems the code over HTTPS with the PKCE verifier at `/v1/devices/redeem` for a device token (32 random bytes, stored hashed, 90-day sliding expiry, rotated on use after 30 days, revocable from the account page). Token in Keychain service `com.hum.account` under `AppStorageIsolation`. HTTP actions verify it by hash lookup; Clerk JWT is used only by the web page.
- **Billing.** Polar products `Hum Pro monthly`, `Hum Pro yearly`. Checkout session created server-side by Convex action `billing.createCheckout` with `external_customer_id = users._id`, product allowlist, org check. Webhook `/polar/webhook` verifies raw body + signed headers, stores event id, then fetches Polar customer state and recomputes entitlement (`active | grace | none`, `periodEnd`). Handles renewal failure (grace 7 days), refund (immediate none), cancel at period end (active until `periodEnd`), reactivation. Check the Polar dashboard for any old license keys before removing `LicenseManager`; if any exist, honour them as Pro until their expiry.
- **Entitlement.** `entitlements` table, one row per source (`polar`, later `appstore`, `trial`), effective plan = best active row. Usage window = the billing period, not the calendar month.
- **App routing.** Add `RemoteProvider.humCloud` (base URL our relay, auth = device token, no Keychain key). It goes first in `AIModelsView.cloudOrder`. `TranscriptionRouter` treats Hum Cloud like any configured cloud provider; when it returns `402 quota` or `403 no entitlement` the router switches to local for the rest of the period and posts one notice. Polish uses `/v1/polish` when Hum Cloud is the polish provider. History retry and meeting transcription go through the same provider. All network and Keychain I/O off the main actor.
- **Isolation (owner rule).** Tests use Convex dev deployment, Clerk dev instance, Polar sandbox and a separate OpenRouter account. Test and DEBUG builds read a compile-time backend URL that must be the dev deployment; a unit test fails if a DEBUG build resolves the production URL or reads the production Keychain service. `RemoteAPIKeyStore`'s env-var precedence is not used for Hum Cloud.
- **Account deletion** on the account page: cancels the Polar subscription immediately (the page says no refund for the current period), then deletes Convex user, devices and usage and revokes all devices. After the 7-day grace period ends without payment the Account section shows "Pro ended" with "Get Pro", same layout as "Trial over".

### API contract (backend and Mac app build against this)

Base URL: the Convex HTTP actions site URL (`https://<deployment>.convex.site`).
DEBUG and test builds use the dev deployment only (compile-time constant);
Release uses prod. Every call except `redeem` sends
`Authorization: Bearer <deviceToken>`. Wire timestamps are Unix milliseconds. Errors are JSON `{ "error": "<code>", "message": "<plain English>" }`.

| Method and path | Body | Response |
|---|---|---|
| `POST /v1/devices/redeem` | `{ code, verifier, deviceName, macHash, platform? }` | `{ token, expiresAt }` (200) or `invalid_code` (400). `platform` defaults to `macos`; `ios` accepts a per-install hash and never grants a Mac trial. |
| `POST /v1/devices/signout` | none | 204; token revoked |
| `GET /v1/me` | none | `{ email, signInMethod, plan: "free" \| "trial" \| "pro" \| "grace", interval: "month" \| "year" \| null, periodEnd, trialEndsAt, usage: { usedSeconds, limitSeconds, resetsAt }, notice: null \| "quota_reached" \| "trial_over" \| "payment_failed" \| "pro_ended", syncEnabled }`. If it includes `rotatedToken`, save the new token. The previous token stays valid until the new token is used or 24 hours pass. |
| `POST /v1/transcribe` | The existing OpenRouter transcription request without the API key | OpenRouter success response body. Can return `402 quota_reached`, `402 trial_over`, `403 no_entitlement`, `429 busy` or `503 trial_paused`. |
| `POST /v1/polish` | The existing OpenRouter polish request | OpenRouter success response body. Same errors as transcription. |
| `POST /v1/checkout` | `{ interval: "month" \| "year" }` | `{ url }` (Polar checkout). An unexpired open checkout is reused for the same account and interval. Returns `409 conflict` when a subscription is active or a new checkout is already being created. |
| `POST /v1/portal` | none | `{ url }` (Polar customer portal) or `404 no_subscription`. |
| `GET /v1/sync` | none | `{ settings: { <key>: { value, updatedAt } }, dictionary: { <word>: { deleted, updatedAt } }, historyEnabled, historyEnabledUpdatedAt }` |
| `PUT /v1/sync` | Changed entries. Include `historyEnabledUpdatedAt` when the user changes `historyEnabled`. The server timestamps a boolean-only change from older clients. | Merged result in the GET shape. The newest timestamp for each entry or history preference wins. Disabling history wins ties. |
| `GET /v1/sync/history?cursor=<cursor>` | none | `{ items: [{ clientId, text, createdAt, appName, wordCount }], cursor }`. Omit the cursor for the first page. A null cursor marks the final page. |
| `POST /v1/sync/history` / `DELETE /v1/sync/history` | `{ items: [{ clientId, text, createdAt, appName, wordCount }] }` / none | 204. Uploads require opt-in and return `403 history_disabled` when history sync is off. |
| `GET /v1/sync/meetings?cursor=<cursor>` | none | `{ items: [MeetingNote], cursor }`. Includes tombstones. Omit the cursor for the first page. Null means the final page. Off returns an empty page. |
| `PUT /v1/sync/meetings` | `{ items: [MeetingNote] }` | 204. Newest `updatedAt` wins per UUID. Deletion wins ties. Off returns `403 history_disabled`. Bad input returns `400 invalid_request`. |
| `DELETE /v1/sync/meetings` | none | 204. Clears synced meetings and turns off the shared history opt-in. Deleting synced dictation history clears both kinds of synced text. Turning the opt-in off by itself retains both. |
| Shared errors | | `400 invalid_request` for invalid input, `401 invalid_token` for invalid credentials, `403 no_entitlement` for a paid-only operation, `413 too_large` for oversized requests, `502 upstream` after a service failure, and `503 offline` when the service is unconfigured or unavailable. |

The sign-in page is `https://<domain>/account/connect?state=<nonce>&challenge=<S256>&device=<name>&scheme=<scheme>`.
The optional `scheme` is exactly `hum` or `speaktype`. Any other value defaults to `speaktype`.
After sign-in, the user confirms the displayed device before the page requests a link code.
It returns to `<scheme>://connected?code=<code>&state=<nonce>` on confirmation or
`<scheme>://connected?error=cancelled&state=<nonce>` on cancellation.

`MeetingNote = { clientId: UUID string, title: string|null, transcript: string, summary: string|null, notes: string|null, createdAt: Unix ms, durationSeconds: number, folder: string|null, updatedAt: Unix ms, deleted: boolean }`.
Use at most 50 items and 5 MB of JSON per PUT. Each item must fit within 750,000 JSON bytes.
The transcript limit is 400,000 UTF-16 code units, summary and notes 100,000 each, title 200, and folder 60.
UUIDs are compared case-insensitively and returned lowercase. Tombstones have blank text and null optional text fields.

Synced settings allowlist (keys): `hotkey`, `spokenLanguage`, `polishEnabled`,
`polishStyle`, `removeFillerWords`. Never keys, consent, microphone, model
choices or downloads.

### Data shape (Convex)

- `users`: clerkUserId, email, createdAt, trialUsedAt, deletedAt
- `devices`: userId, tokenHash, name, platform, macHash, createdAt, lastSeenAt, expiresAt, revokedAt. Index `by_tokenHash`, `by_user`
- `linkCodes`: codeHash, userId, challenge, expiresAt, usedAt
- `entitlements`: userId, source, status, periodStart, periodEnd, externalId
- `usage`: userId, periodStart, audioSeconds, polishTokensIn, polishTokensOut, costUsd. Index `by_user_period`
- `trialLedger`: macHash, userId, month, spentUsd
- `webhookEvents`: provider, eventId, receivedAt

### Slices

1.1 Convex project (EU), schema, Clerk app (dev + prod), JWT template. Proof: `devices.startLink` test with a Clerk dev user.
1.2 Sign-in page `site/account/` + code redeem. Proof: headless Chrome signs in a Clerk test user; a Swift test redeems the code with PKCE; a replayed code is refused.
1.3 Polar sandbox products, server-side checkout, webhook, entitlement recompute. Proof: sandbox checkout gives `active`; cancel keeps access to `periodEnd`; out-of-order events end in the right state.
1.4 Relay `/v1/transcribe` and `/v1/polish`, metering, quota and trial limits. Proof: fixture audio through the relay; latency compared with direct OpenRouter on 20 runs; quota returns 402.
1.5 Mac account service, `speaktype://` handler, Keychain, Account section (all states in the frames). Proof: offscreen UI snapshots of every state, light and dark.
1.6 Hum Cloud in AI Models, routing, fallback, onboarding path, upgrade sheet, consent text. Proof: real dictation end to end on a test account; forced 402 and offline fall back to local without losing the recording.
1.7 Remove old license and trial code and their references.
1.8 Site: copy from section 8, pricing block, account link, deploy, check `/account/` live.
1.9 Release: signed, notarized GitHub release, reinstall, Mac mini install, per `AGENTS.md`. Before every Hum release, run `billing:listOpenOwnerAlerts` on the production deployment and show any open alert (failed refunds) to the owner.

## 10. Not in this

- Sync between Macs (next plan, below).
- iPhone app and keyboard (separate plan, below).
- Team plans, Windows, Android, lifetime price.
- Any limit on the free plan.

## 11. Later plans, in brief

**Sync (phase 2, a few days of agent work).** Free for every account since 2026-12-13 (was Pro only). An allowlist of settings
(hotkey, language, polish style, filler-word removal, personal dictionary),
each field stored with its own timestamp so the newest change to that field
wins and unrelated edits on two Macs never overwrite each other. First sync
asks once whether to keep this Mac's or the account's settings;
never API keys, consent switches, microphone or model downloads. Dictionary
syncs per word with deletion markers so a removed word stays removed.
History sync is opt-in, text only, with "Delete synced history" that also
stops other Macs from re-uploading.

**iPhone (phase 3, size unknown until a feasibility test).** Apple does not let
keyboards use the microphone, and review rule 4.4.1 only lets keyboards open
Settings. Wispr Flow's current help pages describe dictation inside the
keyboard with opening the app as a fallback, so there is some route, but it
has to be proven on a real iPhone first. Two more facts that shape it: a
keyboard that talks to its app needs "Full Access", which makes iOS warn that
the keyboard can send what you type; and Apple requires Pro to be sold
through in-app purchase in the app too (Apple takes 15% under the Small
Business Program), so one person could hold a Polar and an App Store
subscription, which the entitlement table already allows. First step: a
one-day test on a real iPhone. Then a plan.
