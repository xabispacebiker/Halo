# Halo — Claude metrics for macOS

Halo is a native macOS menu‑bar app that shows your **Claude usage at a glance**:

- your **claude.ai subscription limits** (5‑hour session and 7‑day weekly), read
  from your signed‑in session;
- your **local Claude Code stats** — tokens, estimated cost, lines, files,
  streaks, trends, response‑time by hour of day, and the sessions running right
  now — from `~/.claude`;
- and, optionally, your **developer‑API usage and real $ cost** from
  `api.anthropic.com`, via an Admin API key.

Built in **SwiftUI + AppKit**. Small (~3 MB), no Electron, and idle when you are
not looking at it.

## Screenshots

**Subscription** — your claude.ai limits and local Claude Code metrics:

<p align="center">
  <img src="docs/screenshots/usage.png"     alt="Usage — 5h / 7-day limits"           width="260">
  <img src="docs/screenshots/code.png"      alt="Code — today & this week"            width="260">
  <img src="docs/screenshots/spotlight.png" alt="Spotlight — tokens & top projects"   width="260">
</p>
<p align="center">
  <img src="docs/screenshots/trends.png"    alt="Trends — daily cost with trend line" width="260">
  <img src="docs/screenshots/speed.png"     alt="Speed — response time by hour"       width="260">
</p>

**Developer-API mode** — real $ cost and tokens from the Anthropic Admin API:

<p align="center">
  <img src="docs/screenshots/api.png"        alt="API — cost, tokens, by model" width="260">
  <img src="docs/screenshots/api-trends.png" alt="API — cost per day"           width="260">
</p>

<p align="center"><sub>Screenshots show an earlier release; the Sessions tab and the
newer Trends pages are not in them yet.</sub></p>

<p align="center"><sub>Live menu-bar gauge — inner ring = 5-hour session, outer ring = 7-day weekly.</sub></p>
<p align="center">
  <img src="docs/screenshots/menubar.png"   alt="Menu-bar gauge"                   width="360">
</p>

## Features

- **Live menu‑bar gauge** — inner ring = 5‑hour session, outer ring = 7‑day
  weekly, with an optional `s·w` readout. The rings colour by **pace**, not by
  the raw percentage: green while you are on course to finish the window inside
  your limit, amber when it will be tight, red only when the projection says you
  would run out before the reset.
- **Usage** — your claude.ai limits, each with a *"would end with"* projection at
  the current pace; the account's own money figures when Claude reports them;
  and **where the week went** (Claude Code / Chats / Cowork / other). When
  Anthropic stops reporting a limit — the 5‑hour window went away in November
  2026 — Halo says so instead of leaving an empty card.
- **Sessions** — the Claude Code sessions working right now: project, model,
  context size, spend in the current 5‑hour window, roughly what each reply
  costs, the latest prompt, and advice (restart a session past ~500k of context;
  a cheaper model past ~300k). A warning card appears when several subagents are
  running at once.
- **Trends** — a seven‑page carousel: cost per day · tokens per day · limit usage
  over time · by project · response time by hour · output tokens per message and
  model · work bought by each 1% of the limit.
- **Attribution by project** — a session counts towards the project whose files
  it *edits*, not the folder Claude was launched from. Worktrees Claude names
  itself (`sweet-hopper-04b2a6`) resolve to their real repository, and module
  folders inside a monorepo stand on their own.
- **Limit history** — Halo keeps its own half‑hourly record of every limit (31
  days) and of each closed weekly window, so the charts survive what the account
  no longer reports.
- **Code / Spotlight** — today and this week, streaks, files and lines, and a
  Spotlight summary.
- **Developer‑API mode** — real $ cost and tokens, by model, read from the
  Anthropic Admin API. Toggle the mode from the `⋯` menu.
- **Configurable notifications** — per‑metric, per‑model thresholds, including
  an alert when several subagents work at the same time.
- **Currency** — follows your system currency with live daily exchange rates.
- **6 languages** — follows the system language (EN/ES/FR/DE/IT/PT).
- **Quiet when idle** — with the panel closed Halo computes nothing it was not
  asked for: the local scan runs when you open the panel, and in the background
  only for a notification rule that needs it. Typically 0–2% of one core.

## Build & run

Requires **macOS 14+** and a **Swift 6 toolchain** (Xcode 16+).

```sh
git clone https://github.com/xabispacebiker/Halo.git
cd Halo
./build-app.sh install      # compiles (release), assembles + ad‑hoc signs the
                            # .app, installs to /Applications
open /Applications/Halo.app
```

Sign in to claude.ai once (a real sign‑in window opens) so Halo can read your
subscription usage. Code, Sessions and the local Trends pages work with no
sign‑in.

## Developer‑API mode (optional)

To see `api.anthropic.com` usage + cost, create an **Admin API key**
(`sk‑ant‑admin…`) in the **Claude Console → Settings → Admin keys** (this
requires an *organization*, not an individual account), then paste it in Halo
(`⋯` → **Developer API key…**). The key is stored **only in your macOS Keychain**
and is used solely against `api.anthropic.com` to read your org's usage and cost
reports. It is never written to disk or logged.

## Privacy

Halo runs entirely on your Mac. It reads your local Claude Code logs (`~/.claude`)
and your claude.ai session (a hidden WebView; cookies live in the system store).
Its own history — the limit samples and closed windows behind the charts — stays
in `~/.halo` and in this app's preferences. Nothing is sent anywhere except
**Anthropic's own endpoints** and a single **once‑a‑day public exchange‑rate
lookup** for currency conversion.

## Trademark

**"Halo" and its logo are marks of this project.** You are free to fork it under
the GPL, but please **rename your fork** and do not present it as the official
Halo or imply affiliation with the original project.

## Not affiliated with Anthropic

Halo is an **unofficial, independent** project. It is **not** made by, endorsed
by, or affiliated with Anthropic. "Claude" and "Anthropic" are trademarks of
Anthropic, PBC.

## License

[GPL‑3.0‑or‑later](LICENSE) © 2026 Xabi Spacebiker

This program is free software: you can redistribute it and/or modify it under the
terms of the GNU General Public License as published by the Free Software
Foundation, either version 3 of the License, or (at your option) any later
version. It is distributed in the hope that it will be useful, but **WITHOUT ANY
WARRANTY**; without even the implied warranty of MERCHANTABILITY or FITNESS FOR A
PARTICULAR PURPOSE.
