# build 31 诊断版交付说明（2026-12-12）

## 一、方案变更（用户裁定）

原先的"独立诊断 App"路线**暂停**。用户决定：不做新 App，直接把诊断日志并入 build 30 谱系，打出 build 31 覆盖安装，先取实车数据，看过数据再决定新 App 的按键映射实现。

因此 `WORKBUDDY-START-INSTRUCTIONS-20261212.md` 里"独立 Bundle ID / 不含身份资产"的要求**在本版不适用**；本版与 build 30 同 Bundle ID、同内嵌身份、同协议，仅多出只读日志。

## 二、分支与提交

| 项 | 值 |
| --- | --- |
| 分支 | `build31/handlebar-diagnostic` |
| 基线 | `79b32ff`（= build 30 = `stable-build-30-ducati-verified`） |
| 诊断代码 | `2819991`（cherry-pick 自 `ad34fca`，+58 行） |
| Q1/Q3 + 版本号 | `1d6cf7b`（+21 行代码，`CFBundleVersion` 30→31） |
| 文档 | `c010c8c`、本次提交 |
| CI | run `48856989197`，1m44s，success |

## 三、与 build 30 的完整差异

```
 App/DucatiMySpinOutput.swift | 79 +++++++++++++++++++++
 App/Info.plist               |  2 +-
 2 files changed, 80 insertions(+), 1 deletion(-)
```

代码内容全部是新增日志：

1. `diagnosticClientInit(_:)`：把 `DucatiClientInit` 已解析但从未读过的字段全部打印，含 `caps / compressionSupported / customData / keyCodes / keyCount`。
2. `case .softkeyEvent, .touchEvent, .clientCustomData`：`logInboundInputCandidate`，输出 `t=…s type=… len=… hex=前64字节`，每类上限 40 条。
3. 67 首字节为 5 时，按参考实现 `kind(u8)+action(u16)+key(u8)` 试读一次，仅记录。
4. `logUnrecognizedPayload`：未识别类型前 64 字节，每类 ≤3 条、≤24 类（Q3 裁决）。
5. `stopLocked()` 清空两个诊断计数字典（Q1 裁决）。

**未改动**：报文构造与发送、握手序列、`serverInit` 软键声明、`serveFrame`/`quickJPEG`、解码/编码/连接、身份与签名。

## 四、产物核验

| 检查项 | 结果 |
| --- | --- |
| 文件 | `CarWithin-1.1.2-DucatiMySpin-unsigned.ipa`，6.3 MB |
| CFBundleIdentifier | `com.example.ducatilink`（与 build 30 相同，用于覆盖安装） |
| CFBundleVersion | **31** |
| CFBundleShortVersionString | 1.1.2 |
| CFBundleDisplayName | Ducati MTS Connect |
| MFi 身份材料 | 历史私有构建曾随包打入自备 MFi 身份；**本公开仓库不含任何 `certificate.p7b` / `leaf.cer` / `private.x963`** |
| 签名 | 未签名，仍由 Sideloadly 自签 |
| SHA-256 | `bb18c5140098d01fc582b3d9ea5100e345e757f06b65bac3c6101d1f758a9e43` |

## 五、实车采集后怎么读日志

检索三个关键词：

- `诊断：ClientInit` —— 看 `caps`、`keyCodes`、`keyCount`。若 `keyCodes` 非空，就是车机声明了软键能力，映射有据可依。
- `诊断报文 t=` —— type 31/33/67 的真实原文。按摇杆动作逐条比对 `hex`，能直接看出哪个字节随动作变化。
- `诊断报文(未识别)` —— 若按键走的是未在枚举里的类型，会在这里露出前 64 字节。

判读纪律：出现某类型**不等于**它就是摇杆；必须证明"按下 UP 时 X 字节由 A 变 B、松开恢复"。

## 六、风险与未验证

1. 若摇杆事件根本不经过 mySPIN，日志将只在 ClientInit 阶段有输出，按键期间无任何新增行——那就说明来源端（A 路）在协议层不成立，需要换取证方向。
2. build 31 覆盖后设备上不再有 build 30，回退需重装 Release 里的 build 30 IPA。
3. 日志频率已限制，但长会话仍可能产生较多行；建议单轮采集控制在 5 分钟内。
4. 本版仅编译通过，**未实车验证**。

---

# 七、build 31 实测结果（2026-12-12 03:30，日志 current 6.log）

## 7.1 结论：A 路成立

车机**确实**通过 mySPIN 把原厂摇杆按键转发给 App：`type=67`、`clientCustomData`、`kind=5`。此前三份日志里"按键报文 0 次"的判断，是因为旧版本只打长度不打原文——本次开日志后，旧构建也留下了 5 条 `车机报文 type=67 长度 14（未处理）`（01:06 / 01:31 / 01:52 / 01:59 / 02:39），说明该通道一直都在。

## 7.2 报文结构（14 字节，已由 36 条样本验证）

```
偏移  长度  含义
0     1     kind = 0x05（车把按键）
1     2     id，小端：1 = 按下，2 = 抬起
3     2     payload 长度，小端 = 9
5     1     key code
6     4     时间戳（毫秒，小端，单调递增，与日志时间差一致）
10    4     保留，全 0
```

与 `bridge/CarPlayBridge/MySpin/MySpinSession.swift` 的 `parseCustomData` 对照：bridge 记的是 `kind(u8)+action(u16)+key(u8)`，其中 `action` 对应本结构的 `id`，语义为 1=按下 / 2=抬起。

## 7.3 key code 与 ClientInit 声明完全吻合

`诊断：ClientInit … caps=0x335 … keyCodes=[12,14,30,31,32,33] keyCount=6`。

实测出现的 key 值：`12, 30, 31, 32, 33`，全部落在这 6 个声明值内；只有 `14` 未出现。

## 7.4 映射推导（按用户操作顺序对齐）

用户按序操作：UP×2、DOWN×2、LEFT×2、RIGHT×2、ENTER×2、LEFT 长按。日志前 10 次按下事件依次为
`30, 30, 31, 31, 32, 32, 33, 33, 12, 12`，一一对应：

| key | 按键 | 置信度 |
| --- | --- | --- |
| 30 | UP | 高（顺序严格对齐） |
| 31 | DOWN | 高 |
| 32 | LEFT | 高 |
| 33 | RIGHT | 高 |
| 12 | ENTER | 高 |
| 14 | 未出现，待定 | — |

## 7.5 未闭环的三点

1. **长按未观察到**：最长按下-抬起间隔 590ms，1500ms 长按没有出现在日志里，不能宣称长按可用。
2. **部分按下-抬起间隔只有 0–10ms**（ENTER/LEFT/RIGHT 多数如此），与真实手指操作不符，说明车机对某些键是"合成点击"，实现时应以 `id=1` 作为触发点，不依赖抬起时长。
3. **采样窗口内有重连**：03:32:01 出现第二次 ClientInit（t 归零），说明中途断过一次，后半段事件属新会话。

## 7.6 对实现的意义

- 映射数据已足够支撑第一版：UP/DOWN → 旋钮 wheel(-1)/(+1)，ENTER → select，LEFT → back，RIGHT → select，长按 LEFT → home（长按需先补证）。
- 注入端无需新建：`NativeReceiver.press(_:)` → `pressOnQueue` 已有通用入口。
- 仍需一次干净复测确认 key→方向，并单独验证长按是否产生不同事件。
