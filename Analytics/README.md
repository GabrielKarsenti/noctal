# Noctal analytics

The local analytics component in Noctal. See the package README for the combined build. The standalone app instructions below are historical.

## Open

Launch **AI Usage** from Applications or Spotlight. The signed app is installed at `/Applications/AI Usage.app`. `AI Usage.zip` is a portable copy for this Mac; unzip it and move the app to Applications.

## What it shows

- Account token history, activity streaks, current plan allowance, and reset date.
- Searchable chats, archived chats, and subagents with date filters.
- Per-chat input, cached input, output, reasoning, model mix, turns, tools, and individual call history.
- Tool calls, explicit failures, measured durations, timing coverage, and the chats that used each tool.
- Per-model token breakdowns and CSV exports.
- Native dollar usage and credit/USD estimates only when the service reports them.
- A **ChatGPT** tab with per-chat prompt and reply counts, rough text-token estimates, daily activity, and CSV export.

The chart icon in the macOS menu bar shows remaining account allowance, reset times, and tokens recorded today on this Mac. It also shows today's OpenAI account total when available or the latest dated report while today's total is pending. The menu opens the dashboard, refreshes usage, or quits AI Usage. The icon stays available when the dashboard closes. The toolbar can refresh manually or once a minute while the app is running. CSV exports are saved with a date and unique suffix in **Downloads/AI Usage** and revealed in Finder.

## Coverage and limitations

The account service covers the usage it reports for ChatGPT Work and Codex. Local detail comes from this Mac's current and archived Codex histories.

The ChatGPT tab starts with a snapshot from the signed-in desktop history. Chats without retrievable messages display an incomplete-history label. To add or update history, download your ChatGPT data export and choose **Import ChatGPT export**. The app accepts the ZIP or its conversation JSON files and merges chats by conversation ID. It counts visible messages on the saved conversation branch when the export identifies it. These estimates use four characters per token and exclude attachments, repeated context, reasoning, and tools. The ChatGPT tab keeps its estimates separate from recorded Codex tokens and account usage. It uses snapshots and manual imports.

Cached input is a subset of input; reasoning is a subset of output. These fields are not counted twice. Modern response records are deduplicated. Legacy cumulative counters are converted to increments and handled when they reset. Copied parent history is excluded where identifiable. Local records may not equal account totals because of retention, imported sessions, older schemas, forks, and reporting lag. The Coverage page reports unreadable log lines and missing files.

Per-tool token prices are not available from the source. The app does not infer a tool's dollar cost from the model tokens around a call. A missing cost is shown as unavailable rather than zero. Turn time is recorded agent runtime, not human screen time; parallel turns can overlap.

## Data handling

No cloud analytics service or localhost server is used. A native WebKit window displays bundled assets. A local Node collector opens the Codex state database read-only and streams JSONL / Zstandard histories. It retains usage metadata, short chat titles, and tool names, without caching prompt bodies or tool outputs. Account queries use the existing Codex sign-in via the documented app-server interface; this app does not copy credentials.

The metadata cache is at `~/Library/Application Support/AI Usage/analytics.sqlite`. That directory also holds the account snapshot and the ChatGPT history and import indexes. The ChatGPT indexes contain short titles, IDs, dates, and aggregate counts. The app does not copy full conversations, export archives, or account credentials into its cache or distribution packages.

## Build and test

Requires macOS 14+, Xcode command-line tools, Node.js 24+ with built-in SQLite and Zstandard support, and an installed, signed-in ChatGPT / Codex app. Node is discovered at `/opt/homebrew/bin/node` or `/usr/local/bin/node`; this build is configured for one existing Mac. There are no npm dependencies.

```sh
npm test
zsh build.sh '/Applications/AI Usage.app'
```

The build uses a temporary staging directory for reliable signing outside iCloud's file-provider metadata, ad-hoc signs the app, installs to the chosen destination, and writes `AI Usage.zip` beside the source directory. It does not request or consume an inference turn, buy credits, redeem resets, or alter source chats.

## Sources

- [Official OpenAI app-server documentation](https://learn.chatgpt.com/docs/app-server)
- [Official usage and pricing guidance](https://learn.chatgpt.com/docs/pricing)
- [Official desktop deep links](https://learn.chatgpt.com/docs/app/commands)
- [ChatGPT data exports](https://help.openai.com/en/articles/7260999-exporting-your-chatgpt-history-and-data)

Protocol field shapes were checked against the CLI bundled with the installed ChatGPT app. Tests cover duplicate token events, counter resets, inherited history, compressed archives, malformed lines, tool deduplication, explicit failures, and unknown durations.
