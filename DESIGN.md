# DESIGN

Goal: looks like Apple made it, sharing Tidegauge's crisp macOS 26 visual craft. Quiet surfaces, semantic health rings, one glance.

## Platform

macOS 26 Tahoe and later. The popover window keeps the system material; its cards are elevated flat fills with continuous 14pt corners and top-sheen hairline borders, not nested glass.

## Popover (Tidegauge-aligned elevated cards)

- Title row: app name (15pt semibold) and account count.
- Local-spend module: Tidegauge-style capsule period pills (Today, Yesterday, 7 Days, 30 Days) above an ambient-tinted hero spend card with tinted header, bold rounded total, Tidegauge mini sparkline for multi-day ranges, provider split bar, and compact legend.
- A small-caps "Plans" heading, then one **always-expanded elevated flat card per
  provider** (quiet fill, top-sheen hairline edge, continuous 14pt corners). The header is one line:
  rounded-square glyph, name, experimental pill badge, account subtitle (truncated, full text in
  help), hover-highlighted action/usage-page arrow.
- Every window remains visible on one line: 15pt semantic health ring, label, short reset
  ("3d 8h · Sun"), percentage left. The percentage column is 44pt wide so
  values align. Windows without a meter keep the two-line row.
- A provider with several accounts drops the per-account header line: the account
  name leads its first window row in a shared column sized to the widest name
  (capped at 80pt; only an overfull row truncates it), the window label turns
  secondary, and plan and email move to the row's help text. Hairline dividers
  separate accounts; balances, notes and errors sit beneath, indented under the name.
- Rings and percentages carry semantic health colors: emerald green above 50% left
  and on pace, warm amber below 50% left or burning ahead of pace (`empty in …`),
  orange at 80% used, red at 90% used.
- A header toggle (and General → Popover) switches between always-expanded provider
  cards and a Tidegauge-style **compact single-card plans list** (one row per account
  showing semantic ring, `on track` / `empty in …` pace or reset, and percentage;
  click any row to expand full windows, balances, and links inline).
- OpenRouter keeps account balance separate from lifetime key spend and key
  allowance, using currency amounts. Period spending stays in account details.
  A per-account USD warning threshold defaults to $5; $0 turns it off. Endpoint
  permission and availability warnings stay scoped to the missing reading.
- Balances are separated from window rings by a subtle hairline divider; errors sit
  in subtle tinted callouts and wrap in full. Last successful reading and source
  appear only for a saved (stale) reading or an error.
- Accounts sharing one sign-in show a one-line "Shared with …" note; the full
  explanation is in its help text and the Settings detail.
- Bottom: quiet freshness status line above a Tidegauge-style tactile action bar:
  left capsule "Open OpenQuota" button, right circular icon buttons for Add Account,
  Refresh, Settings (with Check for Updates in context menu and General), and Quit.
- Height follows content up to the screen height minus 140pt (never below
  620pt), then scrolls with no visible scrollbar and a soft edge fade.
- Settings meters show what's **left** in the same semantic health palette.
- Menu bar (General → Menu Bar): icon only, percentage only, icon + percentage, provider + percentage, or compact Retina graphic styles: provider icon + percentage, stacked icon over percentage, stacked short code over percentage, and mini quota rings around provider icons. Reading scope supports lowest across all accounts (default), one pinned account (+ optional window), all providers, or user-selected providers/accounts with custom ↑/↓ ordering and a window preference (tightest, weekly, or session/5h). For multi-provider modes, accounts under the same provider can either be chosen/shown separately or merged per provider (average, highest left, or lowest left, deduplicating shared emails). Optional toggle appends today's compact estimated spend (`$5.10` / `$1.1k`). Never switch away from an unavailable pinned/selected source. Hover/accessibility text lists every displayed provider, account, merge summary, window, timestamp, and cached state. Cached readings are dimmed; unavailable percentages show an em dash. Existing icon-only and pinned-account preferences are preserved.
- Notifications (General → Notifications): opt-in quiet local macOS notifications when a fresh window crosses below a configurable remaining threshold (10–25%) or resets back to full (≥95%) after running low. First observations never fire on launch.
- Celebrations (General → Celebrations): opt-in click-through desktop confetti overlay with a quiet top-center reset pill when a weekly and/or hourly/daily (5h session, hourly, daily) quota resets, with live preview buttons in Settings and Reduce Motion support.

## Main Window (Tidegauge-aligned dashboard & settings)

- All four tabs share one flexible size: the window opens at 900 × 760pt
  (with title bar), can be resized (content minimum 680 × 520pt), keeps its
  size across tabs, and remembers it between launches. General scrolls if the
  window is too short.
- `TabView` toolbar tabs: Overview, Accounts, Usage, Activity and General.
- Overview opens with three ambient-tinted Tidegauge hero tiles (Tightest Quota,
  Spend Today with provider split bar, and 30-Day Spend with Tidegauge sparkline),
  a monthly forecast and a responsive grid of provider cards. The sliders menu
  controls card visibility. Spending cards open Usage at the displayed scope.
- Accounts pairs a Tidegauge elevated sidebar (with live semantic health rings per
  account and circular +/− actions) with a hero account header card above the
  grouped detail `Form`. Rows drag to reorder within their section (row menu:
  Rename, Move Up, Move Down); the saved order then drives the popover and
  Overview. Subscriptions, API keys and local profiles have an editable Label
  that saves on Return, on leaving the field, or on switching rows.
- Usage combines range and metric pills with a shared Mac picker, provider
  and source filters, and named presets. Selecting a chart point focuses
  the token mix and model breakdown. Limits shows account readings separately.
- Activity pairs a year of daily token counts with streaks, records, busiest
  hours and rankings by computer and model.
- General has a live Menu Bar preview chip plus a Language picker (Same as
  system, English, Norsk bokmål) applying immediately to popover and main window.
- Account rows separate provider, account label, and optional experimental badge.
  Long names have help text. Detail includes source, plan, usage, freshness, and
  replacement/recovery actions.
- Add Account is a searchable Tidegauge squircle provider grid leading to a
  connection form. Tiles reserve two text lines; names are not shrunk to fit.
- Forms share a fixed bottom Cancel/primary action row outside scrolling content.
  Claude has a copyable separate-profile command and passive-update explanation.
  OpenCode Go distinguishes workspace keys from additional local sign-in files.
- Concise helper text may wrap. Never hide consent or credential-safety caveats
  merely to make a form shorter. All UI copy supports English and Norwegian.

## Glyphs

Monochrome SF Symbols per provider, monogram fallback. Never provider logos.

## Tokens

```css
:root {
  --oq-popover-width: 360px;
  --oq-popover-max-content-height: 620px;
  --oq-inset: 14px;
  --oq-module-spacing: 10px;
  --oq-module-radius: 14px;
  --oq-module-padding: 12px;
  --oq-meter-height: 6px;
  --oq-quota-value-width: 44px;
  --oq-meter-healthy: #57d67a;
  --oq-meter-moderate: #f2bd47;  /* >= 50% used */
  --oq-meter-track: color-mix(in srgb, currentColor 11%, transparent);
  --oq-meter-warn: #fa9438;      /* >= 80% used */
  --oq-meter-critical: #fa5e59;  /* >= 90% used */
  --oq-font-title: 600 15px -apple-system, system-ui, sans-serif;
  --oq-font-section: 600 10.5px -apple-system, system-ui, sans-serif;
  --oq-font-metric: 400 11.5px -apple-system, system-ui, sans-serif;
}
```

```ts
export const tokens = {
  popoverWidth: 360,
  popoverMaxContentHeight: 620,
  inset: 14,
  moduleSpacing: 10,
  moduleRadius: 14,
  modulePadding: 12,
  meterHeight: 6,
  quotaValueWidth: 44,
  meterTrackOpacity: 0.11,
  moderateThreshold: 0.5,
  warnThreshold: 0.8,
  criticalThreshold: 0.9,
} as const;
```

```json
{"popoverWidth": 360, "popoverMaxContentHeight": 620, "inset": 14, "moduleSpacing": 10,
 "moduleRadius": 14, "modulePadding": 12, "meterHeight": 6, "quotaValueWidth": 44,
 "meterTrackOpacity": 0.11, "moderateThreshold": 0.5, "warnThreshold": 0.8, "criticalThreshold": 0.9}
```

Swift source of truth: `Tokens` in `Sources/OpenQuota/Components.swift`.

## Rules

- Numbers are monospaced and short ("62% left", "$18.75 left", "2h 14m").
- Color only carries meaning. No custom focus highlighters; retain native keyboard
  focus and accessibility behavior. SF Symbols only.
- Never invent a percentage: balances and activity show as amounts.
