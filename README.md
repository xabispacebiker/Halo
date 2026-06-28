# Halo — Claude metrics for macOS

Halo is a native macOS menu‑bar app that shows your **Claude usage at a glance**:

- your **claude.ai subscription limits** (5‑hour session and 7‑day weekly), read
  from your signed‑in session;
- your **local Claude Code stats** — tokens, estimated cost, lines, files,
  streaks, cost trends, and response‑time by hour of day — from `~/.claude`;
- and, optionally, your **developer‑API usage and real $ cost** from
  `api.anthropic.com`, via an Admin API key.

Built in **SwiftUI + AppKit**. Tiny (~1.5 MB), no Electron.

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

<p align="center"><sub>Live menu-bar gauge — inner ring = 5-hour session, outer ring = 7-day weekly.</sub></p>
<p align="center">
  <img src="docs/screenshots/menubar.png"   alt="Menu-bar gauge"                   width="360">
</p>

## Features

- **Live menu‑bar gauge** — inner ring = 5‑hour session %, outer ring = 7‑day
  weekly %, colour‑coded green → coral → red, with an optional `s·w` readout.
- **Usage** — subscription 5h/7d limits and weekly‑by‑model; or **developer‑API
  mode** (cost + tokens, by model) read from the Anthropic Admin API. Toggle the
  mode from the `⋯` menu.
- **Code / Trends / Spotlight** — local Claude Code metrics: today / this week,
  a swipeable Trends carousel (daily cost · by‑project · response‑time), and a
  Spotlight summary.
- **Configurable notifications** — per‑metric, per‑model thresholds.
- **Currency** — follows your system currency with live daily exchange rates.
- **6 languages** — follows the system language (EN/ES/FR/DE/IT/PT).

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
subscription usage. Local Code/Trends/Speed work with no sign‑in.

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
Nothing is sent anywhere except **Anthropic's own endpoints** and a single
**once‑a‑day public exchange‑rate lookup** for currency conversion.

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
