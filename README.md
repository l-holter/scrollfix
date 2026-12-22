<p align="center">
  <img src="docs/icon.png" width="128" height="128" alt="ScrollFix icon">
</p>

<h1 align="center">ScrollFix</h1>

<p align="center">
  <b>A tiny, self-built replacement for Logi Options+ on macOS.</b><br>
  Mouse scroll direction separate from the trackpad, smooth scrolling, thumb-button gestures,<br>
  and the keyboard's top row: with no vendor software and no account.
</p>

<p align="center">
  <img alt="macOS" src="https://img.shields.io/badge/platform-macOS-000000?logo=apple&logoColor=white">
  <img alt="Swift" src="https://img.shields.io/badge/Swift-one%20file-F05138?logo=swift&logoColor=white">
  <img alt="Dependencies" src="https://img.shields.io/badge/dependencies-none-2ea44f">
  <img alt="UI" src="https://img.shields.io/badge/UI-menu%20bar-5856D6">
</p>

---

## Why

macOS has a single "natural scrolling" switch for the trackpad *and* the mouse, so you can't have
natural scrolling on one and classic scrolling on the other. Logitech's fix is Logi Options+,
which asks for broad control of your Mac. ScrollFix does the parts that matter in about a
thousand lines of Swift that you build yourself and can read in one sitting.

## Features

| | |
|---|---|
| 🖱️ **Per-device scroll direction** | Reverse the mouse wheel (vertical and horizontal separately) while the trackpad keeps its own setting. |
| 🧈 **Smooth scrolling** | Wheel notches become short, eased glides instead of jumpy line steps, with adjustable speed. |
| 👆 **Trackpad-style thumb wheel** | Sideways scrolling is sent as a real swipe gesture, so paging views like Calendar's week view respond to it. |
| 👍 **Thumb-button gestures** | Click for Mission Control; hold and move up, down, left or right for App Windows or switching desktops. Each one can be reassigned. |
| ⌨️ **Top row: media keys or F-keys** | MX Keys / MX Mechanical: volume, brightness and other media keys by default, with Fn for F1–F12, or the other way around. |
| 🔌 **Bluetooth and USB receiver** | Works with devices paired directly or through a Logi Bolt / Unifying receiver, and sets them up again when they reconnect or wake. |
| 🪶 **Menu bar only** | One small menu, no windows, no Dock icon, starts at login. |

## Supported devices

Tested with the **MX Master 3S**, **MX Master 3 for Business**, **MX Keys for Business** and
**MX Mechanical**. Other Logitech HID++ 2.0 mice and keyboards will probably work too.
Scroll reversal and smooth scrolling work with any mouse.

## Install

Requires the Xcode Command Line Tools (`xcode-select --install`).

```sh
git clone git@github.com:l-holter/scrollfix.git
cd scrollfix
./install.sh
```

This builds `~/Applications/ScrollFix.app`, gives it an icon, signs it locally, and adds a
LaunchAgent so it starts at login.

### Permissions

macOS will ask for two permissions. Both are needed:

1. **Privacy & Security → System & App Protection Override** (called *Accessibility* on older
   macOS): add **ScrollFix** and turn on *Control Your Entire Mac and All Apps*. This lets it
   change scroll events and send the Mission Control shortcuts.
2. **Privacy & Security → Input Monitoring**: turn on **ScrollFix**. This lets it talk to the
   Logitech devices (thumb button and keyboard top row).

> [!NOTE]
> The app is signed locally rather than with a developer certificate, so macOS ties these
> permissions to the exact build. After every reinstall, remove ScrollFix from both lists
> with **−**, add it again with **+**, and allow *Quit & Reopen*.

## Settings

Everything is in the menu bar menu (the 🖱️ icon), and changes apply at once:

- **Mouse Scrolling:** Reverse Vertical, Reverse Horizontal, Smooth Scrolling, Thumb Wheel
  Scrolls Like Trackpad, and Scroll Speed (Slow, Medium, Fast, Very Fast)
- **Thumb Button:** an action for Click and for each Hold + Move direction, and the Gesture
  Distance
- **Keyboard:** Top Row: Media Keys (Fn for F1–F12)

<details>
<summary><b>Fine-tuning from Terminal</b></summary>

<br>

A few extra settings have no menu item. Change one with `defaults write`, then restart ScrollFix:

```sh
defaults write local.scrollfix scrollGlide -float 0.2
launchctl kickstart -k gui/$(id -u)/local.scrollfix
```

| Key | Default | What it does |
|---|---|---|
| `scrollAccel` | `2.0` | Extra speed for fast, repeated wheel notches (`1` = none) |
| `scrollGlide` | `0.14` | Share of the remaining glide scrolled each frame (higher = shorter glide) |
| `scrollUseDelta` | `false` | Scale by macOS's own (very steep) wheel acceleration |
| `swipeEndDelay` | `0.05` | Seconds without thumb-wheel movement before a swipe ends |
| `swipeScale` | `1.0` | Multiplier on the thumb wheel's swipe distance |
| `swipeAccelScale` | `0.01` | How far a thumb-wheel swipe moves paging views like Calendar's week view |
| `swipeMomentum` | `false` | Coast after a thumb-wheel swipe, like lifting your fingers off a trackpad |
| `swipeFriction` | `0.95` | How quickly that coast slows down (higher = longer coast) |
| `actionGap` | `0.4` | Minimum seconds between thumb-button actions, so desktop switches aren't dropped mid-animation |

</details>

## How it works

All of the code is in [`main.swift`](main.swift).

- **Scrolling:** a Core Graphics event tap sees every scroll event. Trackpads send
  *continuous* events and mouse wheels send *discrete* ones, so only the mouse is touched.
  Smooth scrolling swallows each notch and plays it back as small pixel scrolls at 120 Hz.
- **Thumb wheel:** each burst of sideways scrolling is sent the way a trackpad sends a
  two-finger swipe: a gesture that begins, moves and ends, including the accelerated and raw
  deltas that paging views such as Calendar's week view move by.
- **Thumb button and keyboard:** Logitech devices only report the gesture button, or switch
  the top row, when software asks them to over Logitech's **HID++ 2.0** protocol. ScrollFix
  sends those few requests itself through IOKit, and sends them again whenever a device
  reconnects.
- **Actions:** Mission Control, App Windows and desktop switching use the standard macOS
  keyboard shortcuts (⌃↑, ⌃↓, ⌃←, ⌃→), so they need to be enabled in
  *System Settings → Keyboard → Keyboard Shortcuts → Mission Control*.

## Privacy

ScrollFix makes no network connections, keeps no logs and stores nothing except its own
settings. A Bluetooth keyboard delivers keystrokes on the same channel as HID++ replies;
ScrollFix discards those on arrival without looking at them.

## Uninstall

```sh
./uninstall.sh
```

Then remove ScrollFix from **System & App Protection Override** and **Input Monitoring**.

## Acknowledgements

The HID++ details come from the excellent open-source work in
[Solaar](https://github.com/pwr-Solaar/Solaar) and
[lazy-mouse](https://github.com/RRY/lazy-mouse).

---

<sub>Not affiliated with or endorsed by Logitech. Logitech, Logi, MX Master, MX Keys and Logi Options+ are trademarks of Logitech.</sub>
