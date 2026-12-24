# Build 39 预研：不依赖官方 App，直连杜卡迪车机（可行性与路线）

- 日期：2026-12-12
- 触发：用户要求"打开我们自己的 App 就能连车机"，不再依赖 Ducati Connect
- 状态：**调研结论，未写代码**。等 ChatGPT 复核 + 用户拍板后进入实现

---

## 0. 结论先行（已按实测修订）

**用户实测确认：车机在 iPhone「设置 → 蓝牙」里作为可点选连接的设备出现 → 这是经典蓝牙（BR/EDR），不是 BLE。**

这一条把方案从"二选一"收敛到一个明确答案，而且比预想的好：**仍然可以纯软件实现，走 MFi / ExternalAccessory，关键是一个协议字符串。**

逻辑链：

1. iOS 第三方 App 要跟经典蓝牙设备通信，只有 `ExternalAccessory` 一条合法路径（CoreBluetooth 只管 BLE）。
2. `ExternalAccessory` 的准入条件不是"向 Apple 申请 entitlement"，而是 **App 的 `Info.plist` 声明 `UISupportedExternalAccessoryProtocols`，字符串与配件宣告的协议名一致**。
3. 车机是 MFi 认证过的——官方 Ducati Connect 在 iPhone 上能用就是证明——它会宣告协议名，也自带认证芯片。
4. 所以缺的只有一样：**那个协议字符串**。拿到后写进我们自己的 `Info.plist`，用 `EAAccessoryManager` 开 session，就得到一条可读写的字节流，正好跑 mySPIN 的 JSON 行协议。
5. 我们是自签名侧载，不过 App Store 审核，不存在"没有 MFi 授权被拒"这一环。

**这个字符串明文躺在官方 App 的 `Info.plist` 里**（App Store 的 ipa 只有可执行文件被 FairPlay 加密，`Info.plist` 不加密），Mac 上用 Apple Configurator / iMazing 下载后解压即可读到。这是下一个动作，成本不到半小时。

若发现官方 iOS 端用的机制不可复用（例如协议名被 Apple 侧绑定），再退回外挂 ESP32 的路线 B——路线 B 依然成立，只是不再是首选。

### 0.1 为什么这条比"外挂硬件"好

- 零硬件、零额外供电、零配对麻烦；
- iOS 侧只多两段代码：EA 会话（读写 JSON 行）+ `NEHotspotConfiguration` 入网，后面的 mySPIN 投屏一行不改；
- 官方 App 不启动，就没人跟我们抢 7195，用户最烦的"占用、抢不过"从根上消失。

### 0.2 背景：这条路有完整先例

`hackasaki-spinbridge`（GitLab，2026-10）—— 独立重写的 mySPIN 客户端，**不使用官方 Kawasaki SPIN App**，直接连 H2 SX 的 TFT，出画面、收车把按键、读车辆数据，已在实车跑通。`docs/PROTOCOL.md` 第 10 章 "Direct connection to the dash" 就是完整流程。

杜卡迪的 Ducati Connect 和川崎 SPIN 是**同一套 Bosch mySPIN**——官方包名就叫 `com.bosch.myspin.ducati_launcherapp`，是 Bosch 的白牌 launcher，和 Kawasaki SPIN 同源。所以第 10 章对我们是可迁移的。

但 iOS 和 Android 不是一回事：SpinBridge 是 Android，它能做的两件事（RFCOMM 服务端、Wi-Fi Direct P2P）iOS 第三方都做不了。杜卡迪走的是 AP+PSK 而不是 P2P，这一点帮我们绕过了第二道门；第一道门用 MFi 方式过。

---

## 1. 最重要的认知纠正：不是我们叫醒车机，是车机来连我们

我们此前的假设是"官方 App 用私有蓝牙通道把车机的 Wi-Fi 叫醒"。第 10 章显示的流程完全相反——**三步全部由车机（仪表）发起**：

1. **蓝牙**：车机主动连手机的 RFCOMM 服务（UUID `31FD954E-8138-4367-A201-0276B9716FB1`，服务名 `MySpinBluetooth`），手机应答一段 JSON 握手（`phoneDetectRequest → iviDetectResponse → phoneInitRequest → iviInitResponse → WLAN 状态交换 → P2P 连接请求`）。
2. **Wi-Fi**：手机按车机给的方式加入组网（PBC 按键 或 PIN），车机是 group owner。
3. **发现**：车机在 **UDP 8158** 上广播自己 `{"hostname","port","identification":{"manufacturer":"Kawasaki"|"BSOT",...}}`，手机收到后开 TCP。
4. **投屏**：TCP 上跑我们已经在用的那套（握手 128→1→2→11→12→14→18→17，type 25 请求 / 26 JPEG）。

对照我们的抓包记录，杜卡迪的握手序列 `1→2→11→12→14("iOS")→18→17` **和上面完全一致**，端口 7195 就是我们已知的那个。也就是说：**我们缺的从来不是投屏协议，而是前面那两步"蓝牙协商 + 入网"。**

这条也顺手解释了用户现在最烦的那个现象：官方 App 一开就提示"占用"、要试很多次才连上——因为官方 App 在后台**也占着 7195 并且会自动重连**。谁先握住 socket 谁赢，我们是被动的一方。

---

## 2. 杜卡迪与川崎的关键差异：AP + 动态密码

SpinBridge 文档里明确写了：车机作为 **P2P group owner**，手机是 client；`AP`/`PSK` 模式在报文集里存在，但川崎的 launcher 和 SpinBridge 都**拒绝用它**。

而我们的杜卡迪实测是：热点名 `WLAN DUCATI#0624`，**每次连接密码都变**（`nD#1fWI@WIBAXYGw8JRC` → `sA1Zc@i#iROuxzMSQZQV`）。这正是 **AP + PSK** 模式的特征——车机开热点，密码通过蓝牙握手临时下发。

这个差异是**好消息**，因为它绕开了 iOS 最不擅长的一件事：

| 步骤 | 川崎（P2P） | 杜卡迪（AP+PSK） | iOS 第三方 App |
|---|---|---|---|
| 蓝牙协商 | Classic RFCOMM 服务端 | **Classic（实测确认）** | 需 `ExternalAccessory` + 协议字符串 |
| 入网 | Wi-Fi Direct P2P join | 普通 Wi-Fi 连热点 | P2P ❌ / 普通连接 ✅（`NEHotspotConfiguration`） |
| TCP 投屏 | ✅ | ✅ | ✅ |

也就是说：杜卡迪走普通 AP 而不是 P2P，**替我们省掉了 iOS 最做不到的那一步**；剩下的蓝牙那一段，用 `ExternalAccessory` 过，前提是拿到协议字符串。

---

### 2.5 判定结论（已闭环）

- 官方包名 `com.bosch.myspin.ducati_launcherapp`（2.26.0，2026-08）= Bosch mySPIN 白牌 launcher，与 Kawasaki SPIN 同源同 SDK。
- iOS 第三方 App 连经典蓝牙设备只有 `ExternalAccessory` 一条路；连 BLE 才是 CoreBluetooth。**不存在第三条。**
- 用户实测：车机出现在 iPhone「设置 → 蓝牙」且可点选连接 → **经典蓝牙**，因此走 `ExternalAccessory`。

剩下的唯一未知量是协议字符串，读取方式见 §0。

---

## 3. 三条路线

### 路线 A（首选，纯软件，零硬件）— ExternalAccessory

做法：
1. 从官方 ipa 的 `Info.plist` 读出 `UISupportedExternalAccessoryProtocols`；
2. 我们 App 的 `Info.plist` 声明同一个协议名；
3. `EAAccessoryManager.shared().connectedAccessories` 找到车机（用户在设置里点一下连上），`showBluetoothAccessoryPicker` 作为兜底；
4. 打开 `EASession`，得到 `inputStream` / `outputStream`，按 mySPIN 的 JSON 行协议应答（`phoneDetectRequest → iviDetectResponse → phoneInitRequest → iviInitResponse → WLAN 状态 → 拿到 SSID+PSK`）；
5. `NEHotspotConfiguration` 加入 `WLAN DUCATI#xxxx`；
6. `192.168.10.2:7195` 走现有握手 + 投屏，**这部分代码一行不改**。

代码基础：项目里 `App/ANTBMSClient.swift` 是现成的 BLE 实现可作参考；EA 部分是新写的，但只有"流 + 按行拆 JSON"这点逻辑，量很小。

风险：① 协议字符串可能不是简单的反 DNS 名，读出来才知道；② 车机可能要求特定握手才能开 session（若有，会在 `accessoryDidConnect` 后暴露）；③ 极少数情况 Apple 侧对协议有绑定，那就退路线 B。

### 路线 B（保底，加一个 30 元的小硬件）

前提：路线 A 的协议字符串不可用（或 Apple 侧有绑定）。

做法：ESP32（或一台旧安卓）当"蓝牙钥匙"：
- 它注册 RFCOMM 服务、完成 JSON 握手、拿到 PSK；
- 然后把 SSID/PSK 通过 **BLE 广播/特征值**发给 iPhone（iPhone 读 BLE 没问题）；
- iPhone 用 `NEHotspotConfiguration` 入网，剩下的照旧。

优点：iPhone 侧代码几乎不变，ESP32 侧可以照抄 SpinBridge 的 `direct/` 实现。缺点：多一个要供电的小盒子。这条路不优雅，但一定走得通。

### 路线 C（今晚就能改善，不开发）

现状下把"抢不过官方 App"这件事变得可控：
1. 官方 App 连上、热点出现后，**从多任务里划掉它**（热点在车上，不在 App 里，划掉不影响热点）；
2. 到 iOS 设置里把 Ducati Connect 的「后台 App 刷新」关掉，「位置」改为「使用时」——它就不能在后台自动重连抢 7195；
3. 我们这侧补上"占用后自动重连 12 次 / 1.5 s"（`ducati-mirror` v0.8 已有实现，CarWithin 侧还没有）。

这条不是终局，但能把"要试很多次"变成"基本一次成功"，而且改动很小。

---

## 4. 要跟 ChatGPT 对齐的问题（已更新）

1. 杜卡迪车机宣告的 `UISupportedExternalAccessoryProtocols` 协议名是什么？有没有已知值（例如 `com.bosch.myspin.*`）？
2. 用 `ExternalAccessory` 打开非官方 App 的 session，车机侧会不会做额外校验（例如只接受特定 bundle id / 只在特定握手后开流）？
3. `NEHotspotConfiguration` 加一个**每次密码都变**的热点，是否必须先 forget 才能重复加入？已知坑？
4. 不走官方 App 时，车机是否要求"已授权手机"白名单（H2 SX 不需要，见 D1；杜卡迪未知）？
5. 若路线 A 失败：ESP32 做 SPP 服务端 + BLE 转发 PSK 给 iPhone，有无现成固件可抄？

---

## 5. 合规边界

SpinBridge 的口径：只为互通反编译，不复制对方代码，产出独立实现，按 §69e UrhG / 2009/24/EC 第 6 条说明。我们照同样口径：只做互通、不复制代码、不分发对方资源，对外分发时写进说明。

需要诚实记一笔：绕开官方 App 依赖的是车机本身的 MFi 认证，属于"让自家 App 跟自己家的车互通"。只要不分发给第三方用于商业用途，风险可控；对外分发前要重新评估这一条。

---

## 6. 建议的下一步

1. **【半小时，最优先】** Mac 上用 Apple Configurator 2 / iMazing 下载官方 ipa → 解压 → 读 `Payload/*.app/Info.plist` 的 `UISupportedExternalAccessoryProtocols`。这一步决定路线 A 是否成立。
2. 拿到字符串后，先写一个**只连不发帧**的最小验证：EA session 打开 + 打印收到的 JSON。上车 2 分钟即可判定，不用等整套做完。
3. 通了再接入网和投屏。
