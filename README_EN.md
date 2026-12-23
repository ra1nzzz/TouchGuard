# TouchGuard

[简体中文](README.md) · English

TouchGuard is a lightweight native macOS utility that prevents accidental screen touches while keeping the display visible. It provides a single floating unlock control and leaves keyboard input available.

## Features

- Transparent full-screen shields for direct touch, with Quartz event filtering for ordinary mouse and trackpad input.
- Press and hold the floating icon for two seconds, then release to unlock.
- Relock after five minutes without touchscreen or pointer activity; tap the floating icon to relock immediately.
- Emergency pause: **Control + Shift + U**. No Fn or Escape required.
- Local Swift/AppKit implementation. No network requests or recording of keystrokes, touch coordinates, or pointer trails.

## Requirements

Apple Silicon. Full direct-touch shielding requires macOS 27.3 or later; earlier macOS releases have limited, unverified compatibility with mouse and trackpad filtering. Building requires Xcode Command Line Tools with an appropriate macOS SDK.

## Build

```sh
git clone https://github.com/ra1nzzz/TouchGuard.git
cd TouchGuard
./build.sh
open TouchGuard.app
```

The script builds and ad-hoc signs an ARM64 app without third-party dependencies. On launch, protection is paused until you enable it in the menu bar.

## Usage

1. Choose **开启防误触** (Enable TouchGuard) from the menu-bar lock.
2. Grant Accessibility permission under **System Settings → Privacy & Security**.
3. On direct-touch devices, grant Input Monitoring if prompted for touchscreen idle detection.
4. Hold the floating icon for two seconds and release to unlock. **Control + Shift + U** pauses protection and automatic relocking.
5. TouchGuard relocks after five minutes of inactivity, or when you tap the floating icon while unlocked.

Automatic relocking waits for evidence of digitizer contact on direct-touch displays to avoid relocking while touch activity cannot be reliably observed.

## Tests

```sh
swiftc -swift-version 5 LockState.swift Tests/main.swift -o /tmp/touchguard-tests
/tmp/touchguard-tests
```

27 state-machine assertions cover long-press timing, premature release, dragging out of the icon, idle relocking, emergency pause, and touch-activity timing. Physical touchscreen behavior, system gestures and permission handling require validation on the target device.

## Scope

TouchGuard guards against accidental input; it is not an account security lock. System security screens, hardware buttons and certain system-managed gestures may bypass filtering. Protection pauses on sleep, session changes, display changes or filter failure.

## Source layout

- `main.swift` — menu bar, floating control, shields, event filter, emergency shortcut and digitizer activity.
- `LockState.swift` — lock state and timers.
- `Tests/main.swift` — state-machine checks.
- `build.sh` and `Info.plist` — native build and app configuration.
