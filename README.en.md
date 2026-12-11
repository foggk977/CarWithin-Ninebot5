# CarWithin (trimmed: Browser + Ninebot 5-inch)

[简体中文](README.md) · **English**

[![Platform: iOS 16.0+](https://img.shields.io/badge/iOS-16.0%2B-blue)](#download-and-install) [![Outputs](https://img.shields.io/badge/outputs-Browser%20%2B%20Ninebot%205-inch-brightgreen)](#current-outputs)

> This is a trimmed branch of [xmz28/CarWithin](https://github.com/xmz28/CarWithin): **only two outputs remain — Browser and Ninebot 5-inch**. All other vehicles, brands and protocol outputs (CFMOTO, Zeeho, Tailing, Kove, Honda, Vmoto, Zontes, QJMotor, Shouqu, Regal Raptor, Haojue, ZXMOTO, Benelli, Moto Morini, plus CarLife / CarLink / AirPlay) were removed from source, project files and docs.

Kept features: Ninebot 5-inch H.264 casting (848×480 / 30 FPS / UDP 5012·5013), Ninebot Bluetooth pairing and auto-wake, BMS battery card compositing, Live Activity, browser LAN casting (HTTP / HTTPS), Wi-Fi presets, diagnostic logs and update checks.

## Current outputs

| Output | Purpose | Key details |
| --- | --- | --- |
| **Browser** | Receive video in a browser on a tablet / PC / head unit on the same LAN | HTTP 9888 (MSE), HTTPS 9889 (WebCodecs), touch pass-through and Wi-Fi audio |
| **Ninebot 5-inch** | Cast to the Ninebot 5-inch instrument | 848×480, H.264 Baseline, 30 FPS, UDP 5012 / 5013; BMS card compositing |

"Settings → Current Output" offers only these two, persisting as `0` (Browser) and `5` (Ninebot 5-inch) — the old raw values are preserved to avoid mis-restored selections after upgrading.

![CarWithin connection diagram](docs/images/carwithin-connections-en.png)

## Download and install

Get the IPA from this repository's [GitHub Releases](https://github.com/xmz28/CarWithin/releases). This code is the trimmed branch; use the upstream release if you need the full multi-vehicle build.

- Download `CarWithin-1.1.2-unsigned.ipa` and sign/install it with your sideloading tool. **Keep the same Bundle ID and signing setup when updating** to retain Wi-Fi presets and vehicle records.
- Requires iOS / iPadOS 16.0+ (arm64). The app uses private iOS APIs; compatibility may need re-verification after system updates.

## Quick start

1. **Join a Wi-Fi**: the iPhone running CarWithin must be on a Wi-Fi network first (no internet required; for the instrument, join its own hotspot). Save the network name and password under "Wi-Fi & Network".
2. **Pick an output and start**:
   - **Browser**: select "Browser", enable the "LAN receiver page", start CarPlay, then open the displayed HTTP address on the receiving device.
   - **Ninebot 5-inch**: select "Ninebot 5-inch", join the instrument Wi-Fi, set the instrument IP in "Output Settings" (default `192.168.1.1`). Pair the vehicle via "Ninebot Vehicle Pairing" on first use to enable auto-wake, then start CarPlay.
3. **Stop sharing**: the LAN receiver page has no authentication — use it only on trusted networks and stop CarPlay when done.

## Browser: HTTP, HTTPS and audio

| Method | Use case | Default port |
| --- | --- | --- |
| HTTP | First connection, troubleshooting, MSE playback | `9888` |
| HTTPS | WebCodecs-capable browsers, lower latency | `9889` |

- **Low-latency HTTPS**: open the HTTP receiver page, tap "Configure HTTPS", verify the certificate fingerprint from the iPhone log, then install and trust the local root certificate. See [HTTPS setup](HTTPS-SETUP.md) for `sslip.io` / `DuckDNS`.
- **Audio**: "iPhone output" (default) uses the speaker / Bluetooth; "Wi-Fi audio" plays sound in the browser after restarting CarPlay (calls and Siri stay on the iPhone).
- **Picture**: defaults to "follow head unit", matching the first browser window. If the picture is stretched or black, use a fixed resolution, 30 FPS and H.264, and adjust the "CarPlay display area" margins.

## Ninebot 5-inch instrument

- **Connection**: instrument Wi-Fi (UDP 5012 / 5013), default IP `192.168.1.1`; start CarWithin first, then optionally open the Ninebot app.
- **Bluetooth vehicle**: after pairing under "Ninebot Vehicle Pairing", the instrument auto-wakes, navigation-start is confirmed, and casting recovers after disconnection.
- **Battery card**: enable a BMS under "Settings → Battery & BMS" (read-only); the card is composited into the instrument feed and Live Activity. See [ANT BMS display](docs/ant-bms-display.md) and [BMS protocols](docs/bms-protocols.md).
- **Port conflict**: if you see `bind …:5012 failed: Address already in use`, fully quit the Ninebot casting app and other casting apps, then retry.

## FAQ

- **Stuck on "Connecting to CarPlay"**: wait ~5 seconds for the hint; confirm the saved Wi-Fi name/password, toggle iPhone Wi-Fi, and grant Local Network permission under iOS Settings → Privacy & Security → Local Network.
- **Page won't open / black screen**: ensure CarPlay is running and the LAN receiver page is enabled, both devices are on the same network; try HTTP first, then switch to H.264, a lower fixed resolution and 30 FPS.
- **No instrument picture**: confirm the iPhone is on the instrument hotspot, the instrument is on its casting page, and no other app holds the port; enter the instrument's real IP if auto-discovery fails.
- **Updates & feedback**: "Settings → About → Check for Updates" downloads a verified IPA; report issues via "Settings → Feedback" or [GitHub Issues](https://github.com/xmz28/CarWithin/issues), including device, OS version, output mode and log excerpts (redact personal info).

## Source and build

Layout: `App/` (main app), `Sources/TDSCarKitCore/` (core library), `ProjectionWidget/` (Live Activity), `TDSCarKit.xcodeproj`. See [SOURCE-BUILD.md](SOURCE-BUILD.md). `Tools/generate_project.py` regenerates the Xcode project.

CarWithin is based on `tds-car-kit` and distributed under **AGPL-3.0-only**; third-party components keep their own licenses (see [LICENSE](LICENSE) and [THIRD_PARTY_NOTICES.txt](THIRD_PARTY_NOTICES.txt)). CarWithin is not affiliated with Apple.

Copyright © 2026 xmz28
