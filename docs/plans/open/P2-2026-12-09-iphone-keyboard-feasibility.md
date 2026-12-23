# Hum iPhone keyboard feasibility

**Verdict: yes with an app hop, pending a real iPhone test.** The documented route is for the user to open Hum, start an explicit recording in the app, and manually return to the text field. The keyboard can insert text there while the app handles the microphone. The app hop may cost more than it saves for short messages. Hum could earn those extra steps with better cleanup, names and vocabulary, and fewer edits on longer dictations. This spike returns a fixed sentence, so it cannot establish a quality advantage.

This follows [section 11 of the Hum Pro plan](P1-2026-12-08-hum-pro-accounts-sync-iphone.md#11-later-plans-in-brief). Sources checked December 9, 2026.

## What Apple allows

| Question | Finding |
| --- | --- |
| Can the extension record? | Apple's UIKit docs list microphone access among the keyboard sandbox restrictions. Full Access adds network and shared-container writes, with no documented microphone entitlement. Apple's extension guide explicitly rules out keyboard microphone access. [Open access documentation](https://developer.apple.com/documentation/uikit/configuring-open-access-for-a-custom-keyboard) · [Custom keyboard guide](https://developer.apple.com/library/archive/documentation/General/Conceptual/ExtensibilityPG/CustomKeyboard.html) |
| Can a keyboard button open Hum? | Rule 4.4.1 forbids keyboards from launching any app besides Settings. Apple documents Today and iMessage as the iOS extension points that support `NSExtensionContext.open`. Hum's flow uses the user's normal app switch, with no automatic return. [App Review §4.4](https://developer.apple.com/app-store/review/guidelines/#extensions) · [NSExtensionContext.open](https://developer.apple.com/documentation/foundation/nsextensioncontext/open(_:completionhandler:)) |
| Can the app record in the background? | Apple's audio guide describes background continuation of an active recording. The app declares `UIBackgroundModes = audio` and starts AVAudioRecorder while foregrounded. App Groups share the request and result. Darwin notifications tell the running process to read the shared state. Darwin delivery needs a running run loop and gives no general-purpose way to start or resume a suspended app. [Audio guide](https://developer.apple.com/library/archive/documentation/Audio/Conceptual/AudioSessionProgrammingGuide/AudioGuidelinesByAppType/AudioGuidelinesByAppType.html) · [App Groups](https://developer.apple.com/documentation/xcode/configuring-app-groups) · [Darwin notifications](https://developer.apple.com/documentation/corefoundation/cfnotificationcentergetdarwinnotifycenter()) · [Background lifecycle](https://developer.apple.com/documentation/uikit/about-the-background-execution-sequence) |
| What does Full Access grant? | iOS makes the user opt in and warns that the keyboard can transmit what they type. Apple's current docs describe the shared group as readable by default, with writes requiring Full Access. Hum needs writes for the start and stop requests. The spike has no networking or access to surrounding typed text. [Apple's Full Access explanation](https://developer.apple.com/documentation/uikit/configuring-open-access-for-a-custom-keyboard) |
| Where does the keyboard work? | The host's current editable field receives text through `textDocumentProxy.insertText`. iOS uses the system keyboard for secure input and certain phone-pad fields. Apps can reject third-party keyboards altogether. [Creating a custom keyboard](https://developer.apple.com/documentation/uikit/creating-a-custom-keyboard) · [Custom keyboard limitations](https://developer.apple.com/library/archive/documentation/General/Conceptual/ExtensibilityPG/CustomKeyboard.html) |

## What competitors document

- **Wispr Flow.** Its December 6 iOS 26.4 help says in-place dictation is usual. With in-keyboard dictation disabled, Flow already running in the background, or Lockdown Mode active, it describes a hop to Flow and an attempted return. If return fails or Flow cannot identify the original app, the user can swipe back. Its recording help also says it can continue after the keyboard closes and keep the result in History if the user switches apps. Its wording describes the user experience. It does not identify which process records or which APIs it uses. [Adapting to iOS 26.4](https://docs.wisprflow.ai/articles/6269634092-adapting-to-ios-26-4) · [Microphone indicator and recording behavior](https://docs.wisprflow.ai/articles/3634682593-why-the-orange-dot-or-mic-indicator-stays-on-after-dictating-ios)
- **Superwhisper.** Its iPhone docs describe the keyboard, Full Access, microphone permission, and offline models. Developer release notes for 2.7.6 report manual switch-back on iOS 26.4 or later at the time. Later notes describe keyboard waveforms and a Toggle Recording intent. The current public setup page leaves the exact cold-start and return behavior unspecified. [Superwhisper iPhone](https://superwhisper.com/voice-to-text-iphone) · [Developer release notes on the App Store](https://apps.apple.com/fr/app/superwhisper/id6471464415)
- **Typeless.** It says its keyboard sometimes briefly opens the container to access the mic. It uses different mic icons to tell the user whether it expects an app hop. Its release notes describe an optional Picture in Picture mode for fewer switches. These are first-party product descriptions. Apple does not document PiP as a keyboard wake mechanism. [When app switching happens](https://www.typeless.com/help/release-notes/ios/when-does-app-switching-happen) · [Typeless iOS release notes](https://www.typeless.com/help/release-notes/ios)
- **Apple Dictation.** The system keyboard already keeps typing and dictation together, supports voice editing and punctuation, and processes many languages on-device. Apple also documents improved English spelling, punctuation and capitalization with iOS 27 on supported hardware. Compare Hum on the actual device and OS the user has. [Apple's iPhone Dictation guide](https://support.apple.com/en-gb/guide/iphone/iph2c0651d2/ios)

## Intended spike flow

1. Open Hum Spike, then add Hum Spike Keyboard under **Settings → General → Keyboard → Keyboards**. Enable **Allow Full Access** and accept the system warning.
2. Open a scratch text field in a second app, then open Hum Spike. Tap **Arm microphone** and allow microphone access on first use. The app starts a recording immediately and shows that the mic is on, with a 45-second cap.
3. Switch back to the scratch app manually, select Hum Spike Keyboard, and tap **Dictate**. This marks the start of the intended dictation within that recording. The keyboard waits for the app to acknowledge before showing **Stop dictation**.
4. Tap **Stop dictation**. The app stops capture and discards the temporary audio file. The result is always `This is a test dictation from Hum.` The keyboard inserts it once if the initiating field is still active. The app shows the time spent between start and stop.
5. The microphone turns off on stop, cancellation, interruption, or expiration. A finished session needs a new arm. Without Full Access, letter, space, delete and keyboard switching remain usable. After a cold start or timeout, the keyboard asks the user to open Hum Spike.

The prototype keeps the recorder alive by actually recording during the brief app switch. It records before the keyboard button, which makes the app's consent and indicator important. The intended dictation interval is measured against the recorder's audio clock. No part of the audio is sent for transcription in this spike. The keyboard uses a matching request ID and document ID to avoid inserting a late reply into a different field.

A production fallback with fewer review dependencies is foreground recording in Hum with an explicit copy action, then manual paste in the destination. With an active, approved recording session the keyboard handoff would avoid the copy and paste steps.

## App Review and privacy

- **4.4.1 and 2.5.1.** Keep typed input and a next-keyboard control usable offline and without Full Access. Avoid automatic launches from the keyboard, private APIs, responder-chain URL tricks, and attempts to discover and relaunch the prior host. Current competitor behavior does not establish approval for Hum. [App Review Guidelines](https://developer.apple.com/app-store/review/guidelines/)
- **2.5.4 and 2.5.14.** Background audio should support an actual, user-initiated recording. Disclose exactly when it starts, show a clear recording indication, and give the user a stop control. A reviewer could reject keeping the mic open between dictations to keep the app alive, even with no upload. The 45-second limit is a spike choice. A release needs a recording lifecycle that fits the review rule. [App Review Guidelines](https://developer.apple.com/app-store/review/guidelines/)
- **5.1.** Collect the speech needed for the requested dictation. Keep typed keys and surrounding text out of diagnostics and transcription. If a cloud model receives personal data, disclose where it goes and get the required explicit permission before sharing it with third-party AI. [App Review privacy rules](https://developer.apple.com/app-store/review/guidelines/#privacy)
- **3.1.3(b).** The multiplatform rule generally permits using features bought elsewhere when they are also available as in-app purchases. Treat any storefront-specific exceptions separately from keyboard feasibility. [App Review payments rules](https://developer.apple.com/app-store/review/guidelines/#payments)

## Verification and evidence

Generate the standalone Xcode project with `xcodegen generate --spec spikes/ios-keyboard/project.yml`. It defines one iPhone app and one keyboard extension. For a simulator build, use target `HumKeyboardSpike`, SDK `iphonesimulator`, and `CODE_SIGN_IDENTITY=-` for ad hoc signing. Setting the SDK explicitly lets Xcode build with the installed SDK even when no matching simulator destination appears. For an iPhone, the team must provision the same App Group in the two development-signed targets. The bundle identifiers and group are dedicated to this spike.

The Xcode 26.4 simulator SDK build passed. The signed bundle contains the keyboard extension, the app declares background audio, and both targets contain the simulated App Group entitlement.

The iOS 18.3 runtime and this spike's iPhone 16 appear in CoreSimulator. T3 listed only Android devices and returned `No ios devices were found on host local` after refreshing discovery. No simulator run or screenshots were possible through the Device panel. The paths below are reserved for the next run.

Evidence paths for the Device panel pass, relative to the repo root:

| Capture | Path |
| --- | --- |
| Recorder armed in Hum Spike | `output/ios-keyboard/01-armed.png` |
| Keyboard recording in the scratch app | `output/ios-keyboard/02-recording.png` |
| Fixed text inserted at the cursor | `output/ios-keyboard/03-inserted.png` |

A simulator pass would show the keyboard setup, ordinary typing and keyboard switching, and whether the two simulated processes can pass state and insert into a second app. Run the denied Full Access, expired session, field switch, and repeated start/stop cases with scratch data. A simulator can use the Mac's audio input. It cannot establish physical iPhone audio routing, mobile background behavior under load, battery impact, or App Review acceptance.

On a real iPhone, run the signed build on iOS 26.4 or 26.4.1 and the latest supported iOS. Use a second app and confirm that the audio clock advances in the background, the expected audio route is active, and the mic indicator stops promptly. Repeat after idle, screen lock, force-quit, calls or Siri, Bluetooth changes, and Low Power Mode. Check denial and revocation, secure inputs, switching fields mid-dictation, and a fresh session after interruption. Compare several identical Swedish and English dictations against Apple in the same apps. Record elapsed time from first tap to usable text, manual edits, and any failed insertions. The app-hop route only earns a product decision once its cleanup gains outweigh its extra steps.
