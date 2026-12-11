# Ninebot 5-inch Dashboard Connection Steps

**English** · [简体中文](README.md) · [Back to Project Home](../../README.en.md)

The trimmed CarWithin supports exactly one dashboard output: **Ninebot 5-inch** (848×480 @ 30 FPS, H.264 Baseline, UDP 5012 / 5013). See the [project home](../../README.en.md#browser-httphttps-and-audio) for browser output.

All dashboard casting requires **joining the dashboard's own Wi-Fi on the iPhone first** (and saving it under Wi-Fi & Network or Wi-Fi Presets). Audio stays on the iPhone speaker or paired Bluetooth headset/helmet, and touch stays on the iPhone.

## Ninebot 5-inch

- **Default IP**: `192.168.1.1`; after selecting "Ninebot 5-inch" under Current Output, confirm the instrument IP in Output Settings.
- **Paired vehicle**: complete Bluetooth pairing under "Settings → Ninebot Vehicle Pairing" and select the vehicle to enable auto-wake, navigation-start confirmation and recovery after disconnection.
- **Unpaired vehicle**: tap "Start Local CarPlay" in CarWithin; if there is no picture, keep CarWithin running and start casting/navigation in the Ninebot app. Once the dashboard shows video, you can dismiss the Ninebot app (whether it must stay in the background depends on firmware).
- Lock-screen updates and recovery after leaving the vehicle have been verified; an optional BMS battery card can be composited — see [Ninebot BMS display](../ninebot-bms-display.md).

## Port conflict

Do not let the Ninebot app claim the casting port before starting CarWithin. If you see `bind …:5012 failed: Address already in use (errno 48)`:

1. Stop CarWithin;
2. fully quit the Ninebot casting/navigation app and other casting apps;
3. retry in the order "CarWithin first, Ninebot app second".
