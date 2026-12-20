# Accounts and subscriptions

[README](../README.md) · [Troubleshooting](troubleshooting.md) · [Privacy](privacy.md)

Use **Settings → Accounts → +**. Pick a provider, then its connection method.
A provider login, workspace subscription, and API key are not always the same
thing. Give independently monitored sources labels such as “Personal” and “Work”.
Blank names get a default.

To rename an account later, select it and edit **Label**, or right-click it and
choose **Rename**. Subscriptions, API keys and local profiles can be renamed;
clearing an API key's label shows the provider name instead. Accounts detected
from a signed-in CLI use the CLI's own name.

To change the order, drag accounts within their section, or right-click and
choose **Move Up** or **Move Down**. Once you have reordered, the popover and
Overview follow the list: provider cards appear in the order of their first
account, and accounts within a card keep the list order. Until then, providers
are listed alphabetically.

## Claude: another subscription without replacing your CLI login

**Settings → Accounts → + → Claude Code** opens a three-step setup. Pick which
login to track (your usual CLI login, another Claude account, or Claude
Desktop's account), sign it in to its folder with the command it shows, then
name it and choose whether to check it with the Claude CLI. The setup notices
the sign-in by itself and shows the signed-in email, read from Claude Code's
own `.claude.json`. Run it once per account.

Each Claude and Codex card shows its signed-in email. If two connections
are signed in to the same account, both cards say so: their numbers are one
shared allowance, not two. The setup warns before you add such a duplicate.

Behind the scenes, Claude Code supports separate logins through
`CLAUDE_CONFIG_DIR`:

1. Start a separate profile in Terminal:
   ```bash
   CLAUDE_CONFIG_DIR="$HOME/.claude-work" claude
   ```
2. Sign in to the other subscription. Choose subscription login, not API billing.
   Ensure shell API-key/provider overrides are not selecting another source.
3. Add **Claude Code** in OpenQuota, name it “Work”, select that configuration
   folder, and connect. Use **⌘⇧G** in the picker to enter the path, or **⌘⇧.**
   to show hidden folders.
4. Restart that Claude session and use it normally. After a response, Claude can
   send the documented rate-limit fields through the status-line bridge.

**Claude Desktop on another account.** Desktop uses the normal `~/.claude`
configuration but keeps its own login, which no other app can use. To track
Desktop's account, sign that same account in to its own folder, for example
`CLAUDE_CONFIG_DIR="$HOME/.claude-desktop" claude`, connect that folder as
"Desktop", and turn on **Check with Claude CLI** (below). If Desktop ever runs
the status line itself, its readings also get a separate "· Desktop" card so
they never mix with the CLI's numbers. As of Claude Desktop 2.42304 it did not.

Repeat with a different directory per account. Use the same command when
returning to that profile; normal `claude` keeps its normal configuration unless
your shell already overrides it.

**Monitoring is passive by default.** Idle profiles do not continuously
refresh. Readings become outdated after ten minutes without a bridge event, and
Refresh only reads the latest file.

**Check with Claude CLI (opt-in).** In Settings → Accounts, select the Claude
connection and turn on **Check with Claude CLI**. OpenQuota then runs your own
`claude` once in print mode with that folder's login and reads the usage limits
Claude Code reports back. It runs at most every 30 minutes, plus when you press
Refresh (at most once a minute), and skips the check while a status-line
reading is newer. Each check sends one tiny request to the smallest model, which
counts toward that subscription. OpenQuota never reads the token; the CLI signs
in as usual. If the folder has no login, the card says to sign in. A connection follows the login in that folder, not
an immutable provider identity. An API key does not provide subscription quotas.

The bridge preserves your existing status-line command and forwards its output.
Disconnect restores the previous configuration only if the installed wrapper
has not changed; later user edits are preserved.

See Claude's [authentication](https://code.claude.com/docs/en/authentication)
and [status-line](https://code.claude.com/docs/en/statusline) docs. Separate
Console logins without API keys have different isolation limitations; do not
assume they behave like claude.ai subscription profiles.

## Codex / ChatGPT

Choose **Codex / ChatGPT → Sign In with ChatGPT…**. Each connection uses a
dedicated Codex home; Codex manages its credentials. Your regular Codex home is
not imported or replaced. Repeat for each account.

If Codex is not found, choose the CLI executable, not a credential file.
OpenAI API keys have separate billing and do not provide ChatGPT subscription
allowance. Removing a connection retains its Codex-managed home.

## Antigravity

Choose **Settings → Accounts → + → Antigravity** and select your Antigravity
CLI settings directory (default `~/.gemini/antigravity-cli`). OpenQuota installs
its local bridge in Antigravity CLI's documented `statusLine` setting
(`settings.json`) and sets `stack_with_default: true` when no custom status
line is present, so `agy`'s built-in status bar keeps working. Any existing
custom status-line command is chained and its output is forwarded.

**Automatic or passive monitoring.** When **Check automatically every hour with
agy CLI** is enabled (default), OpenQuota runs the official `agy usage --json`
command silently in the background once an hour and on manual Refresh (falling
back to a hidden PTY `statusLine` capture on older `agy` builds prior to
1.5.22) — zero prompts, zero model tokens, and no Terminal window. Passive
`statusLine` updates while you use `agy` in Terminal also update quota buckets,
reset times, and your Google AI plan tier immediately. The quota is shared
across `agy`, ACP clients (`agy acp` in T3 Code, Octant, Zed, etc.), and the
Antigravity app. OpenQuota reads no Google OAuth tokens and never calls
undocumented internal APIs. Disconnect restores the previous `statusLine`
setting if the installed command has not been edited. See
[Antigravity CLI status line](https://antigravity.google/docs/cli/statusline)
and [provider details](providers.md#antigravity-cli-status-line).

## Anthropic API and OpenAI API: spend only

**Anthropic API** and **OpenAI API** are the pay-as-you-go developer
platforms, separate from Claude and ChatGPT subscriptions. Paste an
organization **Admin key** (`sk-ant-admin…` or `sk-admin-…`); a normal API key
is refused by both. The card shows what the organization spent over the last
30 days. Neither platform has an API for the remaining credit balance, so
check that on the provider's billing page. Anthropic Admin keys exist only for
organizations, not individual accounts. An Admin key can also manage the
organization: create one just for this, and revoke it at the provider if you
remove the account here. [Technical details](providers.md#api-key-specs-settings--accounts--).

## OpenCode Go workspace subscriptions

One login can own several workspace subscriptions. Choose **OpenCode Go →
Add workspace subscription** and use the intended workspace's key from
[OpenCode](https://opencode.ai/zen). Repeat for each subscription.

Distinct keys are monitored independently. Adding an identical saved key updates
its entry instead of duplicating it. Two keys for the same workspace may share
one quota; separate rows do not imply separate allowances. OpenQuota does not
switch the active OpenCode CLI key.

**Sign in to OpenCode (experimental)** is the other way: OpenQuota shows a
code, opens opencode.ai, and you approve it there. You then get a card per
workspace with its Go limits, spend budgets and prepaid balance when permitted,
with no keys to paste. If
OpenCode asks you to pick a workspace, the sign-in covers that one; sign in
again to add another. This uses unofficial Console routes and the same sign-in
client id as OpenCode's own CLI, and its session can act as your OpenCode account, so
remove the cards if you stop using it. A workspace you follow both ways shows
the same Go allowance twice. [Technical details](providers.md#opencode-console-sign-in-experimental-explicit-opt-in).

The main CLI login is detected separately. Current OpenCode versions use a
database; old `auth.json` files may be stale. **Use another sign-in file** is for
a separate legacy credential-file profile, not the recommended workspace flow.

## Devin and other local accounts

Devin normally uses `~/.local/share/devin/credentials.toml`, with its
`windsurf_api_key` field. Sign in through Devin's CLI if missing or rejected.
Extra profiles require a different credential file, not a directory or the
default file again. Copying a file does not create a new subscription.

See the [provider matrix](providers.md) for other supported sources.

## Cursor: experimental

Follow the form's local setup instructions and read the consent text. This uses
an unofficial endpoint and a sensitive account session, **not a read-only key**.
No browser credentials are imported automatically. Never share the token in chat,
screenshots, or bug reports.

A new token for the same Cursor identity replaces its saved token. A different
identity gets an independent entry. [Technical details](providers.md#cursor-experimental-explicit-opt-in).

## Mistral: experimental

**Mistral Vibe CLI** detects the CLI's saved Vibe API key and shows its monthly
Code allowance. You can compare this card with the **Vibe** row of an existing
web-console account. Adding or hiding the CLI card does not change that account.

For the web-console connection, Add Account → Mistral runs a short wizard: it opens
admin.mistral.ai for you, explains how to copy the `Cookie:` request header in
Safari, Chrome or Firefox, and **connects with a live check** — it shows what
Mistral reports (allowances, credits) before anything is saved. Nothing is
stored until you press Save; if the check can't read allowances but the session
looks valid, you can save anyway and the card retries on every refresh.

Like Cursor, this is an unofficial endpoint with a sensitive session cookie,
**not a read-only key**; nothing is imported from your browser automatically
and the header should never be shared. Sessions expire roughly monthly. When
the card shows a sign-in error, sign in at admin.mistral.ai again and use
**Replace Credential…** with a fresh header. Sessions cannot be matched to an
account offline, so a replacement is not verified to be the same account; for a
different Mistral account, add a second entry instead of replacing.
[Technical details](providers.md#mistral-experimental-explicit-opt-in).

## Hide a detected provider

Providers found from a CLI sign-in on this Mac (Amp, Grok, Devin and so on)
can't be removed, because the sign-in belongs to that CLI. Select one under
**Detected on This Mac** and press **−** (or **Hide from OpenQuota**).
OpenQuota stops checking it and drops it from the menu. Its sign-in is not
changed. Hidden providers are listed under **Hidden**; select one and press
**Show Again** to bring it back.

## Recover a missing reading

Open **Accounts → Account health** or click the warning count in the
popover or Overview. Failed checks appear first, with the last successful
reading, the reason for the failure and the next estimated automatic retry.
Sleep and ongoing checks can move the estimate. **Retry** on a subscription
card checks only that connection. **Account details** opens the matching
row, even when several accounts share a label.

- **Codex** asks its app-server to refresh the session once when the provider
  requires OpenAI sign-in and reports an empty account. If the account stays
  empty, use **Reconnect with ChatGPT…** for that row. If the CLI is missing
  or incompatible, **Choose Codex CLI…** selects a replacement executable
  for that connection and retries in the same private Codex home.
- **Claude Code** keeps usable limits even when the CLI exits with an error.
  For a rejected sign-in, use **Copy command** to open the profile in
  Terminal. It clears inherited Claude and Anthropic overrides for that
  command alone. Run `/login` if prompted. An enabled CLI check can use
  quota. A failed check has a one-minute manual cooldown and a 30-minute
  automatic interval, restored from saved readings on relaunch. With CLI
  checks off, use Claude Code to get a new reading.
- **Rate limits** can clear on their own. Let the automatic retry run.
  Temporary failures also allow a manual retry once any cooldown expires.
- **Incomplete logs** concerns local usage history across all dates. Choose
  **Review** to see the file counts in Usage. **Recheck logs** retries damaged
  files after a repair, including files whose size and modification time
  have stayed the same. Usage reports how many files recovered, remain
  unreadable or exceed the size limit. The button is disabled when only
  oversized files remain. Source logs stay untouched.

## Replace or remove

- **Saved key/session:** select it and use **Replace Credential…**. The ID and
  label stay intact. Use the same account/workspace: generic keys cannot be
  matched to a provider identity offline.
- **Cursor:** replacement must resolve to the existing identity.
- **Mistral:** replacement cannot be verified offline; use a header from the
  same account, or remove the entry and add the other account separately.
- **Claude:** use that CLI profile again; there is no separate token to reconnect.
- **Local CLI:** sign in again through the CLI, then refresh.
- **Legacy Claude/Codex file profile:** remove it and use the explicit connection.

Use **−** to remove a removable entry. Confirmation applies to the named
entry even if a different row opens in the meantime. This does not cancel a subscription or
revoke credentials at the provider. Provider-owned files stay in place;
OpenQuota-owned saved keys are removed from its Keychain storage.
