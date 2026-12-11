# CarWithin（精简版：浏览器 + 九号 5 寸）

[English](README.en.md) · **简体中文**

[![Platform: iOS 16.0+](https://img.shields.io/badge/iOS-16.0%2B-blue)](#下载与安装) [![Outputs](https://img.shields.io/badge/输出-浏览器%20%2B%20九号5寸-brightgreen)](#当前输出)

> 这是从 [xmz28/CarWithin](https://github.com/xmz28/CarWithin) 精简而来的分支：**当前输出只保留「浏览器」和「九号 5 寸」**，其余车型、品牌与协议输出（春风、极核、台铃、凯越、本田、无极、升仕、钱江、首驱、赛科龙、豪爵、张雪、贝纳利、摩托莫里尼，以及 CarLife / CarLink / AirPlay）均已从源码、工程文件与文档中删除。

保留的能力：九号 5 寸 H.264 投屏（848×480 / 30 FPS / UDP 5012·5013）、九号蓝牙配对与自动唤醒、BMS 电池卡片合成、实时活动（Live Activity）、浏览器局域网投屏（HTTP / HTTPS）、Wi-Fi 预设、诊断日志与更新检查。

## 当前输出

| 输出 | 用途 | 关键说明 |
| --- | --- | --- |
| **浏览器** | 在同一局域网的平板 / 电脑 / 车机浏览器接收画面 | HTTP 9888（MSE）、HTTPS 9889（WebCodecs），支持触控回传与 Wi-Fi 伴音 |
| **九号 5 寸** | 投屏到九号 5 寸仪表 | 848×480、H.264 Baseline、30 FPS，UDP 5012 / 5013；可合成 BMS 电池卡片 |

「设置 → 当前输出」中只有这两个选项，分别对应持久值 `0`（浏览器）与 `5`（九号 5 寸）——保留旧值以免升级后选择错乱。

![CarWithin 连接示意图](docs/images/carwithin-connections-zh.png)

## 下载与安装

从本仓库的 [GitHub Releases](https://github.com/xmz28/CarWithin/releases) 获取 IPA。当前代码为精简分支，若需要官方多车型版本请使用上游发布包。

- 下载 `CarWithin-1.1.2-unsigned.ipa`，用你的侧载工具签名安装。**覆盖更新时沿用原来的 Bundle ID 与签名配置**，以保留 Wi-Fi 预设与车辆记录。
- 最低 iOS / iPadOS 16.0（arm64）。App 使用 iOS 私有接口，系统升级后可能需要重新验证兼容性。

## 三步开始

1. **加入 Wi-Fi**：任何模式都要求运行 CarWithin 的 iPhone 先加入一个 Wi-Fi（无需互联网；投屏到九号仪表时直接连仪表自身的热点即可）。在「Wi-Fi 与网络」保存网络名称与密码。
2. **选择输出并启动**：
   - **浏览器**：选「浏览器」，打开「局域网接收页」，启动 CarPlay 后用接收设备访问 App 显示的 HTTP 地址。
   - **九号 5 寸**：选「九号 5 寸」，加入仪表 Wi-Fi 后在「输出设置」填写仪表 IP（默认 `192.168.1.1`），首次使用可在「九号车辆配对」完成蓝牙配对以启用自动唤醒，然后启动 CarPlay。
3. **停止共享**：局域网接收页没有登录校验，可信网络使用，用完及时停止 CarPlay。

## 浏览器：HTTP、HTTPS 与声音

| 方式 | 适用场景 | 默认端口 |
| --- | --- | --- |
| HTTP | 首次连接、排查网络，MSE 兼容播放 | `9888` |
| HTTPS | 浏览器支持 WebCodecs，更低延迟 | `9889` |

- **低延迟 HTTPS**：先在接收设备打开 HTTP 接收页，点「配置 HTTPS」，核对 iPhone 日志中的证书指纹后按页面引导安装并信任本地根证书。使用 `sslip.io` / `DuckDNS` 时详见 [HTTPS 地址与证书配置](HTTPS-SETUP.md)。
- **声音输出**：默认「由 iPhone 输出」；切换「随画面传输（Wi-Fi）」并重启 CarPlay 后由浏览器播放伴音（通话与 Siri 仍在 iPhone）。
- **画面调整**：默认「跟随车机」按首个浏览器窗口匹配分辨率；若拉伸、黑屏或卡顿，可改固定分辨率、30 FPS、H.264，并按输出单独调整「CarPlay 显示区域」。

## 九号 5 寸仪表

- **连接方式**：仪表 Wi-Fi（UDP 5012 / 5013），默认 IP `192.168.1.1`；先启动 CarWithin，再按需开启九号出行 App。
- **蓝牙车辆**：在「九号车辆配对」完成配对后，可自动唤醒仪表、导航开始后确认、失联后恢复投屏。
- **电池卡片**：在「设置 → 电池与 BMS」开启并选定保护板 / 电量计（严格只读），卡片会合成进仪表画面，也可显示在实时活动。详见 [ANT BMS 显示说明](docs/ant-bms-display.md) 与 [BMS 协议说明](docs/bms-protocols.md)。
- **端口占用**：若提示 `绑定 …:5012 失败：Address already in use`，请彻底退出九号出行投屏及其他投屏 App 后重试。

## 常见问题

- **一直停在「正在连接 CarPlay」**：等待约 5 秒看提示；确认 Wi-Fi 名称密码一致，开关一次 iPhone Wi-Fi 重试；若提示本地网络权限，到系统「设置 → 隐私与安全性 → 本地网络」开启 CarWithin。
- **网页打不开 / 黑屏**：确认 CarPlay 已启动且「局域网接收页」已开启，两台设备同网；先试 HTTP，黑屏或卡顿改用 H.264、较低固定分辨率与 30 FPS。
- **仪表不出画面**：确认 iPhone 已连仪表热点、仪表处于互联页且未被原厂 App 抢占端口；自动查找失败时填写仪表真实 IP。
- **检查更新与反馈**：「设置 → 关于 → 检查更新」可下载校验 IPA；问题可通过「设置 → 反馈与建议」或 [GitHub Issues](https://github.com/xmz28/CarWithin/issues) 反馈，请附设备、系统版本、输出方式与「诊断与实验 → 日志」片段（提交前遮挡个人信息）。

## 源码与构建

源码结构：`App/`（主 App）、`Sources/TDSCarKitCore/`（核心库）、`ProjectionWidget/`（实时活动组件）、`TDSCarKit.xcodeproj`。构建与调试详见 [SOURCE-BUILD.md](SOURCE-BUILD.md)。`Tools/generate_project.py` 可重新生成工程文件。

CarWithin 基于 `tds-car-kit`，完整组合程序按 **AGPL-3.0-only** 分发；第三方组件保留各自许可，详见 [LICENSE](LICENSE) 与 [THIRD_PARTY_NOTICES.txt](THIRD_PARTY_NOTICES.txt)。CarWithin 与 Apple 无官方关联。

Copyright © 2026 xmz28
