# Provider endpoint matrix

Coverage is layered by credential source — the rule is **no automatic browser
cookie import, ever**. Spec-marked `unverified` rows ship field mappings from
public docs/reference implementations, not yet exercised on a live account.
Handwritten adapters and OpenRouter/Requesty have response-fixture coverage;
this is not live authentication or paid-account verification.

Claude and Codex also have opt-in **Estimated Spend · This Mac**, calculated
from local token logs rather than remaining quota. [Sources, pricing, privacy
and limits](estimated-spend.md).

## API-key specs (Settings → Accounts → +)

| Provider | Auth | Endpoint | Notes |
|---|---|---|---|
| OpenRouter | bearer, management key for account balance | `openrouter.ai/api/v1/credits` + `/api/v1/key` | independent account balance and key allowance; partial readings and period spend |
| Requesty | bearer | `api-v2.requesty.ai/v1/manage/org` | organization balance; management API access required |
| DeepSeek | bearer | `api.deepseek.com/user/balance` | USD balance |
| Moonshot | bearer | `api.moonshot.ai/v1/users/me/balance` | unverified |
| z.ai | bearer | `api.z.ai/api/monitor/usage/quota/limit` | 5h/weekly/search, unverified |
| ElevenLabs | `xi-api-key` | `elevenlabs.io/v1/user/subscription` | char quota + reset |
| MiniMax | bearer | `api.minimax.io/v1/api/openplatform/coding_plan/remains` | unverified |
| Synthetic | bearer | `api.synthetic.new/v2/quotas` | unverified |
| Kilo | bearer | `kilocode.ai/api/users/me/balance` | unverified |
| Venice | bearer | `api.venice.ai/api/v1/apikeys` | unverified |
| OpenAI API | bearer (Admin key `sk-admin-…`) | `api.openai.com/v1/organization/costs` | spend over the last 30 days plus today (up to 31 daily buckets) in USD; no balance, unverified |
| Anthropic API | `x-api-key` (Admin key `sk-ant-admin…`) | `api.anthropic.com/v1/organizations/cost_report` | spend over the last 30 days plus today (up to 31 daily buckets), cents converted to USD; no balance, unverified |
| Warp | bearer | `app.warp.dev/graphql` | POST GraphQL, unverified |
| ClinePass | bearer | `api.cline.bot/api/v1/users/me/plan/usage-limits` | 5h/weekly/monthly % used + resets, unverified |
| Vercel AI Gateway | bearer | `ai-gateway.vercel.sh/v1/credits` | team USD balance + lifetime spend, unverified |
| Atlas Cloud | bearer (balance permission) | `api.atlascloud.ai/public/v1/balance` | USD balance only, unverified |
| Poe | bearer | `api.poe.com/usage/current_balance` | point balance, unverified |
| ZenMux | bearer (Management key) | `zenmux.ai/api/v1/management/subscription/detail` | 5h + 7d flows, plan tier; PAYG balance not yet fetched; unverified |
| DevPass | bearer | `api.llmgateway.io/v1/key` | plan credits, premium weekly, key spend; unverified |
| v0 | bearer | `api.v0.dev/v1/user/billing` + `/v1/rate-limits` | token or legacy billing branch + request limit; unverified |
| Codebuff | bearer | `POST www.codebuff.com/api/v1/usage` | credits used/quota/remaining + reset; subscription metadata not fetched; unverified |

**Anthropic and OpenAI API platforms show spend, not what is left.** Neither
documents an endpoint for the remaining prepaid credit balance, the monthly
spend cap or the usage tier, so the card shows **Spend 30d** as an amount and
never a percentage. Both need an organization Admin key; a normal API key can
read no usage or billing data. Anthropic's Admin API is unavailable for
individual accounts. Both requests ask for 31 daily buckets (the default is
7). Anthropic's `amount` is a decimal string in cents and is divided by 100;
its report can lag, and the newer `analytics/cost` beta endpoint is not used.
Days with no cost count as zero. An Admin key can read organization usage and
manage keys and members, so it is stored like every other key in the
device-only Keychain and sent only to the provider's API host.
Docs: [Anthropic cost report](https://platform.claude.com/docs/en/api/admin-api/usage-cost/get-cost-report),
[OpenAI costs](https://developers.openai.com/api/reference/resources/admin/subresources/organization/subresources/usage/methods/costs).

Mistral Vibe CLI and the [Mistral web console](#mistral-experimental-explicit-opt-in)
are separate providers. Neither requires an Enterprise Admin API key.

## Next candidates (from the OpenUsage / CodexBar audit)

Documented API-key endpoints that need a small handwritten adapter rather than a spec:

- **DeepInfra** — prepaid balance, month spend, spending limit, suspension.
- **Fireworks** — 30-day spend; needs account discovery.
- **xAI platform** — prepaid balance + daily spend; Management key and team ID.
- **Deepgram** — project discovery, then usage breakdown.
- **LiteLLM / LLM Proxy** — user/team budget; needs a user-supplied base URL.
- **Chutes** — subscription quota windows.

Not planned: CodexBar's browser-cookie and private-endpoint integrations
(Windsurf, Manus, Notion AI, Qwen, T3 Chat, Raycast and similar). They need
imported web sessions, which OpenQuota does not do. Ollama (OpenUsage) reads
local app state with no documented interface yet. Antigravity uses its
documented CLI status-line integration; see [Antigravity CLI status line](#antigravity-cli-status-line).

## Cursor (experimental, explicit opt-in)

Settings → Accounts → + → **Cursor (Experimental)** accepts the
`WorkosCursorSessionToken` value (`userID::token`, including the URL-encoded
variant). Obtain it locally from the signed-in Cursor dashboard's browser
Developer Tools → Application/Storage → Cookies → cursor.com. Paste only the
value, not a full Cookie header. Never share it in chat, logs, or screenshots.

This is a sensitive account session, **not a read-only API key**. It is stored
in this Mac's device-only, non-synchronizing Keychain. OpenQuota does not import
browser cookies or automatically renew Cursor sessions. Cursor's internal
endpoints are not a supported public personal-quota API; they may change or stop
working, and using them is not evidence of permission under Cursor's terms.

Adding a token with the same Cursor user ID replaces the saved token and
preserves its account ID and label (unless a new label is supplied). Old duplicate
entries with readable tokens for that user are removed. Accounts whose stored
token is missing cannot be matched to a user: remove those broken entries
manually. Saved accounts never borrow another account's credential. A legacy
shared token is only used for its matching legacy account.

The dashboard `https://cursor.com/api/usage-summary` is preferred. It reads only
`individualUsage`, not team-wide totals. Cursor Models and Other Models are
shown separately when present; otherwise a combined plan reading is used.
On-demand spend is shown in USD, not as remaining included allowance. Unknown
or disabled fields are omitted, never assumed to mean zero usage.

If the dashboard fails or has no usable fields, the same account's token is
tried against `api2.cursor.sh/aiserver.v1.DashboardService/GetCurrentPeriodUsage`,
with optional `GetPlanInfo` and `GetCreditGrantsBalance` metadata. Rate limits,
cancellation, and redirects stop requests rather than triggering fallback.
Redirects are refused on all Cursor requests; credentials are sent only in
headers to the two fixed HTTPS hosts. Known expired tokens fail locally and can
be replaced through Add Account. Fixture coverage is not live account verification.

## Mistral (experimental, explicit opt-in)

Settings → Accounts → + → **Mistral (Experimental)** opens a short wizard: it
opens admin.mistral.ai, explains how to copy the `Cookie:` request header in
Safari, Chrome/Edge or Firefox (DevTools → Network → a request → Request
Headers → Cookie), and runs a live check that fetches the card's data before
saving — a summary is shown first, and a session that cannot be verified is
never stored by accident. Paste the header value only, and never share it: it
is a sensitive web session, not a read-only API key. The pasted header must
include an `ory_session_*` cookie; a `csrftoken` cookie enables the console
fallback.

This connector includes shared usage and credit balances in addition to Vibe Code.
For the separate **Mistral Vibe CLI** card, sign in to Vibe with a Vibe API key.
OpenQuota checks `MISTRAL_API_KEY` in its process environment, then `.env` in
`$VIBE_HOME` (default `~/.vibe`), then the `ai.mistral.vibe` / `MISTRAL_API_KEY`
macOS Keychain item. It does not import browser/OIDC sign-ins.
Like [Vibe's billing reader](https://github.com/mistralai/mistral-vibe/blob/v3.1.5/vibe/app_server/_billing.py),
it reads `vibe_budget` from `GET https://api.mistral.ai/v1/billing/budget`.
A missing allowance or missing usage permission is unavailable, not 0% used.

Per refresh (all GET, redirects refused, credentials only in Cookie headers to
the two fixed HTTPS hosts):

1. `GET https://admin.mistral.ai/subscription` — a Next.js page whose React
   Flight (RSC) payload carries `budget.api_budget` / `budget.vibe_budget`:
   `usage_percentage`, `initial_budget`, `currency`, `reset_at`. Mapped to the
   **Included** (shared monthly usage) and **Vibe** (separate Vibe Code
   allowance) consumption windows. Zero/malformed allowances are omitted
   without discarding a valid sibling; two different budget objects under one
   name are treated as absent rather than guessed.
2. `GET https://admin.mistral.ai/api/billing/credits` — best-effort
   pay-as-you-go balance: `wallet_amount + credit_notes_amount −
   ongoing_usage_balance`, shown as a balance, never as an allowance.
3. `GET https://console.mistral.ai/api-ui/trpc/billing.vibeUsage` — only when
   the page has no Vibe allowance and a `csrftoken` cookie is available. Only
   `ory_session_*` and `csrftoken` are forwarded (other admin cookies stay
   origin-bound), and the token is also sent as `X-CSRFToken`.

A redirect (Mistral's answer to a dead session is the Ory login flow), 401 or
403 fails the refresh as *unauthorized*; Ory sessions expire roughly monthly,
and the row shows a sign-in error until a fresh header is pasted. Sessions
cannot be matched to an account offline, so replacement is not verified to be
the same account (unlike Cursor) — use a header from the same Mistral account,
or remove the row and add the other account separately. Rate limits honor
`Retry-After`. Re-pasting the same session updates its account; a different
session is a separate account.

Evidence: endpoint shapes and the Flight-parser design are second-hand from
CodexBar's MIT-licensed Mistral provider (docs and fixtures) and Pulse's
published notes; `reset_at` has also been observed as a React `$D` epoch tag.
No live paid Pro/Team account has verified this connector yet. Allowance
percentages are Mistral's own; credits are arithmetic on three reported
figures, not an estimate. Nothing here is relabeled as anything else.

## OpenCode console sign-in (experimental, explicit opt-in)

Settings → Accounts → + → OpenCode Go → **Sign in to OpenCode** shows a code,
opens opencode.ai and waits until you approve the code there. It then adds one
card per workspace, each with that workspace's Go limits, spend budgets and
prepaid balance when billing access permits it.

There is no documented public API for this. OpenQuota uses the device sign-in
and Console endpoints. The Go and budget reads follow OpenCode's open-source CLI
(`packages/core/src/plugin/provider/opencode.ts`, `usage-limits.ts` in
`anomalyco/opencode`), including its client id `opencode-cli`, because the
console offers no way to register another client. The routes may change or
stop working.

| Step | Request | Notes |
|---|---|---|
| Code | `POST opencode.ai/console/auth/device/code` | JSON `client_id`, `supports_org_scope`; the page to open must be `https://opencode.ai/…` (no other port, no user part) |
| Wait | `POST …/auth/device/token` (device-code grant) | polls at the interval OpenCode gives; `slow_down` adds 5 s; stops when the code expires |
| Account | `GET …/api/user`, `GET …/api/orgs` | email and workspaces; a sign-in limited to one workspace (`org_id`) keeps only that one |
| Go limits | `GET opencode.ai/zen/go/v1/usage` + `x-opencode-org-id` | 5h/weekly/monthly percent and reset; 403 = no Go in that workspace |
| Budgets | `GET …/api/policies/current-budgets` + `x-org-id` | `spentDollars` against `limitDollars` with reset; 403 = none. With a limit the row shows percent left and the limit in its name ("Budget $50"); without one it shows the amount spent and no percentage |
| Balance | `GET …/api/billing/status` + `x-org-id` | prepaid `balanceMicroCents` integer string / 100,000,000 → USD; invoiced credit capacity is not wallet funds; optional failures leave Go/budgets visible |
| Renew | `POST …/auth/device/token` (refresh grant) | when the access token is within a minute of expiry; the rotated refresh token is saved; cards of one sign-in share one renewal |

- The prepaid balance comes from the Console billing endpoint. Missing, malformed
  or denied billing data never becomes a zero balance; it shows a scoped warning.
  Billing `Retry-After` cooldowns are per account and do not pause Go/budget reads.
- The session is OpenQuota's own, stored as one item in the device-only
  Keychain. The OpenCode CLI's login, database and `auth.json` are not read
  for it and are not changed.
- All requests go to `opencode.ai` over HTTPS, refuse redirects and send
  `User-Agent: OpenQuota`.
- A workspace with no Go limits, budget or prepaid balance shows an error on its
  card; remove the card to hide it. Removing the last workspace of a sign-in
  deletes the saved session (it is not revoked at OpenCode).
- Signing in again with the same account replaces the session and keeps the
  card names. It lists the account's workspaces afresh, so new workspaces
  appear and cards you removed come back.
- While waiting for approval, a busy or briefly unreachable server is retried
  until the code expires.
- A rejected or expired sign-in shows a sign-in error; sign in again.

Fixture tests cover sign-in, renewal, quota mapping and optional billing. An
authorized read on 2026-11-13 confirmed HTTP 200 and the prepaid microcent-string
response with an existing OpenQuota Console session, without renewal or writes.
Go/budget readings and packaged-app behavior have not been independently
compared with a live dashboard.

## Subscription integrations (explicit opt-in)

Claude and Codex subscriptions are not read from their legacy token files or
queried through private usage endpoints. Connections are stored separately
from credential-file profiles. `connections.json` contains only a UUID, kind,
label and config/home directory; the account ID is derived from the UUID.
App-owned bridge data lives below
`~/Library/Application Support/openquota/connections/<uuid>` with private
directory and file permissions.

### Claude Code status line

Requires Claude Code and an existing config directory (normally `~/.claude`).
In Settings → Accounts → + → Claude Code, choose **Connect** and
explicitly select the configuration. Use a distinct Claude config/login for
each connection. The card follows the active login in that config and does not
guarantee an immutable provider identity.

For another subscription without replacing the default CLI login, use
`CLAUDE_CONFIG_DIR` with a separate directory and complete Claude's login there.
See the [step-by-step account guide](accounts.md#claude-another-subscription-without-replacing-your-cli-login).

The installer changes only `statusLine.command` in Claude's `settings.json`.
It preserves unknown top-level keys, other status-line fields and the complete
previous `statusLine` object in private app-owned metadata. The helper receives
Claude Code's documented status-line JSON, retains only `recordedAt`,
`five_hour.used_percentage`, `five_hour.resets_at`,
`seven_day.used_percentage`, and `seven_day.resets_at`, and atomically writes
that sanitized reading. A reading from Claude Desktop, which passes its
signed-in account to Claude Code, goes to `reading-desktop-<hash>.json`
instead of `reading.json`, where `<hash>` is eight hex characters derived from
the account and organization ids. Each such file becomes its own card,
labeled "<connection> · Desktop", so a Desktop login on another account never
overwrites the CLI's card. To tag another client, add a case to
`ClaudeReadingSource.Client`. It never saves raw stdin/session context, cwd,
transcript or prompt, and it makes no network request. It invokes the previous
status-line command with the same stdin and forwards its stdout.

Claude Code must produce a response on a subscriber account before limits are
available. This is a passive reading, not a refresh request; readings update
while you use Claude Code and are marked outdated after ten minutes without a
new status-line event. On disconnect, the original status-line object is
restored only if the current command still exactly matches OpenQuota's
installed command. Later user edits and unrelated settings are preserved.
Settings are not removed if a user changed the command to refer to the helper.

**Check with Claude CLI (opt-in, per connection).** OpenQuota runs the
user's `claude` with `-p --output-format stream-json --verbose`, a one-word
prompt on `haiku`, no tools, MCP servers, slash commands or user settings
(`--setting-sources project` in an app-owned working folder), and
`--no-session-persistence`. `CLAUDE*` and `ANTHROPIC_*` variables are removed;
`CLAUDE_CONFIG_DIR` is set to the connection's folder unless it is `~/.claude`,
because setting it changes which Keychain item Claude Code reads. OpenQuota
keeps only `five_hour` and `seven_day` utilization and reset times from the
last `rate_limit_event.rate_limit_info.unifiedWindows`, in
`cli-reading.json`. The card shows whichever of that and the status-line
reading is newer. Checks run when the newer reading is 30 minutes old, or a
minute old after Refresh; readings are outdated after 35 minutes. Live-checked
once with Claude Code 2.1.299; `unifiedWindows` is not in the public docs, so a
CLI update may change it.

Official documentation: [Claude Code status line](https://code.claude.com/docs/en/statusline)
and [Claude usage dashboard](https://claude.ai/settings/usage).

### Codex / ChatGPT subscription

Requires the Codex CLI (found on `PATH` or in common install locations, with
an optional absolute executable picker for nonstandard installs). Choose
**Add Codex Account** and **Sign in with ChatGPT**; OpenQuota opens only a validated HTTPS sign-in URL on
`auth.openai.com` or `chatgpt.com`. Each connection runs `codex app-server`
with its own app-managed `CODEX_HOME` under the OpenQuota support directory,
using Codex's documented file credential store. OpenQuota does not use
`~/.codex`, inspect or copy `auth.json`, pass API-key auth, create prompts, or
start threads/turns. It confirms the account type is `chatgpt`, then maps the
documented `account/rateLimits/read` response. API keys are usage-based API
billing and do not expose ChatGPT subscription quotas.

The connection form shows the selected executable path. GUI launches also
include that executable's bin directory and common runtime locations in `PATH`,
so npm-installed Codex can find Node.js without opening OpenQuota from Terminal.
If the CLI stops early, OpenQuota recognizes missing-Node and unsupported
app-server errors and offers next steps. It retains only a bounded stderr tail
in memory; raw CLI output is never displayed or logged because it may contain
authentication details. For other startup failures, check the selected CLI with
`codex app-server` in Terminal and update the installation before retrying.

Refresh launches a short-lived app-server with a 30-second request/process
limit. Failures retain the last good reading as outdated. Removing a
connection disconnects it from OpenQuota but deliberately retains the
Codex-managed files in its private home. For migration from an older
Claude/Codex credential-file profile, remove the old profile and create a new
connection in Settings → Accounts → +; the old credential file is left
untouched and is no longer read.

Official documentation: [Codex authentication](https://developers.openai.com/codex/auth),
[Codex app-server](https://developers.openai.com/codex/app-server.md), and
[Codex usage dashboard](https://chatgpt.com/codex/settings/usage).

### Antigravity CLI status line

Requires the Antigravity CLI (`agy`). In Settings → Accounts → + → **Antigravity**,
choose the Antigravity CLI configuration directory (default `~/.gemini/antigravity-cli`)
and **Connect**. OpenQuota never reads Antigravity OAuth tokens, never calls
undocumented internal language-server RPCs, and makes no network requests.

The installer updates only `statusLine` in `~/.gemini/antigravity-cli/settings.json`,
preserving unrelated keys and storing the previous `statusLine` object in private
app-owned metadata (`bridge-metadata.json`). When no active custom status-line
command was configured previously (including when an existing `statusLine` had
`"enabled": false`), OpenQuota enables `statusLine`, sets `"stack_with_default": true`
so `agy` keeps showing its built-in status line while piping JSON to
`openquota-bridge`, and skips executing any disabled command. If an active custom
command was already configured, the bridge forwards `stdin` and `stdout` to it.
Original `enabled` and `stack_with_default` values are saved and restored on
disconnect.

`openquota-bridge --provider antigravity` receives Antigravity CLI's documented
status-line JSON, retains only `recordedAt`, `plan_tier`, `email`, and non-disabled
`quota` buckets (`remaining_fraction` or `remaining_amount`, `reset_time` or
`reset_in_seconds`), and atomically writes `reading.json` (`0600`). It never saves
`cwd`, conversation IDs, titles, transcripts, prompts, or workspace paths.

- When **Check automatically every hour with agy CLI** is enabled, OpenQuota
  runs the official `agy usage --json` command (`agy` 1.5.22+) silently in the
  background at most once an hour (or on manual Refresh with a 60-second floor),
  with zero prompts, zero model tokens, and no Terminal window. On older `agy`
  builds that lack `agy usage --json`, it falls back to a hidden POSIX PTY with
  a session-only `--settings` `statusLine` hook. Readings stay fresh for the
  full hourly window (65-minute grace) and preserve any `plan_tier` captured
  from passive `statusLine` runs.
- Passive `statusLine` readings also update within seconds whenever you use
  `agy` interactively in Terminal (or click **Open agy in Terminal** when
  automatic CLI checking is disabled).
- Quota belongs to the Google account and is shared across `agy`, `agy acp`
  clients (such as T3 Code, Octant, Zed, or Xcode), and the Antigravity app.
- Quota buckets with `remaining_fraction` display as percentage remaining
  (ordered with Gemini buckets first, then partner `3p` / Claude & GPT buckets,
  with `5h` before `weekly`); untouched buckets whose `reset_time` is Unix
  epoch 0 (`1970-01-01T00:00:00Z`) omit the reset countdown. Buckets with only
  `remaining_amount` display as a numeric amount without inventing a percentage.
  A non-disabled bucket with a future reset time but omitted fraction is treated
  as exhausted (`0` remaining).
- On disconnect, the original `statusLine` object is restored (or removed if none
  existed) only when `statusLine.command` still matches OpenQuota's installed
  command; later user edits are preserved.
- Token spend estimates for both the Antigravity app and CLI remain separate under
  [Estimated Spend](estimated-spend.md#antigravity-experimental).

Official documentation: [Antigravity CLI status line](https://antigravity.google/docs/cli/statusline),
[Antigravity plans](https://antigravity.google/docs/plans), and
[Google One AI credits](https://one.google.com/ai/credits).

## Local-credential adapters (auto-detected, no key entry)

| Provider | Credential source | Endpoint(s) | Notes |
|---|---|---|---|
| Gemini | `~/.gemini/oauth_creds.json` | `cloudcode-pa.googleapis.com/v1internal:loadCodeAssist` → `retrieveUserQuota`; refresh via `oauth2.googleapis.com/token` | per-model buckets |
| Grok | `~/.grok/auth.json` (multi-entry) | `cli-chat-proxy.grok.com/v1/billing?format=credits`; refresh via `auth.x.ai/oauth2/token` | weekly pool + PAYG balance |
| OpenCode Go | `opencode-go` key from OpenCode 2's `credential` table in `~/.local/share/opencode/opencode*.db` (read-only via `/usr/bin/sqlite3`), falling back to `auth.json` only when no database has that table; or pasted keys (Add Account → OpenCode Go, one per subscription) | `GET opencode.ai/zen/go/v1/usage` | 5h/weekly/monthly |
| Devin | `windsurf_api_key` (and optional `https://` `api_server_url`) in `~/.local/share/devin/credentials.toml` | `POST {server}/exa.seat_management_pb.SeatManagementService/GetUserStatus` (Connect, default `server.codeium.com`) | daily/weekly remaining percentage; overage balance in USD |
| Copilot | `~/.config/gh/hosts.yml` (gh CLI token) | `api.github.com/copilot_internal/v2/token` → `copilot_internal/user` | premium/chat/completions % |

## Session-token provider (manual paste only)

| Provider | Source | Endpoint(s) |
|---|---|---|
| Cursor (experimental) | pasted `WorkosCursorSessionToken` (`userID::jwt`) | `cursor.com/api/usage-summary`, with `api2.cursor.sh/aiserver.v1.DashboardService/{GetCurrentPeriodUsage,GetPlanInfo,GetCreditGrantsBalance}` fallback |
| Mistral (experimental) | pasted `Cookie:` header from `admin.mistral.ai` (must include `ory_session_*`) | `admin.mistral.ai/subscription` (RSC budgets) + `/api/billing/credits`, with `console.mistral.ai/api-ui/trpc/billing.vibeUsage` fallback |
| OpenCode console (experimental) | device sign-in approved in the browser, no paste | `opencode.ai/console/api/{user,orgs,policies/current-budgets}` + `opencode.ai/zen/go/v1/usage` |

Cookie-token spec providers (e.g. Perplexity) use `auth: "cookie"` — the
pasted value is sent as a `Cookie:` header. Rot is explicit: the row shows an
error until re-pasted; other providers are unaffected.

## CLI providers (run the provider's own binary)

| Provider | Binary | Args |
|---|---|---|
| Amp | `amp` | `usage --json` |
| Kiro | `kiro-cli` | `usage --json` |
| Augment | `auggie` | `quota --json` |

Absence of the binary = provider hidden. A 10s watchdog bounds every call.
These command/field combinations are experimental, not verified against every
installed CLI version. They follow the CLI's active login, not multiple saved
profiles. Unsupported commands show an error card.

## Multiple accounts and recovery

- API-key providers: add, label, rename and remove independent keys in Settings.
  Adding an identical key updates its existing label, without another account.
- Cursor: paste and label each `userID::jwt` session separately; new tokens for the same user replace the saved token. Sessions expire;
  remove/re-add a changed token when needed. No browser cookies are read.
- OpenCode, Devin, Grok: Settings → Add Account → Local Credential Profile
  references a separate credential file. Profile IDs namespace account IDs,
  so identical internal CLI identifiers do not overwrite one another.
- Claude Code and Codex: use the explicit subscription flows above. Old
  credential-file profiles remain visible as “Reconnect required” but are
  disabled; they are not opened, removed, or modified automatically.
  Re-adding the same canonical provider/path updates the profile label.
- A profile path must point to an existing regular file, at most 1 MiB. There
  are at most 100 profiles and 100 saved keys per generic provider.
- Removing a profile removes its dashboard state, not its credential file.
  Use separate files for separate logins. Other default rows follow the
  default CLI login rather than offering a second OAuth sign-in flow.
- Other local-credential adapters may write rotated tokens back to their
  source. A write failure
  becomes an error rather than silently throwing away the new token.
- First refresh failures still have named account cards. Subsequent failures
  retain last-good values as outdated. Successful discovery prunes removed
  accounts; discovery errors preserve cached accounts until recovery.

Claude and Codex fixtures validate sanitization and response mapping only. No
live paid-account sign-in or subscription quota result is represented by the
fixture suite; both integrations still require Mac-session validation with
user-controlled accounts.

Mistral's [Vibe analytics documentation](https://docs.mistral.ai/api/endpoint/beta/admin/vibe-code-analytics)
describes Enterprise-admin workspace activity; it does not expose personal
subscription remaining percentages, which is why the legacy connector was
removed in favor of the web-session reading above. Requesty's [management API](https://docs.requesty.ai/)
provides an organization balance. Neither is relabeled as a subscription quota.

## Deliberately not covered

- Providers exposing no usage endpoint (GroqCloud rate-limit headers only,
  Doubao) and proxies needing a user base URL (LiteLLM, LLM Proxy) — a spec
  `baseURL` field is the TODO for the proxy class.
- CodexBar's remaining cookie-only tier (Qwen, Manus, Windsurf, …) — use a
  `provider-specs.json` entry with `auth: "cookie"` if needed.

## Custom providers (`provider-specs.json`)

Any "credential + JSON endpoint" provider can be added without code:

Save the array in `~/Library/Application Support/openquota/provider-specs.json`,
then quit and relaunch OpenQuota. Editing the file does not hot-reload definitions.

```json
[
  {
    "id": "acme",
    "displayName": "Acme",
    "url": "https://api.acme.com/usage?from={d30}&to={now}",
    "auth": "bearer",
    "dashboardURL": "https://acme.com/billing",
    "windows": [
      { "label": "Month", "used": "$.usage.used", "limit": "$.usage.limit",
        "resetsAt": "$.resets_at", "resetsAtFormat": "epochSeconds" }
    ],
    "map": { "creditsRemaining": "$.credits.balance" }
  }
]
```

Path syntax: `$.a.b[0].c`, plus `[*]` wildcard-flatten, `[key=value]`
first-match filter, and a `sum:` prefix that totals numeric leaves
(`"used": "sum:$.data[*].results[*].amount.value"`). URL templates: `{now}`,
`{today}`, `{d7}`, `{d30}` = epoch seconds. Auth: `bearer`, `apiKeyHeader`
(`x-api-key`), `header` (+`authHeader`/`authPrefix`, e.g. xi-api-key),
`cookie` (manual session cookie — never auto-imported). Requests default to
GET; set `method`/`body`/`headers` for POST/GraphQL endpoints. `{d30iso}` is
the start of the UTC day 30 days ago as RFC 3339. A window's `scale`
multiplies its numbers (`0.01` for amounts in cents). A `sum:` over an array
that resolves but is empty is zero; elements missing the expected fields
make it unresolved, not zero.

## OpenRouter

A regular API key can report its own usage and allowance. The account-wide
balance endpoint currently requires a management key. These are independent
readings: denied or unavailable balance access does not hide key usage, and a
key-usage failure does not hide a fresh account balance. A partial reading shows
a scoped explanation and omits the failed reading. If both requests fail, the
previous snapshot remains visibly stale under the normal retry policy.

The compact card shows lifetime key spend, any reported remaining key allowance,
and account balance when available. Resetting allowances use `limit_remaining`,
not lifetime spend. Today and this month's key spend appear only in account
details, when OpenRouter reports them. All currency values are USD.

Account details also include a local low-balance warning threshold, default $5.
Choose $0 to turn it off. It highlights the balance in the card and details;
it sends no notifications. Unknown balances do not trigger warnings.

Mappings follow OpenRouter's [current-key reference](https://openrouter.ai/docs/api/api-reference/api-keys/get-current-api-key)
and [credits reference](https://openrouter.ai/docs/api/api-reference/credits/get-remaining-credits).
Live accuracy and permissions require a separately authorized account check.
