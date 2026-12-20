# AI Dynamic Island

Native macOS Dynamic Island for monitoring running AI apps and coding agents right from the top screen notch, with deep blocking approval integration for Antigravity CLI (`agy`) and an open local socket protocol for future extensions.

![AI Dynamic Island Demo](docs/previews/v3-liquid-command-dock.gif)

## Features

- **Native macOS Notch & Frosted Glass UI**: Built with Swift 6, AppKit non-activating `NSPanel`, `NSVisualEffectView` behind-window frosted glass, and SwiftUI spring animations. Sits flush at the top edge on both MacBook notch displays and external monitors without stealing focus from your terminal or editor.
- **Live Running-Only Detection**: Displays only currently running AI applications and CLI sessions, never cluttering the bar with stopped or uninstalled tools.
  - Collapsed capsule shows AI company logos for running agents plus an active count pill.
  - Multi-terminal CLI sessions such as multiple `agy` windows are tracked individually with their workspace directory names while filtering out background daemons (`agy server run`, `agy agentview`).
  - Desktop apps are monitored via event-driven `NSWorkspace` notifications; CLI scans use Darwin kernel APIs (`proc_listallpids`, `proc_pidpath`, `KERN_PROCARGS2`, `PROC_PIDVNODEPATHINFO`) and pause automatically when the display sleeps.
- **Deep `agy CLI` Approval Loop**: Integrates via official Antigravity lifecycle hooks (`~/.gemini/config/hooks.json`) and a lightweight `aidi-hook-bridge` binary over a local Unix Domain Socket.
  - Two-stage alert peek followed by an automatic approval card showing tool name, workspace, risk level badge, and monospace command preview.
  - Three-state native decisions: Deny (`拒绝`), Allow Once (`仅本次允许`), and Allow Similar (`同类放行` with session rule matching and `permissionOverrides`).
  - Strict fail-open safety: if the island app is not running or a hook times out, `aidi-hook-bridge` emits `{}` and exits `0` so `agy` is never blocked.
- **Extensible Reminder & Agent Protocol**: Any external script, agent, or tool can push status updates, approval requests, or custom reminder cards via newline-delimited JSON to the local Unix Domain Socket (`~/Library/Application Support/AIDynamicIsland/island.sock`).

## Architecture

```text
Package.swift
├── Sources/
│   ├── IslandCore/            # Domain models, state machine, approval policy, screen geometry, IPC protocol
│   ├── IslandIPC/             # POSIX AF_UNIX server/client & strict agy camelCase protojson translator
│   ├── IslandDetection/       # Event-driven macOS running AI & multi-session CLI detector, window focus, hooks.json manager
│   ├── IslandUI/              # Non-activating NSPanel, frosted glass backdrop, SwiftUI Liquid Command Dock views
│   ├── AIDynamicIslandApp/    # App entry point, coordinator & companion menu bar status item
│   └── HookBridgeCLI/         # `aidi-hook-bridge` CLI binary invoked by agy hooks.json + demo triggers
├── Tests/
│   ├── IslandCoreTests/       # 20 unit tests
│   ├── IslandDetectionTests/  # 12 unit tests
│   └── IslandIPCTests/        # 13 socket & protojson integration tests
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

Click the sparkles icon in the macOS menu bar and choose `安装 agy CLI 全局钩子...`. The app backs up any existing `~/.gemini/config/hooks.json` as `.bak` and merges the `ai-dynamic-island` hook entry without altering other hooks.

### Test End-to-End Blocking Approval from Terminal

```bash
./dist/AIDynamicIsland.app/Contents/MacOS/aidi-hook-bridge ping
./dist/AIDynamicIsland.app/Contents/MacOS/aidi-hook-bridge demo-approval --command "git push origin main"
./dist/AIDynamicIsland.app/Contents/MacOS/aidi-hook-bridge demo-notice --title "Build Succeeded" --body "All 45 tests passed" --auto-expand
```

### Run Tests

```bash
swift test
```

## UI Exploration Previews

Three design directions were prototyped before selecting the Liquid Command Dock architecture:

| Version | Style | Preview |
| :--- | :--- | :--- |
| V1 | Native Notch Minimal | [v1-notch-minimal.gif](docs/previews/v1-notch-minimal.gif) |
| V2 | Split-Wing Live Telemetry | [v2-split-wing-telemetry.gif](docs/previews/v2-split-wing-telemetry.gif) |
| V3 (Adopted) | Liquid Command Dock (Frosted Glass) | [v3-liquid-command-dock.gif](docs/previews/v3-liquid-command-dock.gif) |
