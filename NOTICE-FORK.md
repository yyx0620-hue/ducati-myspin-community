# 修改声明 / NOTICE OF MODIFICATION

本仓库是 **修改版（fork）**，不是上游官方仓库，也不代表上游作者立场。

| 项 | 值 |
| --- | --- |
| 上游项目 | [xmz28/CarWithin](https://github.com/xmz28/CarWithin) |
| 上游基线 | CarWithin iOS v1.1.2（上游提交 `ffc00a1` 的官方源码 + 结构测试工作流） |
| 修改人 | 本仓库维护者（个人，非 Ducati / Apple / Bosch 关联方） |
| 修改起始 | 2026-12-11 |
| 许可证 | **AGPL-3.0-only**（见 `LICENSE`、`LICENSES/`、`THIRD_PARTY_NOTICES.txt`） |
| 上游版权 | 保留 `Copyright © 2026 xmz28`，未删除任何上游版权与许可声明 |

## 一、本 fork 增加了什么

全部围绕**杜卡迪 Multistrada V4（2022，6.5" TFT 仪表）** 的原厂 mySPIN 通道：

- **传输层**：`App/DucatiMySpinOutput.swift` —— mySPIN over TCP `7195`，9 字节头、小端长度、全屏 JPEG 帧 `type 26`，848×320 采集 → 848×304 出画。
- **连接诊断（分层）**：每个连接编号 + 上下文（本机 IP / 网关 / 接口类型）、车机首包到达时刻、对端 FIN 与 RST 区分、握手是否完成、会话收尾汇总、网络路径变化、Wi‑Fi 上下文。
- **握手时序**：`handle(.clientProtocolVersion)` 观察到车机先手 `type1` 之后才启动 0.5 s 保活；按 `UserDefaults` 键 `ducatiPingAfterProtocol` 可退回旧行为。
- **退避重连**：固定 1.5 s / 12 次 → `[3, 6, 12, 24, 48]` 秒 5 次，用尽后进入「等待唤醒」不再自行重连。
- **地址发现**：优先 `NWPathMonitor.currentPath.gateways` 的 IPv4 网关，`192.168.10.2` 仅作兜底；路径未就绪时首次连接延迟 0.8 s。
- **蓝牙主动握手唤醒**：`App/DucatiBluetoothProbe.swift`、`App/DucatiLinkSession.swift`、`App/DucatiLinkViewController.swift`、`App/DucatiLinkWlanJoiner.swift`、`App/DucatiProbeViewController.swift` —— EA 会话层 + 凭证解析 + 直连面板，用于不启动官方 `Ducati Connect` 而唤醒仪表 Wi‑Fi。
- **手把按键 HID**：`App/HandlebarBluetoothControl.swift`、`App/DucatiGridMapper.swift` 等，把车把按键事件转成 HID（键盘/滚轮/方向）。
- **身份装载**：`App/AccessoryIdentityStore.swift` —— 支持从 App 包内 `App/BundledIdentity/`（本地自备）或 `Documents/IdentityImport/` 装载 **你自己** 的 MFi 身份。

## 二、本快照相对私有开发仓库剥离了什么

为了让仓库可以公开，以下内容被**移除或改写**，功能代码未删：

1. **MFi 身份材料全部移除**：`App/BundledIdentity/` 目录（`certificate.p7b` / `leaf.cer` / `private.x963`）、CI 中的三件套断言、`.gitignore` 里的白名单例外。仓库与产物现在**都不含任何身份材料**。
2. **实车运行日志移除**：`docs/logs/` 下全部 `.log`。
3. **内部交接与运维笔记移除**：`README1212.md`、`HANDOFF-CURRENT-STATE.md`、`HANDOFF-LOG-ANALYSIS-REQUEST.md`（含账号流程、私有链接、本机路径等）。
4. **个人与账号信息清理**：Apple ID、开发团队 ID、私有仓库 Actions 产物直链、账号名、本机绝对路径。
5. **包名中性化**：原开发用包名一律替换为中性占位 `com.example.ducatilink` / `com.example.ducatileprobe`（自签时请改成**你自己**的唯一 Bundle ID）。
6. **构建产物不发布**：本仓库不发 IPA，也不建 Release 资产。

## 三、许可证义务（请一并遵守）

- 本仓库按 **AGPL-3.0-only** 分发。你若分发修改版，必须同样以 AGPL-3.0 提供**完整对应源码**，并保留上游版权与许可声明。
- 若你把修改版部署为可供他人访问的网络服务，AGPL 第 13 条要求向使用者提供对应源码。
- 上游 README 中「支持作者 / 打赏」页面（`App/Support/`，含支付宝/微信收款码与 `supporters.json`）指向的是**上游作者 xmz28**，与本 fork 无关；本 fork 未从中获利，也不主张任何赞助。
- 第三方组件各自保留许可：`LICENSES/`（`KoveMirror-MIT.txt`、`maibms-MIT.txt`、`GPL-3.0.txt` 等）、`ThirdParty/BigInt-LICENSE.md`、`Vendor/OpenCfMotoKit/`（MIT）。

## 四、边界

- 本 fork 只做**个人自用设备的互操作性适配**：不复制 Ducati / Bosch 的代码或资源，不绕开任何付费服务，不提供任何商业分发。
- 协议细节来自本人在自有车辆上的抓包，与官方 Android 客户端的静态分析；互通性辩护口径见 `BUILD39-DIRECT-CONNECT.md`。
- 商标 `Ducati`、`Multistrada`、`mySPIN`、`CarPlay`、`Apple` 等归各自权利人所有，本仓库仅作说明性引用。
