# 源码构建说明 / Build from source

本仓库为精简分支：**只保留浏览器与九号 5 寸输出**；不包含 Android 端及其他车型代码。

## iOS

应用版本与构建号来自 `App/Info.plist`。需要 Xcode，最低部署目标 iOS / iPadOS 16.0。项目包含中英文界面资源、浏览器接收页、支持名单资源及第三方许可。请从同一分支的源码构建，不混用上游多车型版本的 Swift 文件与资源。

```sh
python3 Tools/generate_project.py
xcodebuild -project TDSCarKit.xcodeproj -scheme TDSCarKit \
  -configuration Release -sdk iphoneos CODE_SIGNING_ALLOWED=NO \
  -derivedDataPath build/source
```

精简版不需要 CarLink 直连静态库；工程已移除该依赖。

用于自己的设备时，在 Xcode 设置自己的开发团队与 Bundle ID 并签名。生成脚本保留本地选择，也可用 `TDS_DEVELOPMENT_TEAM` 与 `TDS_BUNDLE_IDENTIFIER` 配置。源码的开发团队为空，不包含 Apple 签名材料。

### MFi 配件身份 / MFi accessory identity

普通编译、界面开发和模拟协议测试可直接使用源码。本机 CarPlay 实车联调需要有权使用的有效 MFi 配件身份。官方开发入口是 [Apple MFi Program](https://mfi.apple.com/)。

持有已授权的测试身份后，将同一套 `certificate.p7b`、`leaf.cer` 和 `private.x963` 放入本地 `App/BundledIdentity/`，再运行上面的工程生成和构建命令。也可通过 `Documents/IdentityImport` 与启动参数 `--import-mfi-identity` 导入钥匙串。请将身份材料保留在本地构建环境。

English: source-only builds support UI development and simulated protocol tests. On-device CarPlay requires an authorized MFi accessory identity. See the [Apple MFi Program](https://mfi.apple.com/). To build with your authorized identity, stage the three matching files above in `App/BundledIdentity/` and regenerate the project. Keep identity resources out of source control.

组合分发按 **AGPL-3.0-only**；第三方组件保留各自许可，见 `LICENSE`、`THIRD_PARTY_NOTICES.txt`、`LICENSES` 与 `ThirdParty`。

公开未签名构建使用 `PRODUCT_BUNDLE_IDENTIFIER=com.hanlinzhou.SameDeviceCarPlayPoC`；`App/Info.plist` 是唯一版本来源。
