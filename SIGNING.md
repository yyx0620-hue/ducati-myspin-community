# 自签安装指南 / SIGNING

> 一句话：**本仓库只给源码，不给 IPA；签名用你自己的 Apple ID，MFi 身份也必须是你自己的。**

![能力对照：免费自签可用 vs 需自持 MFi 身份](docs/images/ducati-capability-zh.png)

## 0. 先认清两件事（别混）

| 能力 | 需要什么 | 免费 Apple ID 能不能用 |
| --- | --- | --- |
| CarPlay 本机渲染 + 投屏到仪表（TCP 7195 / JPEG） | 只用你自己的 Apple ID 签名 | ✅ 可以 |
| EA 蓝牙通道 / mySPIN 直连 / 蓝牙唤醒仪表 Wi‑Fi | **必须持有该车机对应的 MFi 身份**（`certificate.p7b` + `leaf.cer` + `private.x963`）+ MFi 授权 | ❌ 不行（面板会报「协议不可用」或握手失败） |

**本仓库不含任何 MFi 身份材料，也不会提供。** 它属于 Apple MFi 保密材料：

- 不要向任何人索取，也不要接收别人给的（收到即等于持有他人私钥，风险在你身上）；
- 不要上传到仓库、网盘、群里、Release 附件里；
- 你**自己**有 MFi 授权（自购模块 / 自己的 MFi 项目）才谈得上启用 EA 这一层。

## 1. 前置

- Mac + Xcode 15 及以上（推荐，能调试、能看日志）；**或** Windows/macOS + Sideloadly / SideInstaller；**或** 设备端 SideStore / StikDebug。
- 手机 iOS 16.0+（arm64）。本适配另在 iPhone 13 mini / iOS 27.3 上验证过安装流程。

## 2. 改 Bundle ID（必做）

源码里的默认包名是中性占位 `com.example.ducatilink`。免费账号下也要保证**你账号内唯一**，请改成你自己的，例如 `com.yourname.ducatilink`：

```bash
# 在仓库根目录
grep -rl 'com.example.ducatilink' . | xargs sed -i '' 's/com\.example\.ducatilink/com.yourname.ducatilink/g'
```

想覆盖升级旧版，就沿用旧版那个 Bundle ID；想和旧版并存，就用新的。

## 3. 构建

```bash
python3 Tools/generate_project.py            # 生成 TDSCarKit.xcodeproj（会枚举 App/*.swift）
open TDSCarKit.xcodeproj                     # Xcode：Signing & Capabilities 选你的 Team
xcodebuild -project TDSCarKit.xcodeproj -scheme TDSCarKit -configuration Release \
  -sdk iphoneos -archivePath build/TDSCarKit.xcarchive clean archive
```

也可以云端只编译不签名（GitHub Actions 的 `build-ducati.yml`，`workflow_dispatch` 触发），产物是 unsigned IPA，再交给侧载工具用你的 Apple ID 重签。**该工作流会校验产物不含身份材料，缺身份不影响编译。**

## 4. 安装 / 重签

- **Xcode 直签**：连上手机 → Run；或 Window ▸ Devices 拖 `.app`。
- **Sideloadly / SideInstaller（电脑端）**：选 IPA → 填你的 Apple ID → 输入专用密码 → 开始。日志出现 `files staged ahead of signing` 后报 `BrokenPipe / channel closed` 是**增量路径在 iOS 27 上断链**，工具会自动回退整包上传，等它装完即可；再失败就拔插数据线重来（签名可复用，不必重下包）。
- **SideStore / StikDebug（设备端）**：iOS 26.4 起 loopback 上的 lockdown 配对记录会被挂断，必须用 **RPPairing**，请用 2026-09-20 之后的夜间版。

免费 Apple ID 的硬限制：**3 个 App、7 天有效期、10 个 App ID**。7 天到期用同一 Bundle ID 重签即可覆盖，数据还在。

## 5. 如果你自己有 MFi 身份（仅限自用）

两条本地装载路径，**都只在本机，永不入库**：

1. **App 内导入**：把三件套放进 App 沙盒的 `Documents/IdentityImport/`，启动时点导入（代码见 `App/AccessoryIdentityStore.swift`，界面提示「请通过 Documents/IdentityImport 导入 certificate.p7b、leaf.cer 和 private.x963」）。
2. **本地构建时放入**：放到 `App/BundledIdentity/`，该目录已在 `.gitignore` 中；`Tools/generate_project.py` 只有在你本地放了文件时才会打进包。**提交前务必确认 `git status` 里没有这三件套。**

## 6. 常见报错

| 现象 | 含义 | 处理 |
| --- | --- | --- |
| `协议不可用` / EA 面板空 | 当前签名没有 MFi 授权 | 正常现象；投屏可用，EA 层需你自己的 MFi 身份 |
| `BrokenPipe / channel closed` | 增量安装通道断链（iOS 27 已知） | 等自动整包重传；仍失败则拔插数据线重试 |
| `7460 已存在证书` | 旧证书/描述文件冲突 | 手机设置里删掉旧描述文件后重装 |
| 装完是新图标、旧 App 还在 | 免费签名会给 Bundle ID 追加团队后缀 | 属正常；想覆盖就沿用原 Bundle ID 并保持同一账号签名 |
| 7 天后打不开 | 免费签名过期 | 同 Bundle ID 重签 |
| 第一次能连、后面连不上 | 车机在 TCP 建立后有约 4 s 策略窗口，窗口内不发字节即主动 close | 本版已把保活推迟到车机首包之后、改成退避重连；仍失败请附 `current *.log` |

## 7. 免责

自签、刷机、改车机行为都有风险，请先读 [DISCLAIMER.md](DISCLAIMER.md)。一切后果自负，与本仓库维护者及上游作者无关。
