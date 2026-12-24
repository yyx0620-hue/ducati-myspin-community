# Build 32/33 检查结果与实施方案（等待用户确认后改码）

日期：2026-12-12　分支：`build33/ducati-dpad`（基线：build 32 `fe4dc30` / Issue #2 补充确认）

## 一、车把按键实验菜单：说明与原厂操作不一致之处

页面：设置 › 车把按键（实验）→ `ReceiverViewController.handlebarPage()`（约 4128 行起）

| # | 现状 | 问题 |
| --- | --- | --- |
| 1 | 杜卡迪档位下，页面直接落到**蓝牙音量键**区块（"音量键控制 / 按键映射 经典·Siri＋主页·自定义 / 音量自动拨回"） | 杜卡迪原厂摇杆走的是 mySPIN `type=67/kind=5`，**不经过蓝牙、也不是音量键**；用户看不到任何与摇杆有关的说明 |
| 2 | 唯一的按键语义说明在极核 AE6 分支："上下键移动焦点，确认键选择，长按确认唤出 Siri" | 杜卡迪没有这个分支，语义缺失；且"长按确认唤 Siri"对杜卡迪不成立 |
| 3 | 经典模式文案"单击上下移动，双击确认或返回" | 易被读成双击可确认/返回；摇杆没有双击语义 |
| 4 | 全页未提及"长按左键约 1 秒＝车机原生退出投屏" | 用户无法从 App 内得知该动作存在，也不知道它不由 App 接管 |

## 二、现有按键事件处理（代码事实）

1. 车机 → App：`type=67` 载荷 14 字节 `kind(u8)=5 | id(u16 LE,1=按下/2=抬起) | len(u16)=9 | key(u8) | ts_ms(u32) | 4×0`，解析在 `DucatiMySpinOutput.handleHandlebar(payload:)`。
2. 键值：30=UP、31=DOWN、32=LEFT、33=RIGHT、12=ENTER（build 31 日志按操作顺序对齐，18/18 有按下+抬起配对）。
3. 注入链：`NativeReceiver.press(_:)` → `pressOnQueue` → `CarPlayMediaSession.pressHID(CarPlayInfo.HID.knob, …)`，`release` 固定发 knob 空报文：
   - `.knobPrevious` → `knobReport(wheel: -1)`
   - `.knobNext` → `knobReport(wheel: 1)`
   - `.select` → `knobReport(select: true)`
   - `.back` → `knobReport(back: true)`
4. LEFT 长短按区分：按下记 `systemUptime` 并启动 400ms 计时器；抬起时若时长 < 400ms 才注入，否则丢弃；超时未抬起标记为长按，抬起一律不注入。实测短按 0–17ms、原厂长按约 1000ms，阈值两侧余量 23×/2.5×。
5. **物理限制**：CarPlay 旋钮 HID 只有一维 `wheel(±1)`，没有独立的上下左右四向。触摸注入（`CarPlayInfo.touchReport`）只能点坐标，不能移动焦点，主页图标网格上不采用。

## 三、实施方案

### 3.1 修改文件

| 文件 | 改动 |
| --- | --- |
| `App/DucatiMySpinOutput.swift` | 摇杆只做"语义上报"（新增文件级 `DucatiHandlebarKey`），不再自行决定 CarPlay 动作；LEFT 长短按保护不变 |
| `App/NativeReceiver.swift` | 新增 `dispatchDucatiHandlebar(_:)` 映射表 + 每次动作写日志；`.failed` 握手后不重连（build 32 已修） |
| `App/ReceiverViewController.swift` | `handlebarPage()` 增加杜卡迪分支：布局选择 + 五键说明，替换掉与摇杆无关的音量键文案 |
| `App/Info.plist` | `CFBundleVersion` 32 → 33 |

### 3.2 映射（原厂布局，默认）

| 摇杆 | CarPlay 动作 | 说明 |
| --- | --- | --- |
| 上 | 上一个（wheel −1） | 列表上一项 / 主页向左跳一格 |
| 下 | 下一个（wheel +1） | 列表下一项 / 主页向右跳一格 |
| 右 | 下一个（wheel +1） | 与"下"同一焦点轴，方便右手 |
| 左（短按 <400ms） | 返回（back） | CarPlay 内返回 |
| 左（长按 ≈1s） | **App 不注入** | 车机固件本地退出投屏，回杜卡迪仪表 |
| 确认 | 进入 / 选中（select） | 执行当前焦点 |

可选布局"纯方向键"：左也用来移动焦点（左上＝上一个），此时无返回键。

### 3.3 不影响 MFi 与投屏的保证

- 不新增任何 mySPIN 报文；只读 `type=67`，只复用既有 HID knob 注入入口。
- 不改握手序列、`ClientInit` 能力位与软键声明、端口、视频/解码/编码/帧队列。
- 不改 `Bundle ID`、`CFBundleVersion` 以外的包信息，不动 `App/BundledIdentity/` 三件套。
- 不覆盖 build 30 / `main` / 冻结 tag。

### 3.4 实车测试步骤

1. 安装后连车机出画，确认视频正常（回归）。
2. 设置 › 车把按键（实验）：看到"摇杆布局"和五键说明，切一次布局再切回。
3. 主页：按 下 ×3、上 ×1，看焦点是否按格移动；按 确认 进入 App；按 左 短按返回；再按 左 长按约 1 秒，确认回到杜卡迪原厂仪表。
4. 列表内（如音乐/设置项）：上/下移动，确认进入。
5. 取日志：`docs/logs/` 上传，核对 `摇杆 X 按下` 与 `杜卡迪摇杆 X → Y` 一一对应，长按应只有"不注入"行。

## 四、待用户裁决

1. 右键＝"下一个"是否接受？（备选：右键＝确认，或右键＝返回）
2. 是否需要保留"纯方向键（无返回键）"这个开关，还是只留原厂布局？
3. 上述方案确认后是否直接出 build 33 IPA 供实车验证。
