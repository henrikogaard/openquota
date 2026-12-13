# Privacy and credential handling

[README](../README.md) · [Accounts](accounts.md) · [Provider reference](providers.md)

OpenQuota has no central service receiving your credentials. Usage requests go
to the configured provider. Protection at rest cannot turn a broad session into
a read-only credential or guarantee secrecy on a compromised Mac.

| Data | Storage/owner |
|---|---|
| Pasted API keys and Cursor/Mistral sessions | macOS Keychain, device-only and non-synchronizable |
| OpenCode console sign-in | OpenQuota's own session (access and refresh token, email, workspace names) in the same Keychain; renewed tokens replace it there |
| Claude login | Claude Code's own storage; the bridge does not copy credentials |
| Codex login | Codex-managed files in an independent home per connection |
| Other local sign-ins | Provider-owned files; some adapters write refreshed tokens back |
| Profile/connection metadata | Local labels, IDs, paths—not keys |
| Last-good usage | Bounded local snapshot cache |
| Claude bridge | Sanitized percentages, reset times, and timestamp |
| Antigravity bridge | Sanitized quota buckets, plan tier, account email, and timestamp |
| Imported Codex profile | On request, lifetime statistics and daily buckets in the local usage database, separate from estimated spend |
| Dashboard settings | Local preferences keep named filters with a source digest, visible cards, subscription totals, alert settings and sent thresholds. Notifications can show estimated value on the lock screen. |
| Sync activity | The local usage database stores device IDs, folder fingerprints, file signatures and observation times to identify changes and missing files. |
| Local spend estimates | An opt-in scan stores log paths, request metadata for 92 days by default and daily totals per source and model in `usage.sqlite` (0600). |
| Claude history recovery | Optional Desktop, Cowork and extracted backup sources. Selection paths stay in preferences. Aggregate stats stay in the local database. While enabled, Claude request metadata is retained for duplicate matching. |
| Extended folder sync | A separate opt-in retains request metadata for every provider and shares older requests or saved daily totals. The default sync window is 90 days. |

Optional [folder sync](usage-import.md) writes plaintext usage metadata to the folder you choose. Anyone with access can read those files. Treat device labels and model IDs as shared. Turning off sync or clearing local history leaves those files in place.

Local app support files use 0600 permissions in 0700 directories. Existing
files acquire these protections when rewritten; this is not an audit of all
provider-owned files.

## Data access

- Networking uses ephemeral sessions without retained cookies or response caches.
- Mistral Vibe CLI sends its key only to `https://api.mistral.ai/v1/billing/budget`
  and, if needed for pay-as-you-go status, `/v1/billing/subscription`. Redirects are disabled.
- Cursor and Mistral web sessions are explicitly opt-in, manually supplied,
  and unofficial. No automatic browser import or session renewal occurs.
- The Claude bridge saves only allowlisted quota fields. When Claude Desktop
  runs it, the reading's file name carries a short hash of Desktop's account
  ids so another account gets its own card; the ids and email are not saved.
  It invokes any existing status-line command with its original input; that
  command stays under your control.
- The Antigravity CLI bridge uses Antigravity's documented `statusLine` hook
  in `~/.gemini/antigravity-cli/settings.json`. It saves only allowlisted
  quota buckets, plan tier, account email, and timestamp; never cwd,
  conversation IDs, titles, transcripts, or prompts. It reads no OAuth tokens
  and makes no network requests.
- Claude and Codex cards show the signed-in email: Claude's from the folder's
  `.claude.json`, Codex's from its app-server account read. It is kept only
  in the private local snapshot cache, used to warn when two connections are
  the same account, and never sent anywhere.
- The opt-in Claude CLI check runs your own `claude` with your folder's login.
  OpenQuota never reads the token and keeps only the 5-hour and weekly
  percentages and reset times. Each check is one tiny request to Anthropic.
- Optional spend scanning reads local logs (Claude, Codex, Copilot CLI, Mistral Vibe session files, and OpenCode's and the Antigravity app's and CLI's databases, read-only) transiently, retaining parsed usage
  rather than prompts/responses. Daily totals (tokens, cost, model, date) are
  saved on this Mac for Usage and Activity and can be deleted there. No pricing request
  uploads your logs.
  See [scan limits and exclusions](estimated-spend.md).
- Sparkle checks and downloads updates from GitHub.

Credentials must never be logged, cached in snapshots, echoed in errors, or
placed in URL parameters or subprocess arguments. Custom provider specs are
trusted configuration: inspect their hosts and mappings, and never put secrets
directly into the JSON.

## Removal is not revocation

Removing a saved key deletes OpenQuota's Keychain entry, not the key at the
provider. Local credential files and Codex's managed home remain after removing
a connection. Claude disconnect restores the previous status line only if the
installed wrapper is unchanged.

Revoke access through provider controls or the correct CLI profile's logout.
Deleting the app bundle does not revoke credentials or remove all Application
Support and Keychain data.
