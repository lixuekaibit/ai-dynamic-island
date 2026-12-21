# AI Dynamic Island

Native macOS Dynamic Island for monitoring running AI apps and coding agents right from the top screen notch, featuring deep `agy CLI` integration, a 5-spectrum lightwave working indicator, real-time Google Translate (EN ⇄ ZH), a unified unhandled center for approvals and 5-second timed-out alerts, and an open local socket protocol for extensions.

![AI Dynamic Island Demo](docs/previews/v3-liquid-command-dock.gif)

## Features

- **Deep Obsidian-Navy Gradient & Native Notch UI**: Built with Swift 6, AppKit non-activating `NSPanel`, behind-window translucency, and SwiftUI spring animations.
  - Panel surfaces render a layered deep-navy vertical gradient (`#0C111A` -> `#080B16` -> `#05060E`) with a cool cyan-blue top-right radial aura, luminous steel-blue border rim, glowing blue-cyan primary buttons, cobalt pill controls, and nested cards accented with a cyan bottom glow edge.
  - Sits flush at the top screen edge on both MacBook notch displays and external monitors without stealing focus from your terminal or editor (key focus activates exclusively while typing in the real-time translation tab).
- **5-Spectrum Lightwave Indicator & Live Status Dots**:
  - Collapsed notch capsule shows AI company logos on the left, an active count pill on the right, and a 9-bar luminous pill lightwave (`#74C7EC` -> `#5E98F9` -> `#969AF4` -> `#E9949F` -> `#EEBD4C`) with per-bar colored bloom dead-center whenever an agent is actively working (0% animation CPU when idle).
  - Expanded dock uses compact 5-bar mini lightwaves for actively working agents and clean color-coded status dots with hover tooltips for standby, approval, error, and idle states.
- **Expanded 3-Tab Command Dock (`452 × 264`)**:
  - **运行中**: Live running-only AI apps and CLI sessions with quick window/terminal focus actions.
  - **实时翻译**: Bidirectional English ⇄ Chinese real-time translation powered by Google Translate (`translate.googleapis.com` `dict-chrome-ex` primary with automatic `clients5.google.com` fallback on HTTP 429 or transient errors). Supports auto language detection, manual direction cycling (`自动中英` / `英 → 中` / `中 → 英`), source/target swap, 350ms debounced translation, one-click copy, and standard `Cmd+C/V/X/A/Z` editing shortcuts.
  - **未处理**: Unified inbox combining blocking approval requests (pinned at the top; click to open the approval card) and notifications that auto-collapsed after 5 seconds without action (click any item to view full details, source, timestamp, trigger quick actions, or mark handled; includes a one-click clear button for reminders that never deletes pending approvals).
- **Live Running-Only Detection & Workspace Deduplication**: Displays only currently running AI applications and CLI sessions.
  - Multi-terminal CLI sessions such as multiple `agy` windows are tracked individually with their workspace directory names while filtering out background daemons (`agy server run`, `agy agentview`).
  - Real-time workspace-counted deduplication merges active deep-integrated `agy` socket sessions with process-detected fallback rows seamlessly without flicker or duplicates.
  - Desktop apps are monitored via event-driven `NSWorkspace` notifications; CLI scans use Darwin kernel APIs (`proc_listallpids`, `proc_pidpath`, `KERN_PROCARGS2`, `PROC_PIDVNODEPATHINFO`) and pause automatically when the display sleeps.
- **Low-Noise `agy CLI` Hooks, Approvals & Final-Result Alerts**: Integrates via official Antigravity lifecycle hooks (`~/.gemini/config/hooks.json`) and a lightweight `aidi-hook-bridge` binary over a local Unix Domain Socket.
  - Routine file reads/edits and safe commands silently keep the working lightwave active without interrupting you.
  - High-risk external pushes (`git push`, publish, etc.), destructive commands (`rm -rf`, `sudo`, etc.), or `BypassSandbox: true` calls trigger a two-stage alert peek followed by a 3-button approval card (`拒绝`, `仅本次允许`, `同类放行`).
  - When a working agent returns its final result (`Stop` when idle or on error, skipping `USER_CANCELED`), a completion card pops down with a gentle macOS `Glass` chime (`Basso` on error), stays visible for 5 seconds (pausing while hovered), offers a one-click `聚焦终端` action, and automatically moves into the `未处理` tab if left unhandled after 5 seconds. Notification sound can be toggled from the menu bar.
  - Strict fail-open safety: if the island app is offline or times out, `aidi-hook-bridge` prints `{}` and exits `0` so `agy` is never blocked.
- **Extensible Local Socket Protocol**: Any external script, agent, or tool can push status updates, approval requests, or custom reminder cards via newline-delimited JSON to `~/Library/Application Support/AIDynamicIsland/island.sock`.

## Architecture

```text
Package.swift
├── Sources/
│   ├── IslandCore/            # Domain models, state machine, GoogleTranslateService, workspace deduplication, approval policy, screen geometry, IPC protocol
│   ├── IslandIPC/             # POSIX AF_UNIX server/client & strict agy camelCase protojson translator
│   ├── IslandDetection/       # Event-driven macOS running AI & multi-session CLI detector, window focus, hooks.json manager
│   ├── IslandUI/              # Non-activating NSPanel (with translate key-focus mode), deep-navy gradient palette, 5-spectrum lightwave, 3-tab Command Dock & RealtimeTranslateView
│   ├── AIDynamicIslandApp/    # App entry point, coordinator, native NSSound chime & companion menu bar status item
│   └── HookBridgeCLI/         # `aidi-hook-bridge` CLI binary invoked by agy hooks.json + demo triggers
├── Tests/
│   ├── IslandCoreTests/       # 41 unit tests (state engine, unhandled queue, Google Translate service & 429 fallback, geometry, models)
│   ├── IslandDetectionTests/  # 12 unit tests
│   └── IslandIPCTests/        # 15 socket & protojson integration tests
└── scripts/
    └── build-app.sh           # Builds release macOS bundle `dist/AIDynamicIsland.app`
```

## Quick Start

### Requirements

- macOS 15.0 or later
- Swift 6.0+ / Xcode Command Line Tools

### Build & Run App Bundle

```bash
./scripts/build-app.sh
open dist/AIDynamicIsland.app
```

To launch with sample agents and an automatic demo approval popup:

```bash
open -n dist/AIDynamicIsland.app --args --demo
```

### Connect `agy CLI` Global Hooks

Click the sparkles icon in the macOS menu bar and choose `安装 agy CLI 全局钩子...`. The app backs up any existing `~/.gemini/config/hooks.json` as `.bak` and merges the `ai-dynamic-island` hook entry without altering other hooks. Start a new `agy` session after installing hooks for live working lightwave and completion alerts.

### Test End-to-End Flows from Terminal

```bash
./dist/AIDynamicIsland.app/Contents/MacOS/aidi-hook-bridge ping
./dist/AIDynamicIsland.app/Contents/MacOS/aidi-hook-bridge demo-working --workspace "$PWD" --duration 5
./dist/AIDynamicIsland.app/Contents/MacOS/aidi-hook-bridge demo-complete --workspace "$PWD" --task "Build & tests passed"
./dist/AIDynamicIsland.app/Contents/MacOS/aidi-hook-bridge demo-approval --command "git push origin main"
./dist/AIDynamicIsland.app/Contents/MacOS/aidi-hook-bridge demo-notice --title "Build Succeeded" --body "All 68 tests passed" --auto-expand
```

### Run Tests

```bash
swift test
```

## UI Exploration Previews

Three design directions were prototyped before selecting and evolving the Command Dock architecture:

| Version | Style | Preview |
| :--- | :--- | :--- |
| V1 | Native Notch Minimal | [v1-notch-minimal.gif](docs/previews/v1-notch-minimal.gif) |
| V2 | Split-Wing Live Telemetry | [v2-split-wing-telemetry.gif](docs/previews/v2-split-wing-telemetry.gif) |
| V3 (Adopted) | Liquid Command Dock | [v3-liquid-command-dock.gif](docs/previews/v3-liquid-command-dock.gif) |
