# NotchFlow

<div align="center">

**A lightweight, pure-black Dynamic Island & productivity hub built for the macOS Notch**  
**Music & Synced Lyrics · Native HUD Replacement · Per-App Volume Mixer · AI Agent Monitor · Pomodoro · System Stats**

[![macOS](https://img.shields.io/badge/macOS-14.2%2B-black?logo=apple)](https://www.apple.com/macos/)
[![Swift](https://img.shields.io/badge/Swift-5.10%2B-FA7343?logo=swift)](https://swift.org/)
[![Dependencies](https://img.shields.io/badge/Dependencies-0%20External-success)](#project-structure)
[![License](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)

English | [简体中文](README.md)

</div>

---

## Overview

**NotchFlow** is a native macOS notch utility written in pure **SwiftUI, AppKit, Core Audio, and IOKit** with **zero third-party Swift package dependencies**. It transforms your MacBook's hardware camera notch into a matte-black (`#000000`), borderless interactive hub for music playback, system HUD replacement, per-app volume mixing, AI coding agent monitoring, Pomodoro focus sessions, clipboard history, and live hardware telemetry.

---

## Screenshots

<div align="center">
  <img src="docs/screenshots/compact-notch.png" alt="Compact Notch: Agent & Music Wave" width="520" />
  <br />
  <sub><b>Compact Mode</b>: Ultra-narrow left wing leaves browser menus unobstructed while showing live status</sub>
</div>

<br />

<table>
  <tr>
    <td align="center" width="50%">
      <img src="docs/screenshots/music-player.png" alt="Music Player & Dynamic Accent" width="420" />
      <br />
      <sub><b>NetEase Player &amp; Dynamic Album Accent</b></sub>
    </td>
    <td align="center" width="50%">
      <img src="docs/screenshots/music-lyrics.png" alt="Synced Bilingual Lyrics" width="420" />
      <br />
      <sub><b>Synced Bilingual LRC Lyrics</b></sub>
    </td>
  </tr>
  <tr>
    <td align="center" width="50%">
      <img src="docs/screenshots/audio-mixer.png" alt="System HUD & Per-App Mixer" width="420" />
      <br />
      <sub><b>System Controls &amp; Per-App Mixer</b> (Core Audio Process Taps)</sub>
    </td>
    <td align="center" width="50%">
      <img src="docs/screenshots/agent-monitor.png" alt="AI Agent Monitor" width="420" />
      <br />
      <sub><b>AI Agent Monitor</b> (Concurrent Tasks &amp; Approval Alerts)</sub>
    </td>
  </tr>
  <tr>
    <td align="center" colspan="2">
      <img src="docs/screenshots/pomodoro.png" alt="Pomodoro Focus Timer" width="420" />
      <br />
      <sub><b>Pomodoro Focus Timer</b></sub>
    </td>
  </tr>
</table>

---

## Features

- **Borderless Matte-Black Notch & Asymmetric Wings**
  - Seamlessly blends into the physical notch with top concave ears and zero outer borders or drop shadows.
  - Ultra-narrow `38pt` left wing (prioritizing Agent > Album Art > Focus Ring > Keep-Awake) so top menu bar items in browsers and apps are never covered.
  - Hover/click to expand, pin open, switch tabs with **two-finger horizontal trackpad swipes**, and avoid the `32pt` top menu-bar hit band to prevent conflicts with menu bar organizers.
- **NetEase Cloud Music + Synced Lyrics (Browser-Video Safe)**
  - Combines optional `media-control` streaming, Accessibility inspection, and **Core Audio per-process audio output detection** so the music notch stays visible even when browser videos (Bilibili, YouTube, etc.) steal macOS Now Playing, and hides cleanly when music is paused or quit.
  - HD album cover lookup, dynamic accent colors, playback order cycling, and live synced LRC lyrics.
- **System HUD Takeover & Per-App Volume Mixer**
  - Intercepts hardware volume/brightness keys via `CGEventTap` and displays a separate row below the notch instead of macOS's bulky center HUD.
  - Adjust volume (`0%–150%`) and mute individual audio-producing apps independently via **macOS 14.2+ Core Audio Process Taps**—no virtual audio kernel extensions required.
- **Multi-Session AI Agent Monitor**
  - Zero-config local log sniffing for **Antigravity** and **Codex CLI** (tracking multiple concurrent tasks independently) plus an embedded loopback HTTP API on `127.0.0.1:47891`.
  - Real-time authorization/approval detection with priority drop-down alerts (showing actual task titles and auto-dismissing once approved), plus once-per-task completion alerts with gentle system sounds.
- **Focus & Utilities**
  - **Pomodoro Timer**: Focus, Short Break, and Long Break presets with quick `-5`/`+5` min adjustment and minimal compact countdown.
  - **On-Demand Performance Dashboard**: CPU, Memory, GPU, Disk, Network throughput, and Battery health—zero polling overhead when closed.
  - **Clipboard History** (text & images), **Keep-Awake** (`IOPMAssertion`), **System Screen Recorder** launcher, and **Launch at Login**.

---

## Requirements

- **macOS**: 14.2 (Sonoma) or later (Apple Silicon recommended)
- **Toolchain**: Xcode 15+ or Apple Command Line Tools (`swift` 5.10+)
- **Optional**: [`media-control`](https://github.com/ungive/media-control) for faster media metadata streaming:
  ```bash
  brew install media-control
  ```

---

## Build & Install

```bash
git clone https://github.com/yydsunn42/NotchFlow.git
cd NotchFlow
bash build_app.sh
cp -R NotchFlow.app /Applications/
open /Applications/NotchFlow.app
```

---

## Permissions and Online Features

Clipboard history stays in memory. You can pause recording from the menu bar. Online lyrics and artwork lookup is enabled by default and sends the track title and artist to NetEase, with Apple iTunes and LRCLIB as fallbacks. You can turn it off from the menu bar.

- **Accessibility / Device Control & Data Access**: Required to intercept hardware volume/brightness keys and inspect NetEase Cloud Music track metadata.
- **System Audio Recording Only**: Required by macOS 14.2+ Core Audio Process Taps to mix per-app volumes.
- **Automation (Optional)**: Used only if you disable NetEase-only mode and control Apple Music / Spotify.

---

## AI Agent Integration (`127.0.0.1:47891`)

Push live status updates from any CLI tool or CI script:

```bash
curl -s -X POST http://127.0.0.1:47891/api/agent/status \
  -H 'Content-Type: application/json' \
  -d '{"id":"task-1","agent":"codex","status":"running","title":"Running test suite","detail":"Step 2/3"}'
```

Supported statuses: `"running"`, `"waiting"`, `"done"`, `"error"`, `"idle"`.  
Ready-to-use hook examples are bundled in [`integrations/`](integrations/).

---

## Project Structure

- `Package.swift` — SwiftPM manifest (zero external packages)
- `build_app.sh` — Release build, procedural `.icns` generation, Info.plist & ad-hoc bundle signing
- `integrations/` — Antigravity & Codex CLI reporter hooks
- `Sources/NotchFlow/App/` — App lifecycle, status bar menu, shared `AppState` & alert queue
- `Sources/NotchFlow/Notch/` — Hardware notch geometry, borderless `NotchShape`, `NSPanel` & swipe gestures
- `Sources/NotchFlow/Services/` — Media, lyrics, Core Audio mixer, HUD tap, Agent monitor, telemetry, clipboard & Pomodoro
- `Sources/NotchFlow/Views/` — Compact wings & expanded SwiftUI panels

---

## License

Released under the [MIT License](LICENSE).
