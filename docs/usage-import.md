# Provider coverage and usage imports

**Usage → Limits** shows each account’s latest [provider readings](providers.md).
Depending on the service, that can mean a quota and reset time, a balance,
spend, or activity such as a request or character count. A stale reading
keeps the time of the last success. An unsuccessful first refresh has no
usage or successful refresh time to show.

The token indicator applies to the whole tool. A local log can cover several
accounts, projects or workspaces. OpenQuota never converts a percentage,
credit balance, spend report or request count into tokens. A provider can
have saved token history even when it has no connected account.

## Import requests

Choose a dedicated import folder in OpenQuota to opt in. Put one UTF-8 JSONL
file per provider directly in that folder. Use the exact ID below followed
by `.jsonl`. The filename determines the provider. You can prepare this file
from an export that contains **individual requests** with token counts.
Keep prompts, replies, credentials, account names and paths out of the file.

For example, `cursor.jsonl` could contain these two requests. End each line
with a newline.

```jsonl
{"id":"req-1","timestamp":"2026-11-01T01:02:03Z","model":"example","inputTokens":100,"cacheReadTokens":40,"cacheWrite5mTokens":8,"cacheWrite1hTokens":4,"outputTokens":20,"costUSD":0.02,"sessionID":"s1"}
{"id":"req-2","timestamp":"2026-11-01T01:03:04.500Z","model":"example","inputTokens":80,"outputTokens":12,"sessionID":"s1"}
```

The first request has **172 tokens**. Its 100 plain input tokens exclude
all 52 cached tokens. If your tool reports an inclusive prompt count of
152, subtract the cache reads and writes before writing `inputTokens`.
Count reasoning tokens only once, within output.

| Field | Meaning |
| --- | --- |
| `id` | Required. A stable, opaque request ID unique within this provider across all devices and accounts. |
| `timestamp` | Required. ISO 8601 date and time with a time zone. Fractional seconds are optional. |
| `model` | Required. The model identifier used for grouping and pricing. |
| `sessionID` | Optional. A stable, opaque ID shared by requests in one session. |
| `inputTokens`, `outputTokens` | Plain input and total output for this request. |
| `cacheReadTokens`, `cacheWrite5mTokens`, `cacheWrite1hTokens` | Disjoint cache reads, five-minute writes and one-hour writes. |
| `costUSD` | Optional. A nonnegative numeric USD amount for this request. An explicit zero means free. Omit it to use bundled model pricing when available. Unpriced requests still contribute tokens. |

Omitted buckets count as zero. At least one bucket must be positive. Each
bucket must be a whole JSON number from 0 through 1,000,000,000. The cost
ceiling is 1,000,000,000,000 USD. Strings for identifiers and the model must
be nonblank, free of control characters and at most 512 UTF-8 bytes each.
Each line is limited to 16 KiB. Blank lines are ignored. A malformed field
rejects the entire request. Extra fields are ignored.

Keep the same ID and timestamp when copying or re-exporting a request.
Folder paths and line positions do not affect its identity. Imported IDs are
scoped to their provider and kept separate from native log IDs. **Export only
requests missing from the native logs.** OpenQuota cannot match overlapping
usage across provider files or reliably match an export to a tool’s own log.
Never include cumulative totals, daily summaries or a bill as requests.

## Provider IDs

All 38 built-in IDs accept request imports. For services without a built-in
local reader, the import supplies the token history independently of the
account readings.

| Source of account readings | IDs for filenames |
| --- | --- |
| Subscription connections | `claude`, `codex`, `antigravity` |
| Local sign-ins and profiles | `gemini`, `grok`, `opencode`, `devin`, `copilot`, `mistral-vibe-cli` |
| Console or session connections | `cursor`, `mistral`, `opencode-console` |
| CLI integrations | `amp`, `kiro`, `augment` |
| Built-in provider specs | `openrouter`, `requesty`, `opencode-go`, `deepseek`, `moonshot`, `zai`, `elevenlabs`, `minimax`, `synthetic`, `kilo`, `venice`, `openai`, `anthropic`, `warp`, `perplexity`, `clinepass`, `vercel-ai-gateway`, `atlascloud`, `poe`, `zenmux`, `devpass`, `v0`, `codebuff` |

The [built-in log readers](estimated-spend.md) cover Claude, Codex,
Antigravity, Copilot CLI, OpenCode and Mistral Vibe. OpenCode logs can
include work outside a Go subscription or console workspace. Vibe’s native
history retains its original `vibe` key. Both `vibe.jsonl` and
`mistral-vibe-cli.jsonl` appear under Mistral Vibe CLI in Limits. Choose just
one of these filenames for any given export.

Custom specs keep their own account readings. Use **`custom.jsonl`** for
their shared token history and give request and session IDs a unique prefix
per custom provider. An entry in that file cannot identify a specific
custom account.

## Combine usage across Macs

Folder sync is optional and off by default. OpenQuota reads and writes local
files. Your sync service must transfer changes in both directions.

1. Enable reading local usage in **General** on each Mac.
2. In **Usage → Sources & sync → Choose sync folder**, choose **Jottacloud**,
   **iCloud Drive**, **Dropbox**, **Google Drive**, **OneDrive** or **Custom
   folder**. In Jottacloud, use [Sync](https://docs.jottacloud.com/en/articles/1367104-automatic-backup-and-synchronization-from-computers).
   Backup only uploads local changes.
3. Choose or create a dedicated private subfolder such as `OpenQuota`. Each
   shortcut opens the folder picker. If there are several possible locations
   or none is detected, browse to the sync folder. Enter an optional Mac label
   and click **Save**. Choose the same subfolder on every Mac and keep it
   available offline.
4. The default is 90 days. For all saved usage, turn on **Include history
   older than 90 days** on each Mac. This also retains older request metadata
   locally for duplicate matching. Choosing a different folder resets this option.
   Turning it off stops exchanging older days and leaves existing files in place.

Use **Show in Finder** beside the path to check the folder. **Last local scan**
shows when this Mac scanned usage. Each other Mac's time shows when OpenQuota
last saw a new or changed file from it here. Check the sync service itself for
transfer status. If files are missing or unreadable, check permissions, wait
for downloads to finish and click **Retry** to scan again. The Mac picker
sets the same scope in Overview and Usage. The menu bar shows this Mac.
A missing file warning requires that this Mac has read that file previously.
The app cannot detect a computer that has never synced.

Each installation has a random ID. Each writes its own files by UTC day
and reads the others without publishing their data again. The files hold
the label, model IDs, times, token counts, recorded costs, speed flags and
fingerprints of requests, sessions and sources. They exclude account profiles,
local paths, sign-in data, prompts and responses. Fingerprints support matching
and are not encryption. Anyone with access to the folder can read its contents.

The combined view reconciles requests in the selected range in the viewing Mac's
time zone using that Mac's prices. Matching requests within a UTC day count
once. When more than one Mac has a copy, **Multiple Macs** keeps the request
in its own group because the original is ambiguous. Choose one Mac to see
everything it reported, including shared copies. Individual Mac totals
can overlap. Use **All Macs** for the combined figure.
This depends on stable request IDs and timestamps. Unavailable files can
make totals incomplete.

With older history enabled, days whose requests have already expired travel
as daily totals with the sender's original calendar date and saved prices.
If those totals overlap another Mac's data, OpenQuota takes the larger of the
deduplicated requests or any one Mac's saved total per provider and date.
It flags the overlap because this can undercount. Profile statistics and
Claude cache estimates always stay local. Older versions ignore extended
history. A Mac reporting a restored backup is the reporting Mac, which
may differ from the computer that ran the requests.

Turning off sync stops reading and writing the folder. Saved local history,
including imported requests, remains. Clearing local history also clears
imported profile statistics. Both actions leave the sync folder intact.
To remove those files, disable sync on all Macs and remove the usage files
from the selected folder in Finder.
