# TouchGuard

[简体中文](README.md) · English

TouchGuard is a native macOS utility that prevents accidental finger touches. **Version 1.3 locks the touchscreen only.** Mouse, trackpad, keyboard and a separate active pen remain unaffected.

## Features

- Touchscreen-only blocking through temporary exclusive access to an independent digitizer using public IOKit HID APIs; no full-screen overlay or global mouse event filter.
- Press and hold the floating icon with a finger for two seconds, then release to unlock.
- Mouse clicks, drags and scrolling remain available, including beneath the floating icon. Use the menu-bar lock to unlock or pause with a mouse.
- Relock after five minutes without touchscreen activity. Mouse usage does not reset the touchscreen idle timer.
- Emergency pause: **Control + Shift + U**, no Fn or Esc required.
- Local-only. Touch coordinates are evaluated transiently while locked to detect the unlock gesture; unlocked monitoring reads contact state only. No keystroke or pointer tracking or network requests.

## Requirements

Apple Silicon, macOS 27.0 or later, one unrotated multi-touch display with an independent absolute-coordinate touchscreen HID device (Digitizer / Touch Screen), and permission for exclusive access. Composite mouse, keyboard, trackpad, and pen devices are excluded. If the hardware cannot be operated independently, TouchGuard fails open instead of blocking the mouse.

## Build

```sh
git clone https://github.com/ra1nzzz/TouchGuard.git
cd TouchGuard
./build.sh
open TouchGuard.app
```

Requires Xcode Command Line Tools with a suitable macOS SDK. The script builds and ad-hoc signs an ARM64 app without third-party dependencies. Launch begins in the paused state.

## Usage

1. Enable protection using the menu-bar lock.
2. If prompted, grant Input Monitoring under System Settings → Privacy & Security and restart TouchGuard.
3. Hold the floating icon with a finger for two seconds, then release; mouse and keyboard remain usable.
4. You may also use the mouse to unlock in the menu bar while preserving the auto-lock timer. Five minutes without touch activity relocks the touchscreen.
5. Press Control + Shift + U, or pause/quit using the menu bar, to release the device and disable auto-lock.

## Validation and safety

```sh
swiftc -swift-version 5 LockState.swift Tests/main.swift -o /tmp/touchguard-tests
/tmp/touchguard-tests

# Optional: briefly obtains and immediately releases touchscreen-only exclusive access.
./TouchGuard.app/Contents/MacOS/TouchGuard --check-touch-device
```

29 state-machine assertions pass. An immediate exclusive open/close was verified on the target touchscreen device. Continuous protection, physical gestures and other hardware configurations require direct testing. Sleep, session changes, display changes, device removal and filter failures cause the app to release the device and pause; process exit also releases HID resources. TouchGuard is an accidental-input guard, not an account security lock.

## Source layout

- `main.swift` — menu-bar controls, floating indicator, independent HID digitizer selection and access, emergency pause.
- `LockState.swift` — touch-only state and timers.
- `Tests/main.swift` — state-machine checks.
- `build.sh`, `Info.plist` — native build and application configuration.
