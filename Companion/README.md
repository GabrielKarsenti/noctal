# Noctal companion

The iPhone target is a paired SwiftUI client. It uses a small shared model in [Sources/Insomnia/Companion/Shared](../Sources/Insomnia/Companion/Shared/). Keep the project and its sibling Sources folder together.

## Build and run

1. With Xcode installed, open [Insomnia.xcodeproj](Insomnia.xcodeproj) and select the **Insomnia** scheme. The app targets iOS 18 and later.
2. Choose an iPhone simulator, run the project and tap **Try sample data**. The Debug simulator build also supports the launch argument `--insomnia-example` with one of `--off`, `--analytics`, `--recent`, `--codex`, `--claude`, `--rule`, `--mac-settings`, `--asleep`, `--settings` or `--offline`. `--insomnia-welcome` shows the first launch. The extra flag `--tour` uses a fixed clock in the fictional example. The release build ignores all these flags. It does accept `--nearby-only`, described below.
3. For the Mac, run `swift build -c release --jobs 4` from the package root. The Mac utility requires its existing installed app bundle, power helper and recovery setup for normal operation. The build command compiles only. The original installation script changes system settings and is unnecessary on a Mac that already has the updated installation.
4. For a real iPhone, use automatic signing with your own team in Xcode. The configured bundle ID is `local.noctal.phone`. The Mac end lives under **Noctal for iPhone** in the moon menu. Sharing starts only after the user explicitly enables it.
5. To pair without typing the code, unlock an iPhone that this Mac already trusts in Xcode, open **Noctal for iPhone** and click **Pair** next to its name. The Mac copies the pairing into the phone app's own container over Xcode's encrypted device link. The phone moves it to Keychain and deletes the copy. This needs Xcode and a development build on the phone. Other iPhones use the pairing code.

## Pictures

The moon is drawn from scratch: `python3 Companion/Tools/MoonTexture.py` writes its brightness and relief maps, and `MoonPainter` in [Sky.swift](iPhone/Sky.swift) lights them for the date's real phase. `PhoneIcon.py` draws the app icon from the same maps. `WebShots.py` makes the website sizes and the hero picture from the simulator screenshots in `Companion/Screenshots/png`. All three need numpy or Pillow. `SkyClip.swift` cuts the sunrise and sunset clips from a simulator recording. The screens named `night-` are the same ones with keep-awake off.

## Verification

Run `swift test --jobs 4` from the package root for the test suite. To exercise the live report reader, set `INSOMNIA_LIVE_CHECK=1` when running `swift test --filter PhoneMonitorTests`. The test reports aggregate counts only.

With an isolated booted iPhone simulator containing the Debug app, run `zsh Companion/Tools/TestSimulator.zsh <simulator-UDID>` from the package root. Append `controls` to test saving and rejecting rules and settings, power changes, sleep, usage refresh, disconnect, reconnect and the foreground gate using an isolated Mac session with a fake sleep guard. Both runs use a disposable loopback pairing. Append `relay` instead to run the same checks through the real internet relay, plus a chat summary answered by a stand-in. `INSOMNIA_RELAY_TEST=1 swift test --filter testOptionalRealRelay` checks the relay without a simulator. `INSOMNIA_SCRATCH` sets the Swift build folder.

## Design and boundaries

- The Mac reads Codex event records and checks the rollouts held open by the current user’s Codex processes. Claude Code uses live process metadata and recent local sessions. Both can report token totals without sharing the transcript.
- `MacLink` coordinates an opt-in Bonjour listener and an optional encrypted file export. The Mac and phone store the pairing key in Keychain. The network uses a per-request challenge. The private pairing code grants access to readings, keep-awake controls, sleep, every Noctal setting and chat summaries. Forget pairing on the Mac to revoke access. The local phone cache and exported snapshots use separate purposes for encryption. The phone has no endpoint for shell commands.
- Away from Wi-Fi, both devices connect out to a Supabase Realtime channel named after a secret derived from the pairing key ([Relay.swift](../Sources/Insomnia/Companion/Shared/Relay.swift)). The channel carries the same challenge and sealed packets as Wi-Fi, so the relay sees only ciphertext, message sizes, timing and network addresses. It stores nothing. The project URL and publishable key in the source are public by design. The Mac calls a function that does nothing every three hours, because free Supabase projects pause after a quiet week. To use your own project, change `RelayHost.noctal` and add a public `awake()` function that returns `true`.
- With no internet, the phone reaches a Mac within Wi-Fi range over Apple's peer-to-peer Wi-Fi (`includePeerToPeer` in [LiveLink.swift](../Sources/Insomnia/Companion/Shared/LiveLink.swift)). It uses the same Bonjour name, challenge and sealed packets, so an unpaired device nearby learns nothing. The Mac always offers it while sharing. The phone looks for it only when Wi-Fi and the relay haven't answered, or when it has no network. To try it while both devices are on Wi-Fi, launch the phone app with `--nearby-only`. The Mac then logs `Connected directly`.
- `PhoneChats` answers questions about one chat. The phone names it by the short hash from the report, and the Mac looks up the real session. Summaries come from Apple's on-device model and are shared with the Mac's Chats window, so an unchanged chat is never summarized twice. The phone keeps them in memory only.
- `PhoneSettings` answers the phone's Settings tab ([SettingsLink.swift](../Sources/Insomnia/Companion/Shared/SettingsLink.swift)). An edit carries the settings the phone started from and the ones it wants, and the Mac applies only the difference. Repeating an edit after a lost reply does nothing more, and a change made on the Mac meanwhile stays. The Mac checks every value. The hotspot password travels only from phone to Mac. The phone keeps settings in memory only.
- The phone shows Settings and Sleep only when the Mac's report offers them, because older versions of Noctal drop requests they don't know.
- The optional [Claude Code helper](Tools/ClaudeUsage.swift) reads the documented [status line fields](https://code.claude.com/docs/en/statusline). The helper’s settings mode preserves unrelated values and declines to replace another status line.
- The existing weekly Codex rule and optional 30-second idle cutoff retain their settings and sleep behavior. The Mac also evaluates any stop rule saved from the phone.
- Phone activity refreshes while the app is in the foreground. When a feed is missing or an account reading is old, the last observation is dated. Local process visibility can be incomplete and product log formats can change.

The original macOS project is [Insomnia by Krish Garg](https://github.com/kgarg2468/Insomnia). See the [MIT license](../LICENSE).

## Using the paired controls

Open the Mac card on iPhone to see live power state and the latest Mac update. **Change** under **Stop when** can combine a duration or end time, a 5-hour or weekly Codex or Claude threshold, and an idle delay for both agents. The first selected condition ends the keep-awake session. **Stay awake indefinitely** clears all conditions. The saved rule is reused on the next phone start and is also available from the Mac menu. A duration starts from application or the next start. An absolute end time must still be in the future when used again.

Edited rules release Noctal’s keep-awake session and return control to macOS sleep policy, or put the Mac to sleep right away with **Then put your Mac to sleep**. That also covers a rule whose time runs out, but not a session ended by hand, by low battery or by heat. The weekly Codex rule from the Mac menu always sleeps the Mac. The Mac’s recovery lease, battery floor and thermal protections still apply.

Usage gates require an unexpired reading measured within 15 minutes. Codex uses local rollout limits. Claude uses the optional Claude Code status line for automation and can also display Desktop readings. Unknown activity resets the idle delay. Each gate waits for its own signal, so a known condition can still end the session when a different condition is unavailable.

iPhone checks the Mac roughly every 18 seconds while active and slows retries when disconnected. Foregrounding, network changes and manual refresh prompt an immediate check. They also have the Mac ask Codex and Claude for the current limits, at most once every 30 seconds, using the sign-ins already on the Mac. The report comes back at once and the new numbers follow a few seconds later. They are shown on the phone only: stop rules keep judging the same local readings as before. A successful command includes an authenticated Mac report. Every reading preserves its original measurement time. Saved and folder reports are read-only and show their age. iPhone polling pauses outside the active scene.

Controls require the existing pairing and a live connection to the Mac, over Wi-Fi, the relay or directly. The phone tries Wi-Fi first, the relay after about a second and a direct connection after two. If the Mac last answered directly, the phone starts there. Changes include the last confirmed Mac rule to detect concurrent edits. On an uncertain outcome, the phone checks current state without repeating the command.
