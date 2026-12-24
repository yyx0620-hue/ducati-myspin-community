# Build40 · 参考 NConnect 实现 mySPIN 蓝牙直连唤醒 Wi-Fi（返工版）

- 分支：`build40/nconnect-direct-link`
- 日期：2026-12-20
- 对应 Issue：#3
- 状态：**主动握手会话层 + 正常入口面板 + 凭证解析已落地；阶段二（实车握手/唤醒）、阶段三（实车入网投屏）尚未取得真机证据。编译/归档结果以 CI 为准，本文件不把编译成功当作唤醒成功。**

---

## 1. 基线核对（先解决，禁止猜测）

Issue #3 要求先查清“用户已安装 Build39”对应的真实 commit / build 号 / Bundle ID / 产物来源，不把 build37 当 Build39。本次在私有仓库 `fork-owner/CarWithin-iOS-Build` 内逐项核对：

| 项 | 核对结果 | 证据 |
| --- | --- | --- |
| 最新可回溯源码基线 | tag `build-37`，提交 `e41df80`，Actions run `48882133730`，SHA-256 前 8 位 `4194baa5` | `HANDOFF-CURRENT-STATE.md` §6；`git tag`；该提交是 `build40/nconnect-direct-link` 的祖先 |
| Build38 / Build39 源码提交 | **仓库内不存在**：无对应分支、tag、CI run、Release 资产 | `git branch -r`、`git tag`、`gh run list`（最新 mySPIN run 停在 build37） |
| 稳定基线 | `stable/build-30` / tag `build-30` 未改动 | 本次未 checkout、未合并、未回写 |
| 已安装 Build39 包 | 无法在本机读取 iPhone 上已装 App 的 build 号；本地 Downloads 也无 build38/39 IPA | 阻塞项，见 §6 |

**结论（如实记录）**：在可用证据范围内，Build39 的真实源码 commit 与产物包无法确认；本次 Build40 代码落在已验证的 build37 祖先线上，不从 `main` / `stable-build-30` 冒充 Build39。

## 2. 返工背景

阶段一交付的是只读探针：EA 快照、协议枚举、只收不发。实车反馈：自签 IPA 仍不能自行唤醒 Wi-Fi，必须先由官方 Ducati Connect 蓝牙连上、调出 Wi-Fi 后才能投屏。本次返工目标：不再交付只读探针，由 CarWithin 经 ExternalAccessory/mySPIN 主动握手，触发仪表开启 Wi-Fi 并下发凭证。

## 3. 本次改动范围

| 文件 | 类型 | 说明 |
| --- | --- | --- |
| `App/DucatiLinkSession.swift` | 修改 | 重写为主动握手状态机：EA 配件枚举 → 协议匹配 → 建 EASession → detect/init/WLAN 状态/AP 连接请求 → 解析 SSID/频段/密码；阶段超时、报文脱敏、断开观察 |
| `App/DucatiLinkViewController.swift` | 新增 | 正常入口直连面板（不依赖启动参数）：阶段状态、通信日志、凭证卡片（SSID/频段/密码 + 复制 + 打开 Wi-Fi 设置）、“已连接 Wi-Fi，开始投屏”回调、失败重试 |
| `App/ReceiverViewController.swift` | 修改 | 摩托车仪表卡片新增「蓝牙直连唤醒仪表 Wi-Fi」入口（仅 ducatiMTSV4S 模式可见）；面板回调复用现有启动 CarPlay 流程 |
| `App/Info.plist` | 修改 | `UISupportedExternalAccessoryProtocols` 加入杜卡迪专用候选 `com.bosch.myspin.ducati_launcherapp`，`com.bosch.myspin` / `com.bosch.myspin.pairing` 兜底 |
| `App/DucatiLinkWlanJoiner.swift` | 既有 | 入网引导：手动兜底（复制 SSID/密码、打开设置）+ 可选 `NEHotspotConfiguration` 自动加入；entitlement 未确认前不声称自动可用 |

**未触碰**：`DucatiMySpinOutput.swift`（TCP 7195 投屏 / JPEG / 手把按键）、`NativeReceiver.swift` 投屏链路、`App/BundledIdentity/`、`stable/build-30`、各历史 tag。

### 3.1 协议候选（待实车复核）

候选协议来自 NConnect 1.0.5 二进制字符串 + 官方包名，**只能作为候选，不能当作车机实际暴露的协议**：

- `com.bosch.myspin.ducati_launcherapp`（优先）
- `com.bosch.myspin`
- `com.bosch.myspin.pairing`

实车必须通过 `EAAccessoryManager.connectedAccessories[].protocolStrings` 复核；字符串对不上，`EASession` 打不开。

## 4. 协议时序（手机主动发起）

信封：一行一个 JSON，UTF-8，`\n` 结尾；`{"id":"<uuid>","type":"<name>","payload":{…}}`；响应复用请求 id，其它消息用新随机 id。

| 步骤 | 出站消息 | 出站 payload | 等待的入站 |
| --- | --- | --- | --- |
| 1 | `phoneDetectRequest` | `{"version":"3"}` | `iviDetectResponse` |
| 2 | `phoneInitRequest` | `{regionCode, version, phoneOS}` | `iviInitResponse`（`version/customerID/connectionType/authenticationType`） |
| 3 | `phoneWlanStateNotification` | `{"phoneWlanState":"READY"}` | `iviWlanStateResponse` / `iviWlanStateNotification` |
| 4 | `phoneWlanAPConnectionRequest` | `{}` | `iviWlanAPConnectionResponse`（`SSID/FREQUENCY_BAND/PASSWORD`） |

- 车机可随时发 `iviWlanStateRequest`，手机回 `phoneWlanStateResponse`（同 id）。
- 出站 WLAN 阶段只发状态通知，不主动发 StateRequest（依据 NConnect 二进制实证；该二进制中未出现 `iviInitResponse` / `customerID` / `connectionType` / `phoneOS` 字符串，init 响应字段按 SpinBridge §10.1 宽松兜底解析，取值待实车复核）。
- 凭证字段递归宽松查找：`SSID` / `DEVICE_NAME` / `FREQUENCY_BAND` / `PASSWORD` / `PIN`；解析不到不猜测。

### 4.1 协议出处

- SpinBridge `docs/PROTOCOL.md` §10.1：公开反编译的蓝牙 JSON 行协议信封与时序。
- 官方 Ducati Connect 2.26.0 APK 反编译枚举：AP 模式凭证字段 `SSID` / `FREQUENCY_BAND` / `PASSWORD`。
- NConnect 1.0.5 IPA 二进制 strings：实证出站/入站消息名与协议字符串。
- 只做互通，不复制对方专有代码、资源或私有密钥。

## 5. 实现要点（`DucatiLinkSession`）

- 先快照 `connectedAccessories`，在 `protocolStrings` 里匹配候选协议；无匹配则停在“未发现 EA 配件”，**不创建 EASession**。
- 匹配到才 `EASession(accessory:forProtocol:)`，接入 `inputStream` / `outputStream`，`schedule(in: .main, forMode: .common)`。
- 现代 SDK 的 `EASession` **没有 delegate 属性、也没有 `EASessionDelegate` 协议**；生命周期由流代理 `StreamDelegate`（就绪/出错/结束/可读）+ `EAAccessoryDidConnect/Disconnect` 通知共同观察。
- 收包按 `\n` 拆行；整行非 JSON 按原始报文记录；超过 64 KiB 无换行则截断。
- 状态机：`空闲 → 未发现配件 / 协议不匹配 → 打开中 → 已打开 → 等待 detect/init/WLAN/AP 凭证 → 凭证就绪 / 失败 / 关闭`。
- 超时：会话打开 8 秒未就绪判失败；每个握手阶段 20 秒未收到对应报文记失败。
- 脱敏：日志中 `PASSWORD` / `PIN` / `passphrase` 字段只保留长度；凭证只在内存流转，不落盘、不上传。

## 6. 验收证据矩阵（逐项区分，不混为一谈）

| 验收项 | 状态 | 证据 / 说明 |
| --- | --- | --- |
| 静态检查（plist / yaml / 括号平衡 / 文件入编译清单） | ✅ 通过 | `plistlib` 解析 `Info.plist`；PyYAML 解析工作流；`App/*.swift` glob 含新面板；新文件无括号不平衡 |
| Swift 编译（类型检查） | ✅ 通过 | CI `macos-15` / Xcode 16.4，run 50530076858，`** ARCHIVE SUCCEEDED **` |
| Xcode Archive / IPA | ✅ 通过 | `CODE_SIGNING_ALLOWED=NO`；产物未签名，需 SideInstaller / Sideloadly 自签；Bundle ID/版本/构建/EA 协议/架构已核对 |
| A. 不启动 Ducati Connect | ⏳ 待实车 | 本流程不拉起官方 App |
| B. 只打开自己的 CarWithin | ⏳ 待实车 | 主界面 ducati 卡片进入直连面板 |
| C. 蓝牙/EA 建立连接 | ⏳ 待实车 | 需看 `connectedAccessories` 出现及协议字符串 |
| D. TFT Wi-Fi 自动出现 | ⏳ 待实车 | 握手报文需实车抓包核对 |
| E. 取得 SSID / 密码 | ⏳ 待实车 | 依赖 AP 响应字段在实车报文里确实存在 |
| F. 手动连接 Wi-Fi | ⏳ 待实车 | 面板复制凭证 → 系统 Wi-Fi 设置入网 |
| G. 自动进入现有 CarPlay 投屏 | ⏳ 待实车 | 入网后走现有 `DucatiMySpinOutput` 连 `192.168.10.2:7195`，本轮未改 |

## 7. 产物清单（Build40 未签名 IPA）

- 提交：`ff561717f6d422f1dad78beb90bda4695b3c4606`（分支 `build40/nconnect-direct-link`）
- Actions run：`50530076858`（在私有构建仓库执行，本仓库不提供运行页直链）
- 产物：`CarWithin-1.1.2-Build40-unsigned.ipa`（约 6.3 MB，arm64）
- SHA-256：`32cf5a099cffe9fd7b50a4918f925e97f61744a14a8b48de9834dab137a8c1e0`
- 下载：本仓库不提供 IPA 直链（原因见 [DISCLAIMER.md](DISCLAIMER.md)）
- 结构核对：Bundle ID `com.example.ducatilink`；版本 `1.1.2`；Build `40`；EA 协议 `ducati_launcherapp` / `myspin` / `pairing`；后台 `audio / bluetooth-central / external-accessory`；arm64；新面板类与 `phoneWlanAPConnectionRequest` 已进二进制；本次新代码无编译警告/错误。
- 说明：该 IPA 仅完成编译归档与静态结构核对，**未经过实车 EA 连接 / 握手 / 唤醒 / 入网投屏验证**。

## 8. 不变的连接参数（投屏链路，禁止改动）

- TFT IP：`192.168.10.2`
- TCP：`7195`
- UDP 发现：`8158`
- CarPlay 会话 TCP `7000`；现有 mySPIN 握手、type 25/26 JPEG 帧、保活、手把按键映射保持原样。

## 9. 阻塞与未决项

1. **Build39 基线无法回溯**：仓库内无 build38/39 提交或产物；已装包的 build 号 / Bundle ID 需从 iPhone 导出 `Info.plist` 回填。
2. **协议字符串未实车确认**：若 `protocolStrings` 不暴露 mySPIN 协议，EA 通道在 iOS 上不成立；替代路线为路线 B（外挂 ESP32 做 RFCOMM 服务端，再经 BLE 把凭证转给 iPhone），见 `BUILD39-DIRECT-CONNECT.md` §3。
3. **握手报文未实车抓包**：init 字段取值、AP 模式是否真走 `APConnectionRequest`、报文大小写与额外字段，均需实车证据；当前不伪造握手成功。
4. **自动入网 entitlement 未确认**：当前默认手动路径；自动加入需在具备 `HotspotConfiguration` 能力的签名材料下再验证。
5. **阶段三实车衔接**：凭证取得后接入现有投屏入口已在主界面接线，但真机链路仍需按 F→G 逐项验收。

## 10. 复现命令（CI 环境）

```bash
git fetch && git checkout build40/nconnect-direct-link
python3 Tools/generate_project.py
xcodebuild -project TDSCarKit.xcodeproj -scheme TDSCarKit \
  -configuration Release -sdk iphoneos \
  -archivePath build/TDSCarKit.xcarchive -derivedDataPath build/DerivedData \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" clean archive
```

## 11. 合规边界

只做互通，不复制 NConnect 专有代码、资源或私有密钥；不提交 MFi 私钥 / 证书 / 描述文件 / 真实 Wi-Fi 密码 / 用户个人数据。
