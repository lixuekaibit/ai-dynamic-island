# AI Dynamic Island

Native macOS Dynamic Island for monitoring running AI apps and coding agents right from the top screen notch, with deep `agy CLI` integration, live working soundwave indicator, final-result completion alerts with system chime, and an open local socket protocol for future extensions.

![AI Dynamic Island Demo](docs/previews/v3-liquid-command-dock.gif)

## Features

- **Native macOS Notch & Frosted Glass UI**: Built with Swift 6, AppKit non-activating `NSPanel`, `NSVisualEffectView` behind-window frosted glass (`hudWindow`), and SwiftUI spring animations. Sits flush at the top screen edge on both MacBook notch displays and external monitors without stealing focus from your terminal or editor.
- **Live Working Soundwave & Minimal Status Dots**:
  - Collapsed notch capsule shows AI company logos on the left, an active count pill on the right, and a wide 12-bar animated soundwave dead-center whenever an agent is actively working (0% animation CPU when idle).
  - Expanded dock uses clean color-coded status dots with hover tooltips: glowing cyan-blue for working, emerald green for active/standby, amber for awaiting approval, coral red for error, and soft gray for idle/completed.
- **Live Running-Only Detection & Workspace Deduplication**: Displays only currently running AI applications and CLI sessions.
  - Multi-terminal CLI sessions such as multiple `agy` windows are tracked individually with their workspace directory names while filtering out background daemons (`agy server run`, `agy agentview`).
  - Real-time workspace-counted deduplication merges active deep-integrated `agy` socket sessions with process-detected fallback rows seamlessly without flicker or duplicates.
  - Desktop apps are monitored via event-driven `NSWorkspace` notifications; CLI scans use Darwin kernel APIs (`proc_listallpids`, `proc_pidpath`, `KERN_PROCARGS2`, `PROC_PIDVNODEPATHINFO`) and pause automatically when the display sleeps.
- **Low-Noise `agy CLI` Hooks, Approvals & Final-Result Alerts**: Integrates via official Antigravity lifecycle hooks (`~/.gemini/config/hooks.json`) and a lightweight `aidi-hook-bridge` binary over a local Unix Domain Socket.
  - Routine file reads/edits and safe commands silently keep the working soundwave active without interrupting you.
  - High-risk external pushes (`git push`, publish, etc.), destructive commands (`rm -rf`, `sudo`, etc.), or `BypassSandbox: true` calls trigger a two-stage alert peek followed by a 3-button approval card (`拒绝`, `仅本次允许`, `同类放行`).
  - When a working agent returns its final result (`Stop` when idle or on error, skipping `USER_CANCELED`), a frosted emerald completion card pops down with a gentle macOS `Glass` chime (`Basso` on error), stays visible for 5 seconds (pausing while hovered), offers a one-click `聚焦终端` action, and collapses back cleanly. Notification sound can be toggled from the menu bar.
  - Strict fail-open safety: if the island app is offline or times out, `aidi-hook-bridge` prints `{}` and exits `0` so `agy` is never blocked.
- **Extensible Local Socket Protocol**: Any external script, agent, or tool can push status updates, approval requests, or custom reminder cards via newline-delimited JSON to `~/Library/Application Support/AIDynamicIsland/island.sock`.

## Architecture

```text
Package.swift
├── Sources/
│   ├── IslandCore/            # Domain models, state machine, workspace deduplication, approval policy, screen geometry, IPC protocol
│   ├── IslandIPC/             # POSIX AF_UNIX server/client & strict agy camelCase protojson translator
│   ├── IslandDetection/       # Event-driven macOS running AI & multi-session CLI detector, window focus, hooks.json manager
│   ├── IslandUI/              # Non-activating NSPanel, frosted glass backdrop, 12-bar working waveform, Liquid Command Dock views
│   ├── AIDynamicIslandApp/    # App entry point, coordinator, native NSSound chime & companion menu bar status item
│   └── HookBridgeCLI/         # `aidi-hook-bridge` CLI binary invoked by agy hooks.json + demo triggers
├── Tests/
│   ├── IslandCoreTests/       # 31 unit tests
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

Click the sparkles icon in the macOS menu bar and choose `安装 agy CLI 全局钩子...`. The app backs up any existing `~/.gemini/config/hooks.json` as `.bak` and merges the `ai-dynamic-island` hook entry without altering other hooks. Start a new `agy` session after installing hooks for live working waveform and completion alerts.

### Test End-to-End Flows from Terminal

```bash
./dist/AIDynamicIsland.app/Contents/MacOS/aidi-hook-bridge ping
./dist/AIDynamicIsland.app/Contents/MacOS/aidi-hook-bridge demo-working --workspace "$PWD" --duration 5
./dist/AIDynamicIsland.app/Contents/MacOS/aidi-hook-bridge demo-complete --workspace "$PWD" --task "Build & tests passed"
./dist/AIDynamicIsland.app/Contents/MacOS/aidi-hook-bridge demo-approval --command "git push origin main"
./dist/AIDynamicIsland.app/Contents/MacOS/aidi-hook-bridge demo-notice --title "Build Succeeded" --body "All 58 tests passed" --auto-expand
```

### Run Tests

```bash
swift test
```

## UI Exploration Previews

Three design directions were prototyped before selecting and evolving the frosted-glass Liquid Command Dock architecture:

| Version | Style | Preview |
| :--- | :--- | :--- |
| V1 | Native Notch Minimal | [v1-notch-minimal.gif](docs/previews/v1-notch-minimal.gif) |
| V2 | Split-Wing Live Telemetry | [v2-split-wing-telemetry.gif](docs/previews/v2-split-wing-telemetry.gif) |
| V3 (Adopted) | Liquid Command Dock (Frosted Glass) | [v3-liquid-command-dock.gif](docs/previews/v3-liquid-command-dock.gif) |
