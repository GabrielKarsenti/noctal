# Noctal

Noctal is a Mac menu bar app and paired iPhone companion for managing keep-awake sessions and reviewing local AI usage. The menu bar icon shows the moon's current phase. It changes into a golden sun while the Mac is held awake. Click it to open controls. **Usage dashboard** opens the full history, filters, imports and CSV export. **Summary** shows recent totals.

The iPhone app shows a sun in a day sky while the Mac is held awake and tonight's moon while it can sleep. Turn it on or off there, or tap **Stop when** to change when it ends. The first selected condition ends the session. With no conditions the session continues until stopped. The original weekly Codex and idle rule can request system sleep. Newly edited policies release the keep-awake hold and, if you choose, put the Mac to sleep. Only fresh Codex rollout and Claude Code status-line readings with valid reset times can trigger usage stops. Analytics cache values are display-only.

## Chats

Open **Chats** from the menu bar controls or the usage dashboard. **Catch up** lists what is running now and everything from the last day, each with a short summary. The search field looks through the titles and words of every Claude Code and Codex chat on this Mac. ChatGPT chats are found by title only, from an imported export.

Click a chat to see what happened, where it stands, what's next and the latest messages. Apple's on-device model writes the summaries, so nothing is sent anywhere to make them. It is a small model and sometimes gets details wrong. Summaries need Apple Intelligence turned on.

Noctal only reads chats. To answer one, open it in the ChatGPT or Claude app from the top of the page.

The search index is `chats.sqlite` in `~/Library/Application Support/AI Usage`, readable only by your account. It holds the words you and the agent wrote, without tool output, and it removes anything that looks like a key. The iPhone app never receives the index or whole chats. It gets a chat's three-part summary when you ask for one there, end-to-end encrypted.

## On your iPhone

Opening the iPhone app asks your Mac to check with Codex and Claude for the newest limits. On any other network the phone reaches the Mac through an internet relay that only sees encrypted data. Turn that off in **Noctal for iPhone** on the Mac with **Reach this Mac from anywhere**.

Without internet, a phone close to the Mac connects to it directly, with no router in between. Everything the phone can do works the same way on all three. Keep Wi-Fi turned on for both devices, even with no network to join. The Mac has to be awake.

The menu bar controls and the phone edit one shared rule. The phone's **Settings** tab holds the Mac's settings: the screen, timer lengths, what happens while the lid is closed, which apps always or never pause, battery and heat limits, the hotspot, login and what the phone may see. tmux is only in the Mac's Settings, under **Advanced**. A change made on the phone keeps anything changed on the Mac in the meantime. A hotspot password goes into the Mac's Keychain and is never sent back.

**Sleep** on the phone turns Noctal off and puts the Mac to sleep. The rule can do the same once it's met, with **Then put your Mac to sleep**. The phone can't wake a sleeping Mac.

In a chat on the phone, **Summarize this chat** shows what's done, what's happening now and what's next. Apple's on-device model on the Mac writes it, so it uses none of your Codex or Claude plan.

## Build

From the Swift package root, run `zsh scripts/stage-noctal.zsh "$(mktemp -d)"` and use the resulting Noctal.app. Keep staging outside iCloud Drive to avoid Finder metadata on signed products. The collector needs Node 24 or later in /opt/homebrew/bin or /usr/local/bin. Run `zsh scripts/noctal-icons.zsh` to regenerate both app icons (the iPhone icon needs Python with numpy and Pillow). The iPhone target remains in [Companion](Companion/README.md). Install updates over the current app with the same signing team.

## Compatibility and tests

The internal Swift target, Xcode scheme, bundle IDs, storage paths, Bonjour service, Keychain entries and encrypted file format retain their original names. Preserve those identifiers for updates. Avoid running a second collector against the AI Usage database. The old install and uninstall scripts target standalone Insomnia and must be kept out of the Noctal installation workflow.

Use `INSOMNIA_HOME="$(mktemp -d)" swift test -j 4` and `(cd Analytics && node --test test/*.test.mjs)`. The optional WebKit test needs NOCTAL_OFFLINE=1 with AI_USAGE_DATA_DIR pointing to a disposable analytics copy. Run `zsh Companion/Tools/TestSimulator.zsh <isolated-simulator-UDID> controls` on a dedicated sample simulator only.

Based on [Insomnia by Krish Garg](https://github.com/kgarg2468/Insomnia). See [LICENSE](LICENSE) and [original documentation](docs/Upstream-Insomnia.md).
