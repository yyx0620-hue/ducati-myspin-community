# 直连方案设计（研究稿，不含实现）

- 目标：打开我们自己的 App 点一下就连车机，**不先点官方 Ducati Connect**
- 方式：模拟官方链路 —— 蓝牙握手（拿到凭证/触发就绪）→ 热点上线 → 入网 → 走现有 TCP 投屏
- 约束：**不改动 CarWithin 核心代码**，不碰 build 30 基线、不碰协议、不合并 main
- 状态：设计分析，未写任何代码

---

## 1. 目标体验拆解

现在：开官方 App → 等热点 → 手动去设置连 Wi-Fi → 回官方 App 等它连上 → 杀掉它 → 开我们的 App → 抢 7195。

目标：开我们的 App → 点「连接车机」→ 后面全自动。

中间那两个"卡点"其实是分开的两件事，必须分开看：

| 环节 | 是什么 | iOS 能不能自动化 |
|---|---|---|
| ① 蓝牙唤醒 | 和车机做一次握手，让它把热点打开/进入投屏就绪，并把 SSID + 本次密码交给我们 | **能**（ExternalAccessory，只需声明协议名，不需要向 Apple 申请权限） |
| ② 连 Wi-Fi | 用拿到的密码加入 `WLAN DUCATI#xxxx` | **有条件能**（`NEHotspotConfiguration`，需要开发者账号开通 Hotspot Configuration 能力） |
| ③ 投屏 | 连 `192.168.10.2:7195` 跑 mySPIN | 已经跑通了，不用动 |

所以整件事的可行性 = ①能做 + ②看账号 + ③已有。

---

## 2. 官方那一步到底在做什么（推断链）

按同源实现（Bosch mySPIN，川崎 SPIN 的白牌同款）文档，手机侧在蓝牙上做的事是**一段 JSON 行协议的状态机**，不是"发个魔术包叫醒 Wi-Fi"：

```
phoneDetectRequest        →  iviDetectResponse
phoneInitRequest          →  iviInitResponse（含 customerID / connectionType / authenticationType）
phoneWlanStateNotification(READY)
phoneWlanStateRequest     →  iviWlanStateResponse(READY)
phoneWlanP2P{Bbc|Pin}ConnectionRequest → iviWlanP2P…Response（含 deviceName，PIN 模式还有 pin）
（入网）phoneWlanStateNotification(CONNECTED)
```

川崎是 P2P（车机当 group owner）。杜卡迪我们实测是 **AP + 每次变化的密码**，但报文集的骨架大概率相同，只是"密码"出现的位置不同（PIN 字段 / 或另一组 AP 凭证字段）。

**关键认知**：热点不是我们"打开"的，是车机在握手成功后自己开/自己进入就绪态的。我们的 App 只需要**把这段握手说对**，然后等热点出现、按拿到的东西入网。

---

## 3. 最小改动边界（重点：不动核心）

现在的职责划分是干净的：`DucatiMySpinOutput` 只负责"给我一个 host:port，我就连、就投屏"。所以新东西可以完全外挂：

```
新增（独立文件，不碰现有逻辑）
  App/DucatiLink/DucatiLinkSession.swift      // EA 会话 + JSON 行收发
  App/DucatiLink/DucatiLinkStateMachine.swift // 上面那张表的状态机 + 超时
  App/DucatiLink/DucatiWlanJoiner.swift       // 入网（分自动/引导两种）
  App/DucatiLink/DucatiLinkPanel.swift        // 设置页里一个「直连车机（实验）」入口

不改
  App/DucatiMySpinOutput.swift    // 只被动调用它的 connect(host:port)
  App/NativeReceiver.swift / CarPlayInfo.swift / 车把按键 全部不动
```

对外只暴露一个回调：

```
onReady(host: "192.168.10.2", port: 7195)  →  交给现有 DucatiMySpinOutput
```

也就是说：**核心投屏链路一行不改**，新模块只解决"把网弄通"。

---

## 4. 三道现实约束（必须提前知道，不要做到一半才发现）

### 4.1 协议字符串（蓝牙这关，唯一卡点）

iOS 第三方访问经典蓝牙只能走 `ExternalAccessory`，App 需在 `Info.plist` 声明 `UISupportedExternalAccessoryProtocols`，值与车机宣告的一致。**这一步不需要 entitlement、不需要 Apple 审批**，字符串明文在官方 ipa 的 `Info.plist` 里（App Store 包只加密可执行文件）。

拿不到这个字符串，蓝牙这关就过不去 —— 这是整件事的单点。

### 4.2 自动入网需要一个付费账号能力

`NEHotspotConfiguration` 依赖 `com.apple.developer.networking.HotspotConfiguration` 这个 entitlement。当前工程的 `App/TDSCarKit.entitlements` 里**只有** `wifi-info`，没有这一项；而免费 Apple ID 的自签名拿不到这个能力（要在开发者后台为 App ID 勾选）。

所以"入网"这一步分两种做法，都不影响先做蓝牙：

- **一期（现在就能做）**：拿到 SSID + 密码后，App 内弹出「一键复制密码 + 跳到设置」，用户点两下连上。虽然多两下，但**官方 App 已经彻底不需要了**，而且 7195 没人抢。
- **二期（有付费账号后）**：`NEHotspotConfiguration` 自动加入，真正一键。

顺带说明：现有 `wifi-info`（读当前 SSID）也属于需要能力项，自签名下是否真的生效**未验证**，二期一起核。

### 4.3 车机认不认"非官方 App"

川崎的 H2 SX 在直连模式下**没有白名单校验**（对端只是打开 TCP 就接受了）。杜卡迪未知。这一条只能上车验，但可以设计成一次动作就能判定，见 §5。

---

## 5. 验证矩阵（每条只做一次，不反复试）

| # | 验证什么 | 怎么做 | 判定标准 |
|---|---|---|---|
| V1 | EA 会话能否打开 | 声明协议名后，打开 App，车机在设置里已配对，看 `connectedAccessories` 是否出现车机 | 出现 = 通道成立，这一步过了基本就成了一半 |
| V2 | 车机会不会主动说话 | 会话打开后只读不写，看是否有 `phoneDetectRequest` 进来 | 有 = 车机是发起方，我们照抄应答即可；没有 = 需要我们先发探测 |
| V3 | 握手能否走到拿到凭证 | 按状态机应答，看是否收到 SSID/密码字段 | 收到 = 蓝牙这关彻底通 |
| V4 | 入网后车机认不认我们 | 手动连 Wi-Fi，开我们 App 连 7195 | 现有行为，已知能连（官方 App 必须已被杀掉） |

四条里只要 V1 成立，后面都是照着文档填字段的活。

---

## 6. 与官方 App 的共存策略

不做"二选一"，做三级降级：

1. 直连模式成功 → 全程不用官方 App；
2. 直连握手失败（例如车机改了校验）→ 提示"请打开官方 App 建立连接，然后回来点连接"，走现在的老路；
3. 老路也抢不到 7195 → 自动重连 N 次 + 明确提示"请划掉官方 App"。

这样即使直连只成功一半，用户体验也不会比现在差。

---

## 7. 这份研究不做什么

- 不改 `DucatiMySpinOutput` / `NativeReceiver` / 车把按键 / 视频链路；
- 不动 build 30、不动 `main`、不合并；
- 不生成 IPA、不提交代码；
- 不承诺时间表——先等协议字符串这一条有结论。