# Build 34 交付说明

日期：2026-12-12　分支：`build33/ducati-dpad`　代码：`aa812ce`　CI：run `48866603798`（1m5x，success）

## 产物

- 文件：`DucatiMTS-Connect-build34.ipa`，6.3 MB
- SHA-256：`bc2a7d89408c50a229e2a4dc252701d7bb6892873232f70c587e424bc768b450`
- Bundle ID：`com.example.ducatilink`（与 build 30 一致，未改）
- `CFBundleVersion` 34，`CFBundleShortVersionString` 1.1.2，显示名 Ducati MTS Connect
- MFi 三件套在包内：`certificate.p7b` / `leaf.cer` / `private.x963`
- unsigned

## 按键映射（默认四向独立）

| 摇杆 | 报文 | CarPlay 动作 |
| --- | --- | --- |
| 上 | X=0 Y=−1 | 焦点向上移动 |
| 下 | X=0 Y=+1 | 焦点向下移动 |
| 左（短按） | X=−1 Y=0 | 焦点向左移动 |
| 右 | X=+1 Y=0 | 焦点向右移动 |
| 确认 | buttons bit0 | 呼出操作按钮 / 确认当前选项 |
| 左（长按 ≈1s） | 不发报文 | 杜卡迪原厂退出，App 不接管 |

备用模式 `wheel`（设置可切）：上/左＝滚轮 −1，下/右＝滚轮 +1，确认＝select。

## 改动文件

- `App/CarPlayInfo.swift`：`knobReport` 增加可选 `x` / `y` 参数，默认 0，旧调用报文不变
- `App/NativeReceiver.swift`：`dispatchDucatiHandlebar` 两模式映射 + 逐次日志
- `App/DucatiMySpinOutput.swift`：语义上报 + LEFT 抬起判定（400ms）
- `App/ReceiverViewController.swift`：车把按键页新增“按键功能”分组与模式切换，删除无关的蓝牙音量键文案
- `App/Info.plist`：版本 33 → 34

未改：HID 描述符与设备 UUID、会话声明数组、握手序列、`ClientInit` 能力位、软键声明、端口、视频/解码/编码/帧队列、MFi 身份、Bundle ID、build 30/31 基线。

## 仍未验证（不得当成已实现）

1. X/Y 两个轴能否驱动 CarPlay 焦点移动——本轮实测的核心问题。
2. 确认键在导航界面无控件时第一次按下是否只是空操作（即“先呼出、再执行”的两段式是否天然成立）。
3. 左键长按期间车机是否照旧不转发报文（build 31 实测为 0 条，本轮复测）。

## 实车验收步骤

1. 出画正常 → 2. 主页按 下×3、上×1 → 3. 按 右 一次 → 4. 确认进入 App → 5. 列表内上下 → 6. 导航界面按确认观察是否呼出按钮、再按是否执行 → 7. 左键长按约 1 秒回原厂仪表 → 8. 若四向全无反应，切“一维滚轮”再试一次 → 9. 导出日志。
