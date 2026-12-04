<div align="center">

# 📡 Sonar

**The pulse of your network, one glance away in the macOS menu bar.**

A tiny native app that pings your hosts and shows their state as a colour-coded network indicator.
No root. No dependencies. One Swift file.

![macOS 13+](https://img.shields.io/badge/macOS-13%2B-black?logo=apple)
![Swift](https://img.shields.io/badge/Swift-5-orange?logo=swift)
![License: MIT](https://img.shields.io/badge/license-MIT-green)

**English** · [Українська](README.uk.md)

[![Download](https://img.shields.io/badge/Download-Sonar.dmg-2ea44f?style=for-the-badge&logo=apple&logoColor=white)](https://github.com/iCra5h/sonar-macos/releases/latest/download/Sonar.dmg)

</div>

---

Is the VPN up? Did the uplink flap? Is that router still alive?

Sonar answers without a terminal, a dashboard or a browser tab. It sits in the menu bar as a small three-node network icon, and the **colour of that icon is the state of your hosts**:

| Indicator | Meaning |
|---|---|
| 🟢 Green | Everything replies to ICMP |
| 🔴 Red | A host is down (after N failed pings in a row) |
| 🟠 Orange | Packet loss, or latency above your threshold |
| ⚪ Grey | Paused, or no data yet |

Click the icon to open a live panel with every host, a sparkline of its last 60 probes, current and average latency, packet loss, and how long it has been down.

## Why Sonar

- **Quiet by design.** It goes red only after *N* consecutive failures, so one dropped packet does not cry wolf.
- **Honest.** You see real history: a sparkline per host, losses marked in red, latency next to it.
- **Tells you when it matters.** Native macOS notifications and optional sounds when a host drops and when it comes back, including *how long* it was down.
- **Light.** Native SwiftUI, one source file, no third-party code, no root. It drives the system `/sbin/ping`.

## Features

- Multiple hosts: IPv4, IPv6 and domain names. Type an address in the panel and press Enter.
- Per-host sparkline, current and average latency, loss percentage, downtime counter
- Optional orange state above a latency threshold you choose
- Overall indicator mode: red when *any* host is down, or only when *all* of them are
- Optional latency of the first host shown right in the menu bar
- Pause, **Ping now**, enable/disable a host, copy its address, launch at login
- Interface in English, Русский and Українська (follows the system language by default)
- Themes: System, Light, Dark and pure Black
- Alarm sound that repeats every 10 s – 5 min while a host stays down (choose the sound and the interval)

## Install

### Download

Get `Sonar.dmg` from the [Releases](../../releases) page, open it and drag **Sonar** to **Applications**.

The app is ad-hoc signed and not notarized, so macOS may block the first launch. Right-click the app → **Open**, or run:

```bash
xattr -dr com.apple.quarantine /Applications/Sonar.app
```

### Build from source

Requires macOS 13+ and the Xcode Command Line Tools (`xcode-select --install`).

```bash
git clone https://github.com/iCra5h/sonar-macos.git
cd sonar-macos
./build.sh
open Sonar.app
```

`build.sh` compiles `Sonar.swift`, generates the app icon from `icon.swift`, ad-hoc signs the bundle and produces `Sonar.dmg`.

## Settings

| Setting | What it does |
|---|---|
| Interval | 1–60 s between probes |
| Reply timeout | 0.5–5 s |
| Red after N failures | Debounce against single lost packets |
| Orange above X ms | Latency warning (0 = off) |
| Overall indicator | Any host down vs. all hosts down |
| Notifications / Sound | Alerts on state changes; alarm sound, repeat while down |
| Theme | System / Light / Dark / Black |
| Show latency in menu bar | RTT of the first host |
| Launch at login | Start with macOS |
| Language | English / Русский / Українська |

## How it works

For each enabled host Sonar runs one `ping -c 1` per interval, parses the round-trip time and keeps a rolling window of the last 60 probes. The state comes from consecutive failures and the latency threshold. Host names are validated and passed to `ping` as a single argument, never through a shell. IPv6 literals use `/sbin/ping6`.

## Ideas

Not implemented yet: TCP/HTTP checks, per-host thresholds, history export, custom menu bar icons.

## License

MIT — see [LICENSE](LICENSE).
