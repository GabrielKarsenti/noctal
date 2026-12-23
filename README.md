# Noctal

Noctal is a Mac menu bar app and paired iPhone companion for managing keep-awake sessions and reviewing local AI usage. The menu bar icon shows the moon's current phase. It changes into a golden sun while the Mac is held awake. Click it to open controls. **Usage dashboard** opens the full history, filters, imports and CSV export. **Summary** shows recent totals.

On iPhone, tap the Mac card to change power or edit the stop rule. The first selected condition ends the session. With no conditions the session continues until stopped. The original weekly Codex and idle rule can request system sleep. Newly edited policies release the keep-awake hold. Only fresh Codex rollout and Claude Code status-line readings with valid reset times can trigger usage stops. Analytics cache values are display-only.

## Build

From the Swift package root, run `zsh scripts/stage-noctal.zsh "$(mktemp -d)"` and use the resulting Noctal.app. Keep staging outside iCloud Drive to avoid Finder metadata on signed products. The collector needs Node 24 or later in /opt/homebrew/bin or /usr/local/bin. Run `zsh scripts/noctal-icons.zsh` to regenerate both app icons. The iPhone target remains in [Companion](Companion/README.md). Install updates over the current app with the same signing team.

## Compatibility and tests

The internal Swift target, Xcode scheme, bundle IDs, storage paths, Bonjour service, Keychain entries and encrypted file format retain their original names. Preserve those identifiers for updates. Avoid running a second collector against the AI Usage database. The old install and uninstall scripts target standalone Insomnia and must be kept out of the Noctal installation workflow.

Use `INSOMNIA_HOME="$(mktemp -d)" swift test -j 4` and `(cd Analytics && node --test test/*.test.mjs)`. The optional WebKit test needs NOCTAL_OFFLINE=1 with AI_USAGE_DATA_DIR pointing to a disposable analytics copy. Run `zsh Companion/Tools/TestSimulator.zsh <isolated-simulator-UDID> controls` on a dedicated sample simulator only.

Based on [Insomnia by Krish Garg](https://github.com/kgarg2468/Insomnia). See [LICENSE](LICENSE) and [original documentation](docs/Upstream-Insomnia.md).
