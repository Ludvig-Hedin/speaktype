# Changelog

All notable changes to this project will be documented in this file.

The format is based on Keep a Changelog, and this project adheres to Semantic Versioning.

## [Unreleased]
- **Web:** Free-only launch. Pricing shows one free plan with every feature and a note that Pro comes later; price rows and FAQ answers follow. Set `NEXT_PUBLIC_PAID_PLANS_OPEN=1` to show paid plans.

## [1.0.63] - 2026-12-23
- **Spelled words work with Whisper on your Mac too.** Whisper sometimes writes the letters as "p, a, t, i". Hum now turns those into the word as well.

## [1.0.62] - 2026-12-23
- **SpeakType is now called Hum.** It's the same app with a new name and icon. Your dictations, shortcuts and settings are still here. Hum shows a short message about it until you close it.

## [1.0.61] - 2026-12-23
- **SpeakType is now called Hum.** It's the same app with a new name and icon. Your dictations, shortcuts and settings are still here. Hum tells you once, the first time it opens after this update.
- The new name message and the update window open in the middle of the screen.

## [1.0.60] - 2026-12-23
- **SpeakType is now called Hum.** It's the same app with a new name and icon. Your dictations, shortcuts and settings are still here. Hum tells you once, the first time it opens after this update.

## [1.0.59] - 2026-12-23
- **Spell a word and Hum gets it right.** Say "Patty, P-A-T-I" and Hum writes "Pati", without the letters. It works in your dictations with writing polish on or off. The same name elsewhere in the dictation is corrected too.

## [1.0.58] - 2026-12-21
- **The recorder moves when you talk quietly.** The waveform now follows your voice against the room you are in. Before, a soft voice or a low microphone volume could leave it standing still while Hum was recording. The meeting recorder does the same.

## [1.0.57] - 2026-12-15
- Hum now adds a short note when you dictate into T3 Code to flag possible transcription errors. Turn it off in Settings › General. Your saved transcripts stay unchanged.

## [1.0.56] - 2026-12-14
- **Updates can install themselves.** Turn on "Install automatically" under Settings › Updates, or in the update window. Hum downloads the update and restarts when you're not using your Mac, never during a dictation or meeting.
- **New update window.** Cleaner layout that matches the rest of Hum, with readable release notes and no jump when the download starts.

## [1.0.54] - 2026-12-12
- Chat editors that accept a paste without exposing their text now get a brief saved notice with Copy. Hum still warns if it could not paste or had to skip automatic Return.

## [1.0.53] - 2026-12-12
- A malformed response or HTTP 408 now stops after two quick retries. Background retries for network outages no longer start their own retry loops.
- Hum checks the selected provider and model before each upload attempt. A failed copy in the menu bar returns to the saved preview.

## [1.0.52] - 2026-12-12
- Dictations now update in place as soon as the text is saved. Copy stays available while Hum polishes the text.
- The Dashboard shows when transcription is still running, when Hum will retry and why a recording failed. Retry directly from the recording.
- Hum retries temporary timeouts and malformed responses. If an app cannot confirm a paste, the recorder offers Copy instead of showing a checkmark or sending the text twice.

## [1.0.51] - 2026-12-10
- **Meetings page.** Your recorded meetings get their own page: upcoming meetings from the calendars on this Mac, past meetings by day, folders and search. "Join and record" opens the call and starts recording.
- **Meeting page.** Summary, transcript and your own notes for each meeting. Rename it, move it to a folder, export it as Markdown, or delete it.
- **Summaries with Ollama.** "Write summary" now works with a local Ollama model too, including long meetings.
- **Next meeting on the Dashboard**, when one starts within 12 hours. Calendar access is asked only when you choose it, and shows under Settings › Permissions.

## [1.0.50] - 2026-12-08
- **Shorter setup.** The welcome screen is gone; setup starts at allowing microphone and accessibility. Three steps, each skippable.
- **No cloud checkbox.** Picking Cloud and adding a key is enough. A short line says where your audio goes, with a link to that company's privacy policy.

## [1.0.49] - 2026-12-07
- **Blue for on/off.** Switches, checkboxes and radio buttons are blue again, so a setting that is on stands out. Buttons stay black or white.
- **Bigger tabs and sidebar.** Pill tabs (Hold / Toggle, Week / Month / Year, On this Mac / Cloud) and sidebar items are taller with larger text.
- **One-colour window.** The separate title bar is gone: the sidebar runs to the top and the traffic lights sit on it, like Things or Linear.
- **New setup.** Four short steps, every one skippable: welcome, allow microphone and accessibility, choose on this Mac (download the model) or cloud (paste an API key, checked right away), then try a dictation in a box and see it work.

## [1.0.48] - 2026-12-03
- **New look.** Hum now follows the E&W design system: Inter text, small monospace labels, soft grey boxes holding white panels, black (light) or white (dark) pill buttons, pill tabs and filled fields, and the content on a rounded panel beside a grey sidebar. No blue accent anymore. Light and dark mode both updated.

## [1.0.47] - 2026-12-03
- **Several spoken languages.** Settings → Spoken language now lets you tick every language you speak (search included). Hum listens for those and picks the one you speak each time. "Swedish + English" moves over by itself.

## [1.0.43] - 2026-12-01
- **One API key per company.** Add keys for OpenAI, Anthropic (Claude), Google Gemini, OpenRouter or Groq once, and Hum uses each key for everything that company can do. Keys are checked when you save them.
- **New AI Models page:** a strip at the top shows what runs your dictation right now, every model has its logo plus quality, speed and price, and companies without a key fold away. Speech to text, polish and keys moved here from Settings.
- **New choices:** Gemini for speech to text, and Claude, GPT and Gemini directly for polish.
- **Dock:** Hum shows in the Dock by default again. "Run in background" in Settings still hides it.

## [1.0.42] - 2026-12-01
- **Download is now called Hum.dmg** (was SpeakType.dmg). The app inside is unchanged.

## [1.0.41] - 2026-11-29
- **Send after dictation:** new setting under Shortcuts. "When I say “send”": end with "send", "enter" or "skicka" and Hum removes the word, pastes and presses Return. Saying only the word sends what is already typed. "Always" presses Return after every paste. Off by default.

## [1.0.40] - 2026-11-25
- **App icon:** no grey frame around the icon on macOS 26.

## [1.0.39] - 2026-11-25
- **New name: Hum.** New minimal icon (four rounded bars). On update, SpeakType.app in Applications is renamed to Hum.app and keeps its place in the Dock.
- **History and Dashboard no longer freeze** when scrolling, and dictation waits less for cleanup.
- **Meeting recording:** a shortcut records you and the Mac's sound together, then transcribes the meeting.
- **Settings:** calmer layout, the OpenRouter key is asked for once, times read like "3h 28m".

## [1.0.38] - 2026-11-24
- **macOS, recorder:** Hovering the pill while you speak shows a grey X (cancel, same as Esc: nothing is pasted and the audio stays in History) and a white checkmark (finish and paste), like Wispr Flow. The language button is gone from the pill; pick the language in Settings. The pill now shows its own dark tooltips above it ("Cancel", "Finish and paste", what it is working on), because macOS never showed tooltips there.

## [1.0.37] - 2026-11-24
- **macOS:** The standard title bar supports native window dragging, tiling, double-click actions, and full screen.
- **Dictation:** Finished audio is saved locally before transcription. Escape stops insertion and keeps audio in History. If text is ready, the recorder offers Copy. Temporary cloud errors are retried when online and update the original History entry.
- **Updates:** SpeakType checks when it starts and while it runs in the background. Installation starts when you approve it. A manual check reports when you are up to date or when the check fails.

## [1.0.36] - 2026-11-24
- **macOS, recorder:** New small pill at the bottom center, like Wispr Flow: a live waveform while you speak, stop and language when you hover, soft dots while the text is written, and a checkmark once it is inserted. Errors are orange; notes stay neutral and wrap to two lines. Smooth fades and size changes; clicks around the pill pass through to the app below.
- **macOS, memory:** The on-device Whisper model is never preloaded and never pinned. It loads when you start dictating (while you speak) and is released after 2 minutes idle, or 30 seconds when memory is tight. Opening the dashboard or file view no longer loads it. Cloud transcription never loads it. Old unused audio chunk files are deleted.
- **macOS, local model:** New recommended model Whisper Large v3 Turbo Compact (632 MB): about a third of the memory of the full Turbo (~0.4 GB vs ~1.3 GB measured). Model compilation runs once, not on every load. Silent recordings are skipped as "No speech detected" (audio kept in History) instead of becoming "Thank you.", and local decoding skips silent stretches.
- **macOS, speed:** Cloud uploads are compressed (~8× smaller); GPT Transcribe answered in about 0.9 s instead of 2.5 s on the same clips. A model that rejects the compressed file gets the WAV.
- **macOS, cleanup:** Catalog refreshed: Claude Haiku 5.5 (default), DeepSeek V4.1 Flash, GPT-6 Luna, MiniMax M3.1 Flash, Gemini 3.5 Flash Lite. Retired models move to the default once. Reasoning is off for every cleanup model.
- **macOS, cloud transcription:** Added AssemblyAI Universal-3.6 Pro, ElevenLabs Scribe v2 and Voxtral Mini Transcribe 3. GPT Transcribe stays recommended.

## [1.0.35] - 2026-11-24
- **macOS:** GPT Transcribe can use a personal dictionary and a Swedish + English language hint. Claude Haiku 5.5 is the default for cloud text cleanup.
- **macOS:** Full Whisper Large v3 is available to download for on-device dictation.

## [1.0.34] - 2026-11-24
- **macOS, design:** Calmer, less cluttered app. Every screen is one centered column with a quieter title. Lists are one card with thin dividers instead of a box per item, and cards are flat (no shadows). Dashboard shows one row of stats with this week's bars; recent items keep Copy and Play quietly on the right. Settings is a single column with switches instead of checkboxes, and dropdowns no longer show two arrows. History rows open in place without jumping. Narrower sidebar. Fix: the Transcribe Audio screen no longer shows up blank.

## [1.0.32] - 2026-11-23
- **macOS:** Removed blue selection outlines. Focus rings appear during keyboard navigation and hide when you return to the mouse or trackpad.

## [1.0.31] - 2026-10-24
- **Web:** New marketing site in English and Swedish: home with an interactive dictation demo (pick a writing style), privacy, cleanup and customization sections, pricing (Free, Pro $6/mo or $48/yr, Lifetime $89), a Wispr Flow comparison page, and a restyled downloads page. Warm paper palette and Inter, after the 8pixel marketing site. Paid buttons use Polar checkout links from env and fall back to the free download until those exist. Adds sitemap, robots and hreflang.
- **macOS, reliability:** A failed transcription no longer deletes the recording. It is saved in History as "Transcription failed" with a Retry button. A quick tap during mic start-up now stops instead of recording on. Auto-paste restores the user's previous clipboard (never a password-manager copy) and marks its own write as transient. Without Accessibility the recorder says "Copied. Press ⌘V to paste." instead of failing silently. A new press replaces an on-screen message instead of being ignored. The mic no longer stays on after a start error. Escape only cancels while recording. The Fn hotkey works as soon as Accessibility is granted. History keeps line breaks from polished text. A press ignored during transcription can no longer change the paste target. Cloud transcription retries twice on timeouts, 429 and 5xx. Transcripts are no longer written to `/tmp/speaktype_debug.log`.
- **macOS, speed:** No fixed 0.5 s wait before pasting when the target app is already in front. The fixed 0.3 s mic warm-up sleep is replaced by waiting for the first audio buffer, which is kept, so first words are not clipped; 150 ms of audio is kept after release. Paste happens before History is saved, and saving runs off the main thread. Routing is computed once per recording.
- **macOS, menu bar:** "Paste Last Transcript". Dashboard Play button works. Empty states name the hotkey actually set. Local dictation stays unlimited after the trial.
- **Docs:** Wispr Flow research and the plan to win its users (`docs/strategy/`).

## [1.0.30] - 2026-08-30
- **Reliability:** Recording now starts only after microphone permission, capture, and the WAV writer are ready. Cloud-only ignores stale offline hints, shows the real provider error, and treats an empty successful STT response as no speech. Cancellation cannot save or paste late output. Ollama controls stay hidden for cloud cleanup. History cleanup removes audio files but keeps usage statistics.
- **macOS, release:** Release scripts use Apple Team `XDBG7P4V96` consistently.
- **macOS, recorder:** Duplicate stop signals are coalesced so only one audio finalization and transcription can run for a recording.
- **macOS, cloud transcription:** Cloud only no longer starts or falls back to a local Whisper model. The recorder closes immediately when cancelled, including during warm-up and transcription.
- **macOS, transcription:** OpenRouter can now transcribe with the same API key used for writing polish. The recommended model is `openai/gpt-transcribe`. The recorder no longer shows a stale Accessibility warning before every recording; paste still uses a live permission check.
- **Web (resilience):** `resolveLatestMacDownloadHref` wraps GitHub `releases/latest` fetch + JSON parse in try/catch with `console.error` and falls back to `LATEST_DMG_DOWNLOAD_URL`; non-OK responses log response body. `/downloads` wraps the resolver in try/catch so SSR never fails on API/network errors (`github-releases.ts`, `downloads/page.tsx`).
- **macOS — Ollama catalog:** Model selection compares whitespace-trimmed tags on both sides; after a successful `pullModel`, selection and pull UI clear immediately, and a separate refresh of `installedModelNames` can fail without undoing the pull (logs + optimistic `installedNames` append) (`OllamaRecommendedModelsView.swift`).
- **macOS — Writing polish:** Optional pass after Whisper via **Ollama** (`/api/chat`, `/api/pull` streaming) with default model **`qwen3.5:2b`** at `http://127.0.0.1:11434`. **Curated catalog** (Qwen 3.5 0.8B–9B, Ministral 3 · 3B, Nemotron 3 Nano 4B, Gemma 4 E2B/E4B): one-tap download + “Use” in **Settings** (`WritingPolishSettingsSection` + `OllamaRecommendedModelsView`) and **Onboarding** (`OnboardingPolishModelPage`). Presets, filler toggle, temperature, Ollama ping; raw transcript if unreachable/errors. Files: `OllamaPolishClient.swift`, `OllamaRecommendedModels.swift`, `WritingPolishService.swift`, `WritingPolishModels.swift`, `TranscriptionFinalizer.swift`, tests, `project.pbxproj` (removed `FoundationModels`).
- **Web:** Minimal Next.js site—hero, features, footer; **direct latest DMG** via `releases/latest/download`; **`/downloads`** lists all releases (API); benefit-led copy; larger, slower hero motion; env: `NEXT_PUBLIC_GITHUB_*`, optional `GITHUB_TOKEN`, `NEXT_PUBLIC_DMG_FILENAME` / `NEXT_PUBLIC_LATEST_DMG_URL`.
- **Release scripts:** `create-release.sh` writes `dist/SpeakType.dmg`; `deploy-release.sh` uploads **versioned DMG + `SpeakType.dmg`** for a stable `releases/latest/download/SpeakType.dmg` URL; `release.sh` uploads **only** the versioned notarized DMG (no duplicate identical asset). The site resolves the latest `.dmg` via the GitHub API when no `NEXT_PUBLIC_LATEST_DMG_URL` is set (`RELEASE.md` updated).
- **Updates (macOS):** `GitHubUpdatesRepository` in Info.plist + `UpdateConfiguration`; checks use your repo; silent launch checks show the update window on the reminder schedule; single update window de-dupe; GitHub release `body` optional in JSON; Settings → “Browse all releases…” opens GitHub.
- **Polish:** Mini recorder panel comment matches 300pt width; `Color.appGraphite` replaces misleading `appRed` (deprecated alias); pointer cursor modifiers balance `NSCursor` on disable/disappear (click-action modifier, onboarding buttons, sidebar rows); settings device list shows **Active** only while recording on the selected input (`SettingsView`, `AudioInputView`).
- **UX (macOS):** Pointing-hand cursor on interactive controls — `ClickActionPointerCursorModifier` / `.clickActionPointerCursor()`, wired through `STPlainButtonStyle` and primary/secondary/ghost styles; applied to menus, toggle rows, device rows, update sheet checkbox, and the transcribe drop zone (`View+Extensions.swift`, `ColorSystem.swift`, settings/mini-recorder/update/transcribe views).
- **Settings:** Single scrollable screen — General, Audio, and Permissions are stacked in one view (tab bar removed) (`SettingsView.swift`).
- **UI refresh (macOS):** Neutral grayscale system replaces lavender/purple selection tints; cards and settings use **liquid-glass** stacks (`.ultraThinMaterial` + neutral tint + soft strokes). Controls are **pill-shaped** with clearer active states (custom recording-mode picker, tab chips, radios). Typography tightened via `.stCompactUI()` on key settings copy. Touches: ColorSystem, Constants, Theme, Sidebar, Settings, Dashboard, AIModels, ModelRow, AudioInputView, MiniRecorderView, Onboarding, ProFeatureGate, AmbientBackground, View+Extensions, Typography, AppColors.
- **Mini recorder:** The floating bar’s red control now reliably stops recording in toggle mode (uses `AudioRecordingService.isRecording`, not only local SwiftUI state), shows a clear **Stop** label, and uses a proper button + tooltip. Panel width adjusted to fit the label (MiniRecorderView, MiniRecorderWindowController).
- **Onboarding / models:** New step downloads the RAM-recommended Whisper model before finishing setup; default selection stays in sync with on-disk models so the hotkey flow no longer shows “No model selected” when files already exist. Startup preloads WhisperKit after a disk scan for faster first transcription (SelectedModelPreference, ModelDownloadService, AppDelegate, OnboardingView, MiniRecorderView, AIModelsView, DashboardView).

## [1.0.29] - 2026-03-24
- **Distribution:** GitHub release [v1.0.29](https://github.com/Ludvig-Hedin/speaktype/releases/tag/v1.0.29) includes `SpeakType.dmg` built locally (**not Apple-notarized** — Gatekeeper may prompt). This was a temporary exception; releases produced with `scripts/release.sh` are Developer ID–signed, **notarized**, and stapled before upload, and future tagged releases are intended to follow that path.

## [1.0.28] - 2026-03-22
- 

## [1.0.27] - 2026-03-22
- 

## [1.0.25] - 2026-03-21
- 

## [1.0.24] - 2026-03-12
- 

## [1.0.23] - 2026-02-27
- 

## [1.0.22] - 2026-02-27
- 

## [1.0.21] - 2026-02-17
- 

## [1.0.20] - 2026-02-17
- 

## [1.0.19] - 2026-02-16
- 

## [1.0.18] - 2026-02-16
- 

## [1.0.17] - 2026-02-16
- 

## [1.0.16] - 2026-02-15
- 

## [1.0.15] - 2026-02-15
- 

## [1.0.14] - 2026-02-15
- 

## [1.0.13] - 2026-02-15
- 

## [1.0.12] - 2026-02-15
- 

## [1.0.11] - 2026-02-15
- 

## [1.0.10] - 2026-02-14
- 

## [1.0.7] - 2026-02-03
- 

## [1.0.6] - 2026-02-03
- 

## [1.0.5] - 2026-01-27
- 
