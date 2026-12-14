---
stage: accepted
priority: P1
owner: Ludvig
created: 2026-12-13
artifact: none (text plan)
---

# Hum for iPhone: the whole app

The keyboard from PR #7 works on Ludvig's iPhone. This plan grows the
container app into "nearly the same app as on the Mac, in phone format", like
Wispr Flow: dictation, meetings, transcribing audio files, local or cloud
models, and one Hum account synced with the Mac.

## Owner decisions (2026-12-13)

- Version one has all four parts: dictation + history, meetings, transcribe
  files, settings + models.
- Same look as the Mac app, with Apple's own glass tab bar.
- Phone calls: through Apple's own call recording, shared into Hum. No own
  call recorder.
- Accounts and sync are free; only Hum Cloud is paid. Hum still works with no
  account, local only.
- Google Calendar is the Mac's job (Internet Accounts); the iPhone has no
  calendar in v1.

## What I assumed (riskiest first)

1. **Installed straight on Ludvig's phone, not the App Store.** App Store
   review (keyboard rule 4.4.1, in-app purchase for Hum Cloud) is a later plan.
   No selling inside the iPhone app in v1; a signed-in Pro account just works.
2. **Sync carries text, never audio.** Settings, dictionary, dictation history
   (opt-in, as on the Mac) and meeting notes (title, transcript, summary).
   Recordings stay on the device that made them.
3. **Phone call recordings arrive via the share sheet.** Apple keeps call
   recordings in Notes; from there "Share" lists Hum because Hum says it opens
   audio files. Same route for voice memos, WhatsApp audio and files.
4. **Meetings can be long.** Recording keeps going with the screen off and in
   other apps (background audio, already on). Up to 3 hours, split into parts
   for transcription so one failure never loses the meeting.
5. **Local means on the phone.** "On this iPhone" uses the same Whisper models
   as the Mac (WhisperKit), downloaded in Settings. Cloud means your own key
   (OpenRouter, OpenAI, Groq) or Hum Cloud.

## Tabs and screens

| Tab | What it does |
|---|---|
| Home | Big record button (dictate to clipboard or into history), today's dictations, setup rows until the keyboard is ready. |
| Meetings | "Record" for a meeting on the table, the list of recorded and imported meetings, detail with transcript, summary, copy and share. |
| Files | Pick an audio file or share one in from another app (calls, voice memos). Result opens as a meeting detail. |
| Settings | Account (sign in or stay local), speech model (cloud or on this iPhone), language, polish, dictionary, keyboard setup, history sync. |

Look: Hum tokens from `ios/Shared/Theme.swift` and the global `app-style`
skill (Hum is its reference), system `TabView` so iOS 26 draws the glass tab
bar. Light and dark. English copy, same words as the Mac where a Mac screen
does the same thing.

## How it is built (agent decisions)

- **Project:** keep `ios/project.yml` (xcodegen), targets `Hum` and
  `HumKeyboard`. No App Groups (the provisioning profile lacks them); app and
  keyboard keep talking through the shared Keychain group.
- **Storage:** history and meetings as JSON + audio files in the app's
  Application Support, one folder per meeting, same shapes as the Mac's
  `HistoryService` and `MeetingStore` so sync maps one to one.
- **Recording:** one `Recorder` used by dictation and meetings (the keyboard's
  `DictationEngine` folds into it). AAC m4a, level meter for the waveform,
  interruption and route-change handling as in the keyboard engine.
- **Transcription:** a `TranscriptionRouter` with three routes: own key (the
  current `Transcriber`), Hum Cloud (`POST /v1/transcribe` with the device
  token) and on-device WhisperKit. Long audio is cut into 10-minute parts,
  transcribed in order, retried per part.
- **Summary:** Apple's on-device Foundation Models when the phone has Apple
  Intelligence, otherwise the cloud route.
- **Files in:** `CFBundleDocumentTypes` for `public.audio` and
  `public.movie`, `LSSupportsOpeningDocumentsInPlace` NO, plus the system file
  picker. No share extension needed.
- **Account:** `ASWebAuthenticationSession` to the same
  `/account/connect` page as the Mac with callback `hum://connected`; the
  backend must allow the `hum` scheme next to `speaktype` and store
  `platform: "ios"` on the device. Token in the app's Keychain group.
- **Sync:** the existing `/v1/sync` API (settings, dictionary, history). New
  for both apps: meeting notes sync (`/v1/sync/meetings`, text only), added to
  the backend in PR #8's style with tests.
- **Data safety:** tests and debug builds use the dev Convex deployment and a
  test account; nothing touches Ludvig's real Mac history. The phone build he
  uses points at dev until the production backend exists.

## Slices (each ends installed on the phone)

1. Shell: tab bar, theme, Home with record button and history list, keyboard
   dictations land in history.
2. Meetings: record, background, list, detail, long-audio transcription,
   summary.
3. Files: picker, "Open in Hum" from the share sheet, a call recording from
   Notes end to end.
4. Models: Settings, own keys, WhisperKit download and on-device route,
   language, polish.
5. Account and sync: sign in, sync settings, dictionary and history with the
   Mac; meeting notes sync on both apps.
6. Polish round: every screen light and dark, the keyboard re-checked, fresh
   reviewer, screenshots before and after.

## How it is checked

- No iOS simulator runtime on the MacBook. Install one if disk allows (it is
  free); otherwise a DEBUG `-uiSnapshotDir` renderer on the phone, copied off
  with `devicectl`, as the Mac app does.
- Every slice: build with zero warnings, unit tests for router, chunking,
  sync merge and text join, install on the phone, screenshots light and dark.
- Never take over Ludvig's screen; the phone is driven only when he is away
  or by him.

## Not in this

- App Store release and in-app purchase.
- Live transcript while a meeting records.
- A calendar on the iPhone, an own call recorder, Android, iPad layout.
