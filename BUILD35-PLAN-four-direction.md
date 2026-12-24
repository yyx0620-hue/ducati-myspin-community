# Build 35 计划：四向输入改走旋钮 tilt/nudge，而非 X/Y 轴

## 一、Build 34 实车结论（已判定）

| 项 | 结果 |
| --- | --- |
| 五键解析（type=67/kind=5） | 通过，46/88/32/34/34 次，无未识别 |
| 注入通路 | 通过，无「未发送」错误 |
| **一维滚轮模式** | **可用（用户实车确认）** |
| **四向独立（X/Y 轴）** | **不可用（用户实车确认）** |
| 左键短按判定 | 通过，0–35 ms 全走短按 |
| 左键长按 | 本轮未测（无 >400 ms 记录） |

结论：`knobReport` 的 X/Y 两个字节不驱动 CarPlay 焦点，该通道判为**证伪**。

## 二、Apple 官方依据

WWDC16「Developing CarPlay Systems, Part 1」原文：

> Knobs are supported by the head unit, sending rotate, select, and back events. This is the minimum set of supported features… **Some knobs also support a tilt or nudge feature. This capability is supported by the CarPlay UI.**
> Vehicle touchpads report x, y coordinates as well as select and a back button.

也就是说：`X/Y` 是给**触控板**用的绝对坐标；旋钮的四向是另一个能力——**tilt / nudge**，CarPlay UI 明确支持。
我们的旋钮描述符里没有声明任何方向位，只有 5 个填充位，所以 iOS 没有四向可读。

## 三、Build 35 方案（两个变体，一次装车即可比较）

关键：**报文长度保持 4 字节不变，只改描述符里那 5 个填充位的用途**。

字节 0 现状：`bit0` 选择、`bit1` AC Home、`bit2` AC Back、`bit3–7` 填充。

- 变体 A「四向按钮位」：声明 Button 2–5 = 上 / 下 / 左 / 右，占 `bit3–6`，留 1 位填充。
- 变体 B「帽开关」：声明 Generic Desktop Hat switch(0x39)，逻辑值 0–7，占 `bit3–6`，留 1 位填充。

两种变体都不改 X/Y、滚轮字节，不改报文长度，不改握手与设备 UUID；在设置里选择，重连输出后生效。

判定顺序：A → 若无效切 B → 若都无效，则说明该 iOS 版本不接受我们声明的 tilt，退回滚轮并把结论固化。

## 四、风险与回退

1. 描述符被系统拒绝时，可能连带旋钮/确认失效。回退：设置切回「填充位（当前）」并重连即可，无需换包。
2. 不涉及 MFi 身份、Bundle ID、握手序列、能力位、端口与视频链路。
3. 未验证前不写入任何「已支持四向」的文案。

## 五、待授权

构建 Build 35（含 A/B/回退三档切换）需要用户明确同意。
