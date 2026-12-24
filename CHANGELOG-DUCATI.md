# Ducati MTS Connect · 构建与优化记录

杜卡迪 Multistrada V4 S（原厂 6.5 寸 TFT，848×304）专用构建。基于 CarWithin v1.1.2 官方源码，内嵌 MFi 身份，mySPIN 7195 输出模块自研。

每个版本的 IPA 都以 **GitHub Release 资产**归档（tag 见下表），提交与 Actions run 一一对应，可回溯。

| build | tag | 提交 | Actions run | 一句话 |
| --- | --- | --- | --- | --- |
| 40 | —（分支 `build40/nconnect-direct-link`，未发 Release） | `ff56171` | 50530076858 | 返工：mySPIN 蓝牙主动握手唤醒仪表 Wi-Fi——EA 会话层、凭证解析、主界面直连入口；产物 SHA-256 `32cf5a09…7a8c1e0`；阶段二实车握手/唤醒、阶段三入网投屏待验；投屏链路未改 |
| 40 | `build40/wake-session` | `85ff59f` | 50641192871 | 连接诊断：attemptID/Wi‑Fi 上下文/首包/FIN‑RST；握手前不发 ping；退避重连 3/6/12/24/48 s；网关发现 |
| 30 | `build-30` | `6e03bad` | 48844268470 | 原生 1:1 渲染，去掉 2:1 降采样 |
| 29 | `build-29` | `fbd5661` | 48843655373 | 会话重启不再花屏，不再丢帧 |
| 28 | `build-28` | `642c688` | 48838757214 | JPEG 0.66→0.92 |
| 27 | `build-27` | `f504889` | 48836057581 | 改名 Ducati MTS Connect |
| rt3 | `rt3` | `bbd49f6` | 48834038940 | 硬件解码，延迟消失 |
| rt2 | `rt2` | `07b1e22` | 48829932595 | 常推 12fps + 快速 JPEG |
| rt1 | `rt1` | `60b215a` | 48824828520 | 自适应推帧（未解决） |
| r2 | `r2` | `f0d5b52` | 48821213755 | 2× 渲染，首次实车出画 |
| r1 | `r1` | `82b4d2a` | 48818923888 | 首版，尺寸校验挡住 |

---

## build 40 · mySPIN 蓝牙主动握手唤醒 Wi-Fi（返工，分支，未发 Release）

**目标**：不启动原厂 Ducati Connect，由 App 经蓝牙/EASession 主动握手，把仪表 Wi-Fi 唤醒出来；参考 NConnect 的公开可见机制，不复刻其专有代码。

**改动**：

- 重写 `DucatiLinkSession`：EA 配件快照、协议匹配、EASession 建立、流按行拆 JSON、主动握手状态机（detect → init → WLAN 状态 → AP 连接请求）、阶段超时、报文脱敏与凭证宽松解析。
- 新增 `DucatiLinkViewController`：正常入口直连面板（不依赖启动参数），阶段状态、通信日志、凭证卡片（SSID/频段/密码 + 复制 + 打开 Wi-Fi 设置）、入网后回调启动现有 CarPlay。
- 主界面摩托车卡片新增「蓝牙直连唤醒仪表 Wi-Fi」入口（仅 ducatiMTSV4S 可见），复用现有 `DucatiMySpinOutput` 投屏链路。
- `Info.plist` 候选协议增加 `com.bosch.myspin.ducati_launcherapp`，`com.bosch.myspin` / `com.bosch.myspin.pairing` 兜底。
- 投屏链路（7195 / 8158 / JPEG / 手把按键）一行未改。

**未验证**：实车协议字符串、握手报文、AP 凭证下发、入网投屏；详见 `BUILD40-DIRECT-LINK.md` §6 证据矩阵。

---

## build 30 · 原生 1:1 渲染

**问题**：画面「不清」，地图路名、车道线发虚，彩色边缘有噪点。

**根因**：链路是 `1696×608 解码 → vImage 2:1 降采样 → 848×304 → JPEG`。2:1 平均会把细笔画糊掉，JPEG 再压一次彩色边缘；q 值拉到 1.0 也补不回降采样丢掉的锐度。

**改动**：

- `ReceiverViewController.planDisplay`：杜卡迪分支 1696×608 → **848×320 @30 原生渲染**（CarPlay 下限是高度 ≥320，不是 304）。
- `InstrumentVideoCanvas.quickJPEG`：新增同宽裁剪分支，`848×320 → 848×304` 用 `memcpy` 逐行拷贝，**不做任何缩放**；尺寸完全一致时走纯拷贝；仅长宽比一致时才回落 vImage 缩放。
- 送车机仍是 848×304，handshake 屏幕参数未变。

**收益**：横向像素 1:1，锐度回到源头；解码＋编码像素量降到 1/4，CPU/GPU、发热、卡顿同步下降。

**取舍**：上下各裁 8 行（2.5%），CarPlay 最上/最下边缘会被切一点；若底栏图标被切，改 848×336 再裁 16/16，仍是 1:1。

---

## build 29 · 会话重启不再花屏 + 不再丢帧

**问题定义**（用户澄清纠正了早期误判）：花屏**不是一闪一闪**，而是「停止再推送、车机断电、重新投屏」之后持续错块，直到重新连接才恢复。

**根因**：重连路径没有清理解码侧状态。`connect()` 只重置握手字段，`latest` 还挂着上一路流的帧、`lastJPEG` 没清、旧 `VTDecompressionSession` 继续复用；车机重投屏后是新一路流，新 P 帧被旧参数集／旧 session 解掉，参考链断 → 整屏错块直到下一个 IDR。

**改动**：

| 位置 | 之前 | 现在 |
| --- | --- | --- |
| 解码输入端 | 单槽，新覆盖旧，静默丢帧 | 有界有序队列（≤3 帧），按序解、不跳帧；真跟不上整段丢弃并重新对齐关键帧 |
| `connect()` | 只重置握手 | 解码器置空、参数集重置、`latest`/`lastJPEG` 清零、队列清空、关键帧到达前不推帧 |
| 解码异常 | 置 `waitingForKeyframe` | 追加清空画面缓存 + 关闭输出闸门 |
| 输出 | 解码即发布 | 新增 `publishDecodedFrames` 闸门，关键帧解出来之后才允许外发 |

**丢帧同源**：单槽丢中间帧会断 H.264 参考链，表现就是花屏 + 卡顿。改为有序小队列后正常一帧不丢；延迟仍由「只发最新解出来的帧」控制，不靠丢输入。

---

## build 28 · 提高 JPEG 质量

`serveFrame()` 两处：`qualities: [0.66, 0.5, 0.35] → [0.92, 0.85, 0.7]`，`byteLimit 1.5 MB → 2.5 MB`。

带宽：848×304 @q0.92 单帧约 100–150 KB，14 fps ≈ 12–16 Mbps，车机直连 Wi-Fi 余量足够。

结论：质量提升生效（JPEG 8–9 ms → 12 ms），但「花屏」并非压缩质量引起，最终由 build 29 解决。

---

## build 27 · 改名 Ducati MTS Connect

`CFBundleDisplayName` = **Ducati MTS Connect**，`CFBundleName` = DucatiMTS（避 16 字符上限），快捷指令标题同步改。Bundle ID 不变，覆盖升级保留数据。

---

## rt3 · 硬件解码，延迟消失

**根因**：解码吞吐只有 21.7 fps，低于源流 30–60 fps，队列积压 2–3 秒。

**改动**：`TailingH264Decoder` 打开 `kVTVideoDecoderSpecification_EnableHardwareAcceleratedVideoDecoder`；`append()` 改单槽只留最新帧 + `drainSamples()` 串行解码循环。

**实测**：延迟消失，解码约 25 fps。

---

## rt2 · 常推 + 快速 JPEG

`InstrumentVideoCanvas.quickJPEG()`（vImage 缩放 + ImageIO，104 ms → 8 ms，替代软件 CIContext）；`DucatiMySpinOutput` 改固定节拍常推（12 fps，pacer 0.08s），`noteRequest()` 只当开闸，0.4s 后直连 7195 跳过 UDP 监听。

**实测**：车机约 14 次/秒持续拉帧，「请求 1 次 · 发帧 1」的停帧问题解决。

---

## rt1 · 自适应推帧（未解决）

容忍解码积压、车机慢拉时自适应补帧。实车仍停在第一帧，被 rt2 取代。

---

## r2 · 2× 渲染，首次实车出画

848×304 被 `ReceiverConfiguration.validate()` 挡住（高度必须 ≥320），改 2× 渲染 1696×608 再降采样。首次实车出画成功。

---

## r1 · 首版

mySPIN 输出引擎（type1/2/11/12/14/17/18 握手、type25/26 拉帧、ping 保活）+ MTS V4 S 车型入口（848×304）。装到手机打不开——尺寸校验挡住。

---

## 产物固定信息

- Bundle ID：`com.example.ducatilink`（不改，覆盖升级）
- 版本：1.1.2，`CFBundleVersion` 随 build 递增（27 / 28 / 29 / 30）
- 类型：unsigned IPA。历史私有构建曾把 MFi 三件套打进 `Payload/TDSCarKit.app/` 根目录；**本公开仓库不携带任何身份材料**，也不分发 IPA
- 协议：TCP 7195（车机 192.168.10.2，手机 192.168.10.89），JPEG 全屏帧 type26，9 字节头 `u8 type|u8 0|u8 0|u16 0|u32 len`

## 取包

```bash
# 本仓库不含 Release 产物；如需归档，请在你自己的 fork 上自行发布
# gh release list -R <你的账号>/<你的仓库>
```