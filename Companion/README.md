# Noctal companion

The iPhone target is a paired SwiftUI client. It uses a small shared model in [Sources/Insomnia/Companion/Shared](../Sources/Insomnia/Companion/Shared/). Keep the project and its sibling Sources folder together.

## Build and run

1. With Xcode installed, open [Insomnia.xcodeproj](Insomnia.xcodeproj) and select the **Insomnia** scheme. The app targets iOS 18 and later.
2. Choose an iPhone simulator, run the project and tap **Try sample data**. The Debug simulator build also supports the launch argument `--insomnia-example` with one of `--recent`, `--codex`, `--claude`, `--rule` or `--settings`. The extra flag `--tour` uses a fixed clock in the fictional example. The release build ignores all these flags.
3. For the Mac, run `swift build -c release --jobs 4` from the package root. The Mac utility requires its existing installed app bundle, power helper and recovery setup for normal operation. The build command compiles only. The original installation script changes system settings and is unnecessary on a Mac that already has the updated installation.
4. For a real iPhone, use automatic signing with your own team in Xcode. The configured bundle ID is `local.noctal.phone`. The Mac end lives under **Noctal for iPhone** in the moon menu. Sharing starts only after the user explicitly enables it.

## Verification

Run `swift test --jobs 4` from the package root for the test suite. To exercise the live report reader, set `INSOMNIA_LIVE_CHECK=1` when running `swift test --filter PhoneMonitorTests`. The test reports aggregate counts only.

With an isolated booted iPhone simulator containing the Debug app, run `zsh Companion/Tools/TestSimulator.zsh <simulator-UDID>` from the package root. Append `controls` to test saving and rejecting rules, power changes, usage refresh, disconnect, reconnect and the foreground gate using an isolated Mac session with a fake sleep guard. Both runs use a disposable loopback pairing.

## Design and boundaries

- The Mac reads Codex event records and checks the rollouts held open by the current user’s Codex processes. Claude Code uses live process metadata and recent local sessions. Both can report token totals without sharing the transcript.
- `MacLink` coordinates an opt-in Bonjour listener and an optional encrypted file export. The Mac and phone store the pairing key in Keychain. The network uses a per-request challenge. The private pairing code grants access to readings and keep-awake controls. Forget pairing on the Mac to revoke access. The local phone cache and exported snapshots use separate purposes for encryption. The phone has no endpoint for sending shell commands or chat messages.
- The optional [Claude Code helper](Tools/ClaudeUsage.swift) reads the documented [status line fields](https://code.claude.com/docs/en/statusline). The helper’s settings mode preserves unrelated values and declines to replace another status line.
- The existing weekly Codex rule and optional 30-second idle cutoff retain their settings and sleep behavior. The Mac also evaluates any stop rule saved from the phone.
- Phone activity refreshes while the app is in the foreground. When a feed is missing or an account reading is old, the last observation is dated. Local process visibility can be incomplete and product log formats can change.

The original macOS project is [Insomnia by Krish Garg](https://github.com/kgarg2468/Insomnia). See the [MIT license](../LICENSE).

## Using the paired controls

Open the Mac card on iPhone to see live power state and the latest Mac update. **Edit stop rule** can combine a duration or end time, a 5-hour or weekly Codex or Claude threshold, and an idle delay for both agents. The first selected condition ends the keep-awake session. **Indefinitely** clears all conditions. The saved rule is reused on the next phone start and is also available from the Mac menu. A duration starts from application or the next start. An absolute end time must still be in the future when used again.

Edited rules release Noctal’s keep-awake session and return control to macOS sleep policy. The existing weekly Codex rule retains its immediate sleep request until edited. The Mac’s recovery lease, battery floor and thermal protections still apply.

Usage gates require an unexpired reading measured within 15 minutes. Codex uses local rollout limits. Claude uses the optional Claude Code status line for automation and can also display Desktop readings. Unknown activity resets the idle delay. Each gate waits for its own signal, so a known condition can still end the session when a different condition is unavailable.

iPhone checks the Mac roughly every 18 seconds while active and slows retries when disconnected. Foregrounding, network changes and manual refresh prompt an immediate check. A successful command includes an authenticated Mac report. Refresh reads the latest local provider data and preserves its original measurement time. Saved and folder reports are read-only and show their age. iPhone polling pauses outside the active scene.

Controls require the existing pairing and a direct local network connection. Changes include the last confirmed Mac rule to detect concurrent edits. On an uncertain outcome, the phone checks current state without repeating the command.
