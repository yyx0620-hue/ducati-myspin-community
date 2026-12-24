# 杜卡迪蓝牙探针 · 独立 App

一个**完全独立**的 iOS 诊断 App，和旧的 `Ducati MTS Connect` 不共用工程、不共用 Bundle ID，因此可以同时装在手机上，不会覆盖旧版。

## 关键差异

| 项 | 旧版 Ducati MTS Connect | 本独立 App |
| --- | --- | --- |
| Bundle ID | `com.example.ducatilink` | `com.example.ducatileprobe` |
| 显示名 | Ducati MTS Connect | 杜卡迪蓝牙探针 |
| 启动行为 | 默认进投屏界面 | 打开就是诊断界面 |
| 工程 | `TDSCarKit.xcodeproj` | `DucatiBLEProbe.xcodeproj` |
| MFi 身份材料 | `App/BundledIdentity` 三件套随包打入 | 不含任何身份材料 |
| 功能 | 投屏 + mySPIN + HID | 只有蓝牙扫描/连接/GATT 只读枚举 + EA 可见性 |

## 目录

```
ProbeApp/
├── DucatiBLEProbe.xcodeproj/          # 独立工程（手写 pbxproj，objectVersion 56）
│   ├── project.pbxproj
│   └── xcshareddata/xcschemes/DucatiBLEProbe.xcscheme
├── App/
│   ├── AppDelegate.swift              # @main，传统 window 生命周期，无 Scene 配置
│   ├── ProbeViewController.swift      # 单界面：状态 / 设备表 / 日志 / 导出
│   ├── DucatiBluetoothProbe.swift     # 诊断引擎（与原分支同一份实现）
│   └── Info.plist                     # 含 NSBluetoothAlwaysUsageDescription
└── README.md
```

## 自己用 Xcode 编译

```bash
cd ProbeApp
open DucatiBLEProbe.xcodeproj
```

选择自己的 Apple ID Team，接真机 Run，或用 Product → Archive 导出。

命令行无签名构建：

```bash
xcodebuild -project DucatiBLEProbe.xcodeproj -scheme DucatiBLEProbe \
  -configuration Release -sdk iphoneos \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" build
```

## 用 GitHub Actions 出 IPA

仓库里 `build-ble-probe.yml` 是独立工作流（`workflow_dispatch`），只编这个工程：

```bash
gh workflow run build-ble-probe.yml --repo <你的账号>/<你的仓库>
```

产物是 unsigned IPA，用 Sideloadly / AltStore 以你自己的 Apple ID 签名后安装。因为 Bundle ID 不同，装上后旧版仍在，不会互相覆盖。

## 这个 App 会做什么、不会做什么

做：前台扫描（`withServices: nil`，30 秒自停，按 identifier 去重）、列出广播字段与 RSSI、用户点选后连接、只读枚举 GATT 服务与特征属性、快照 ExternalAccessory 可见配件、导出脱敏日志。

不做：不读特征值、不写特征、不订阅通知、不打开 `EASession`、不发 Wi‑Fi 唤醒、不发任何车机报文、不上传任何数据。

## 已知边界

- 编译与真机运行状态以构建日志为准；本文档不宣称任何实车结论。
- ExternalAccessory 只对通过 MFi 认证的配件开放，系统蓝牙列表里能看到车机**不代表**本 App 能建立数据通道。协议名（`UISupportedExternalAccessoryProtocols`）仍未取得，所以本工程没有写这一项。
