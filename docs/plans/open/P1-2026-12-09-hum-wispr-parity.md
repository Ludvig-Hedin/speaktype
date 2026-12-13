---
stage: accepted
priority: P1
owner:
created: 2026-12-09
artifact: docs/plans/assets/P1-2026-12-09-hum-wispr-parity.html
reviewed: 2026-12-09 by two fresh Opus 5.5 reviewers (product, engineering); findings folded in
---

# Hum: what Wispr Flow does that matters, plus a notetaker

Hum gets the Wispr Flow features people actually use, in Hum's own look, and a
meeting notetaker that works on the Mac (free) and in the cloud (Hum Pro). Hum
keeps everything Wispr does not have.

- Wispr reference: `output/wispr-flow-reference-2026-12-09/` (local only, real account data).
- Prototype: `docs/plans/assets/P1-2026-12-09-hum-wispr-parity-proto.html`;
  screenshots in `output/plan-wispr-parity-2026-12-09/`.
- Cloud engine source: the owner's own meetings app (Next + Convex +
  Recall.ai). None of its branding carries over.

## Owner decisions

- 2026-12-09: Leave out Scratchpad and Transforms. Keep Hum's extras and Hum's style.
- 2026-12-09: A notetaker on the Mac and in the cloud. The cloud notetaker (a bot
  that joins calls) is part of Hum Pro.
- 2026-12-09: The meetings app's engine may be folded in, without its branding.
- 2026-12-10: One cloud bot hour uses two of Pro's 15 hours (up to 7.5 bot hours a month).
- 2026-12-10: Cloud recordings are kept 90 days; transcripts and summaries until the user deletes them.

## Progress

- 2026-12-10, **v1.0.51 released** (GitHub, this Mac, Mac mini): slice 1a. Meetings
  page (Upcoming from macOS Calendar, Past, Folders, search), meeting page (Summary,
  Transcript, My notes, rename, move, export, delete), Ollama summaries, Dashboard
  "Next meeting", Calendar row in Permissions. Reviewed by fresh Opus 5.5 code and
  visual reviewers; 133 unit tests; real prefs byte-identical before/after tests.
  Not checked by hand (needs the visible app): the calendar prompt, a real Join and
  record, notes saving on quit, a long Ollama summary.
- Next: slice 1b. Call detection with "Ask me / Record / Do nothing", reminder before
  meetings, menu bar countdown, dictation during a meeting, Settings › Meetings.

## 1. Summary

| | |
|---|---|
| What | A Meetings page for the meetings Hum already records, Dictionary and Snippets pages, a writing style per app with undo, better History and Statistics, and a cloud bot for Hum Pro. |
| Why now | Hum dictation is stable (v1.0.50). Hum already records meetings, but they sit as plain rows in History with no calendar, notes or summary. Dictionary, snippets and per-app style are Wispr's most visible pages, and Hum has only a 30-word box. |
| Effort | Phase 1 (Mac, 6 slices): about 2 weeks of agent work, one release per slice. Phase 2 (cloud bot): about 2 weeks after Hum Pro accounts ship, plus outside waits: Google calendar approval (days to weeks) and a data agreement with Recall. |
| The ask | Answered 2026-12-10: a bot hour uses two Pro hours; recordings kept 90 days. |

## 2. Keep (Hum has, Wispr does not)

Local and offline models, own keys and Ollama, Automatic mode, transcribe an
audio or video file (polish, summary, Markdown export), mic watchdog and "Can't
hear you", crash recovery and History retry, Send after dictation ("press enter"
and "tryck enter" already work), several spoken languages, the menu bar
dashboard, AI Models page, no account needed.

## 3. What I assumed (riskiest first)

1. **Cloud meeting hours are expensive.** A bot hour costs $0.65 to $0.76; a Hum
   Cloud dictation hour $0.32. Decided: one bot hour uses two of Pro's 15 hours.
2. **Cloud recordings are kept 90 days (decided), transcripts and summaries until
   deleted.** Recall storage is free for 7 days, then $0.05 per hour per month.
3. **The Mac notetaker stays free** and uses the same engine as dictation. On Hum
   Cloud, one meeting hour uses one Pro hour (the mixed track, transcribed once).
4. **Mac transcripts have no speaker names in phase 1.** The mic picks up the
   other people through the speakers, so "You" and "Others" by track is not
   reliable yet. Names come from the cloud bot. A later slice adds timestamped,
   per-track transcripts.
5. **Calendar on the Mac reads macOS Calendar**, so Google and Outlook calendars
   already added to the Mac work with no sign-in. The bot needs its own Google
   Calendar connection.
6. **When a call starts, Hum asks** ("Call detected · Record / Not now"), like
   Wispr's default. "Record" automatically is an option. Only call apps count
   (Zoom, Teams, FaceTime, Meet in a browser), not any app that uses the mic.
7. **Dictation works during a meeting.** Today a meeting blocks it. Dictated
   text is kept out of the meeting notes.
8. **Sidebar:** new Meetings, Dictionary, Snippets and Style pages. Statistics
   keeps its name. History, Transcribe Audio and AI Models stay.
9. **Cleanup levels:** None (no cleanup), Light (fixes fillers and grammar, same
   tone everywhere), Medium (Light plus the app's tone). Hum's tones stay (Clean,
   Professional, Casual, Message, Bullet list) and work in every language.
   Existing users: polish on becomes Medium, off becomes None.
10. **Snippets fire only when the whole dictation is the cue.** Saying "booking
    link" inside a sentence types the words, not the link.
11. **The bot is called "Hum Notetaker"** and joins by the rule "Only when I turn
    Record on" by default. Google Meet first; Zoom and Teams later.
12. **No teams.** Shared dictionary, leaderboard, invites and referrals are left
    out. Sharing is one link per meeting.

## 4. Gap list

| Area | Wispr Flow | Hum today | Slice |
|---|---|---|---|
| Meetings page | Upcoming from calendar, past notes, folders, search, preview | Meetings are History rows | 1 |
| Before a meeting | Reminder, menu bar countdown, "Join + start" | Meeting shortcut only | 1 |
| Call detection | Detects calls, asks or starts, max length | Manual start | 1 |
| During and after | Own notes, summary | Pill with level and clock; summary only for file transcripts | 1 |
| Dictionary | Words and "misspelling → correct", search, sort, edit, import CSV | 30-word box in AI Models | 2 |
| Snippets | Say a cue, get saved text; import | None | 3 |
| Style | Tone per app group | One global polish tone | 4 |
| Cleanup level and undo | None / Light / Medium, "Undo AI edit" | Polish on/off; raw text saved, not offered | 4 |
| History | Search, undo AI edit | Copy, retry, delete; no search | 5 |
| Statistics | WPM, streak, heatmap, use per app group | Words and counts per period | 5 |
| Data | Export all, delete all | Clear history | 5 |
| Sound | Mute audio while dictating | None | 6 |
| Backtrack | "No wait, Tuesday" keeps the correction | None | 6 |
| Cloud bot | Not in Wispr | None; the meetings app has it | 7 |
| MCP | Notes over MCP | None; the meetings app has it | 7 |

Later, not in phase 1 or 2: live transcript during a meeting, speaker names on
the Mac, Ask about your meetings, Command Mode (edit selected text by voice),
context awareness (reading names on screen), stacked messages, pause music
instead of mute, Zoom and Teams for the bot, iPhone meeting recorder.

## 5. What changes

| What | Where | Why |
|---|---|---|
| Meetings page, calendar, call detection | new `Views/Screens/Meetings/*`, `Services/CalendarService.swift`, `Services/CallDetector.swift`, `Services/MeetingStore.swift`; `MeetingRecorder.swift`, `DashboardView.swift`, `MenuBarDashboardView.swift`, `SidebarView.swift` | Gives recorded meetings a home, plus calendar and notes. |
| Calendar and notification permission | `speaktype.entitlements`, `Info.plist`, `PermissionService.swift`, onboarding permissions | EventKit needs the calendars entitlement and usage text, or macOS kills the app. |
| Dictionary | new `Services/DictionaryStore.swift`, `Views/Screens/Dictionary/*`; `DictationHints.swift`, `AIModelsView.swift`, `MiniRecorderView.swift`, `HistoryService.swift` (retry path) | Entries with corrections, applied in live dictation and History retry. |
| Snippets | new `Services/SnippetStore.swift`, `Views/Screens/Snippets/*`; same pipeline points | Cue to saved text. |
| Style per app, levels | new `Services/AppStyleRouter.swift`, `Views/Screens/Style/*`; `WritingPolishModels.swift`, `WritingPolishService.swift`, `RemoteCleanupClient.swift`, `TranscriptionFinalizer.swift` | Tone per app, sent to local and cloud cleanup alike. |
| History, Statistics, data | `HistoryService.swift` (`HistoryItem`, `HistoryStatsEntry`), `HistoryView.swift`, `StatisticsView.swift`, `SettingsView.swift` | Search, "Use original", WPM, streak, heatmap, export/delete. |
| Mute, backtrack | new `Services/OutputMute.swift`; cleanup prompts | Sound and correction rules. |
| Hum Pro sync contract | `P1-2026-12-08-hum-pro-accounts-sync-iphone.md` section 11 | Dictionary entries now carry a correction and a star; style settings replace `polishEnabled`/`polishStyle`. |
| Cloud bot | `backend/convex/` from Hum Pro plus ported meetings modules; Meetings page cloud rows; Settings Connections and Agents; `site/m/` share page | Bot, Google Calendar, share links, MCP. |

## 6. What it costs

Phase 1: **nothing new**. Mac meetings on Hum Cloud count one for one against
Pro's 15 hours ($0.32 an hour); summaries cost under a cent each.

Phase 2, per Pro user per month. Bot hour: Recall $0.50 recording plus $0.15
transcription, or $0.26 if Swedish needs Deepgram, so $0.65 to $0.76. Storage is free for 7 days, then $0.05 per hour per month. Polar fee $0.90 on monthly ($8),
about $0.34 on yearly ($6 a month).

| Rule | Max bot hours | Bot cost | Left, monthly | Left, yearly |
|---|---|---|---|---|
| 1 bot hour = 1 Pro hour | 15 | $9.75 to $11.40 | −$2.65 to −$4.30 | −$4.09 to −$5.74 |
| **1 bot hour = 2 Pro hours** | 7.5 | $4.88 to $5.70 | $1.40 to $2.22 | −$0.04 to $0.78 |
| 1 bot hour = 3 Pro hours | 5 | $3.25 to $3.80 | $3.30 to $3.85 | $1.86 to $2.41 |

Worst case means a user who fills every hour with meetings; most will not.
Decided rule: two Pro hours per bot hour. Decided retention: 90 days. At 7.5 bot
hours a month that keeps about 21 hours stored past the free week, about $1.04 a
month, so the worst case is $0.36 to $1.18 left on monthly and $0.26 to $1.08
lost on yearly. Watch real usage after launch.

Fixed: Recall account for Hum (pay as you go), Hum's own Google OAuth app (free,
needs the Hum domain already approved, a privacy policy and a demo video for
Google's review), a data agreement with Recall (free, paperwork).

## 7. What could go wrong

| Risk | What we do |
|---|---|
| Losing saved history when new fields are added | Every new field optional; group and speaker stored as plain strings; a decode test against real v1.0.50 data before release; meeting notes and transcripts in files, not the history blob. |
| Recording people without consent | First Mac recording shows a one-time reminder; Consent reminder setting; the bot posts a chat notice; share links are off until turned on per meeting. |
| Google review delays the bot | Mac calendar ships first with no Google step; the bot can also join by pasting a link. |
| Corrections change words the user meant | Whole words only; "Use original" restores the raw text. |
| A tone rewrite gets thrown away by Hum's safety checks | Each tone gets its own limits; tests per tone. |
| Mute leaves the Mac silent after a crash | Save the previous state; restore at launch; skip outputs that cannot mute. |

## 8. How it is built

Each slice is its own release (SpeakType rule: commit, signed and notarized DMG,
GitHub release, reinstall, Mac mini too). Each slice ships tests in
`speaktypeTests` with `AppStorageIsolation` and its own `UserDefaults` suite for
settings (never real data), and before/after screenshots via
`DebugSnapshotRenderer` (`-uiSnapshotDir`), light and dark. Blocking work
(EventKit queries, CoreAudio polling, mute) runs in `Task.detached`, never on
the main actor.

### Phase 1, Mac

**Slice 1. Meetings page.** (Hum already records meetings.)
- `MeetingStore`: meetings stay History items (`isMeeting`); new optional fields
  `title`, `calendarEventID`, `attendees`, `folderID`. Notes and summary live as
  files in the meeting's folder next to `mic*.caf`/`system*.caf`.
- `CalendarService`: EventKit read only, next 7 days, events with a video link or
  other attendees. Entitlement `com.apple.security.personal-information.calendars`,
  `NSCalendarsFullAccessUsageDescription`. Permission asked when Meetings opens.
- `CallDetector`: ported from the meetings app's room recorder plus a check that a
  known call app (or a browser on a Meet/Zoom/Teams page) is the mic user. Needs
  macOS 14.2 audio process APIs; on 14.0 and 14.1 the row is hidden.
- "When a call starts": Ask me (default) / Record / Do nothing. Ask me posts a
  notification with Record (notification permission asked then). Max length
  default 2 h; stops 45 s after the call ends.
- Dictation during a meeting allowed; `MeetingRecorder` stops blocking it and
  marks the dictation's time range so it is left out of the meeting text.
- Page: Upcoming (Join and record opens the link and starts recording), Past by
  day with Mac/Cloud badge, Folders, search. Meeting page: Summary, Transcript
  (plain, minute stamps), My notes (in the main window). Menu: Copy, Export
  Markdown, Retry transcript, Delete.
- Reminder before meetings (default 1 min), optional menu bar countdown,
  Dashboard "Next meeting" card.
- Summary reuses the file-transcript summary; add an Ollama path
  (`summarizeTranscript` throws `missingKey` for Ollama today).
- Proof: detector and store tests, a decode test with v1.0.50 history, snapshots
  of empty, calendar not allowed, upcoming, past, call detected, meeting page,
  processing, failed.

**Slice 2. Dictionary.**
- `DictionaryEntry { id, word, misspellings: [String]?, starred, addedAt, source }`
  in a JSON file. One-time migration from `dictationDictionary`; the old key stays
  readable for one release so a downgrade keeps words.
- Engine hint: starred first, then newest, within `DictationHints`' byte cap.
- Corrections: whole words, case kept, run in `MiniRecorderView`'s dictation steps
  after send-word removal and before finalize, and in History retry. Not inside
  `TranscriptionFinalizer` (it returns early when polish is off).
- Page: search, sort (Starred first, Newest, Oldest, A–Z), Add word with "Correct a
  misspelling", edit, delete with Undo, import and export CSV. AI Models shows
  "Dictionary · 42 words ›".
- Proof: correction tests (whole word, å ä ö, case), migration, import.

**Slice 3. Snippets.**
- `Snippet { id, cue, text, addedAt }`; fires when the whole dictation, without
  punctuation and case, equals a cue. Cleanup skipped. Plain multi-line text,
  4000 characters. Import and export JSON.
- Proof: match and no-match tests.

**Slice 4. Style per app, cleanup level, undo.**
- Front app is already captured at recording start
  (`MiniRecorderWindowController.swift:41`); save its bundle ID as a string on
  `HistoryItem` and `HistoryStatsEntry` (both optional).
- `AppStyleRouter`: four groups with default apps, user can add apps. Group
  worked out when read, not stored.
- Cloud cleanup gets the tone (today `RemoteCleanupClient` sends one fixed
  prompt). Word-overlap and "assistant voice" checks get limits per tone, so
  Professional and Bullet list are not thrown away.
- "Use original" in History swaps in `rawTranscript` and copies it.
- Proof: router tests, prompt tests per tone, guard tests, snapshots.

**Slice 5. History search, Statistics, data.**
- History: search, filters All / Dictations / Meetings / Failed.
- Statistics: words, words per minute (dictations only), day streak, longest
  streak, month heatmap, words per app group (from slice 4 onwards; older items
  count as Other).
- Settings Data: Export everything (zip of JSON and audio), Delete everything
  with confirmation.
- Proof: metric tests on fixed data.

**Slice 6. Mute and backtrack.**
- Mute output while dictating; restore after, and at launch if Hum crashed.
- Backtrack rule in Light and Medium prompts, checked by tests.

### Phase 2, cloud notetaker (Hum Pro)

**Slice 7.** Needs Hum Pro phase 1 (account, Convex, Polar, domain).
- Port into `backend/convex/`: calendar (Recall Calendar V2 + Hum Google OAuth),
  scheduling, bots, ingest, summary, shares, tokens, agent and MCP route.
- Make it per user: `userId` on meetings, segments and participants; dedup key
  includes the user (two Hum users in one call get separate bots and rows); owner
  check in every query including `agent.getMeeting` and `searchSegments`; drop
  the global settings row, the "internal" join rule, the team password, admin
  settings, Sana import and room recorder.
- Mac app reads through HTTP actions with the Pro device token (Hum Pro design).
- Usage: `botSeconds` on the usage record, counted from join to leave, rounded up
  to the minute, at the rate the owner picks. When hours run out, scheduled bots
  are cancelled and the user is told once.
- Recordings deleted at Recall after 90 days (owner, 2026-12-10); transcript
  and summary kept until the user deletes them. Account deletion removes
  meetings, recordings and calendar tokens.
- Mac app: Record switch per upcoming meeting, recording player beside the named
  transcript, Settings Connections (Google Calendar) and Agents (Claude Code and
  Codex config).
- Share page `site/m/<id>`, off until turned on per meeting.
- Pro Mac meetings sync their text (not audio) so they show with bot meetings.
- Outside steps: Recall data agreement, Google OAuth review, privacy policy
  listing Recall, Deepgram if used.
- Proof: the meetings app's convex-test suites adapted, plus ownership tests; fake
  Recall end to end; one real Meet call on the owner's account.

## 9. Not in this

- Scratchpad and Transforms (owner).
- Teams: shared dictionary and snippets, leaderboard, invites, referrals.
- Voice profile report, model ad popup, creator mode, LinkedIn, milestone
  notifications, enterprise plans.
- The "later" list in section 4.

## 10. Open questions

None. Both answered 2026-12-10 (see Owner decisions).
