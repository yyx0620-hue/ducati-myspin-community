# DUCATI-PROBE-PHASE1-REPORT

分支：`diag/ducati-direct-connect-probe`
起始提交：`760ac0304725eab4e4646a0ef16340f26a64ad6e`
本次提交：`539398c`（诊断模块）+ 本文档所在提交

## 一、改动范围

| 文件 | 类型 | 说明 |
|---|---|---|
| `App/DucatiBluetoothProbe.swift` | 新增 | 诊断引擎：CoreBluetooth 扫描/连接/GATT 只读枚举 + ExternalAccessory 快照 + 脱敏日志 |
| `App/DucatiProbeViewController.swift` | 新增 | 独立诊断界面，四按钮（开始扫描/停止扫描/导出诊断日志/清空）+ 两段列表 + 日志视图 |
| `App/AppDelegate.swift` | 修改 | SceneDelegate 增加一个分支：仅当启动参数含 `-ducatiProbe` 或环境变量 `DUCATI_PROBE=1` 时，根控制器替换为诊断界面 |
| `TDSCarKit.xcodeproj/project.pbxproj` | 修改 | 登记两个新源文件（PBXFileReference / PBXBuildFile / group children / Sources 阶段），未改任何 build settings、Bundle ID、签名或 entitlements |

未触碰：`main`、`stable/build-30`、Build30–37 任何 tag、`DucatiMySpinOutput`、`DucatiGridMapper`、`ReceiverViewController` 投影逻辑、`App/BundledIdentity`、`App/Info.plist`、`App/TDSCarKit.entitlements`。

## 二、实现了什么

### A. 工程现状核对（编码前读过）

- 入口：`App/AppDelegate.swift` 的 `@main AppDelegate` + `SceneDelegate`，单场景 `UISceneConfiguration(name: "Receiver")`，根控制器 `ReceiverViewController` 套在 `UINavigationController` 里。
- 目标：单一 app target `TDSCarKit`，`IPHONEOS_DEPLOYMENT_TARGET = 16.0`，`SWIFT_VERSION = 5.0`，旧式手写 `project.pbxproj`（`objectVersion = 56`，无 file-system-synchronized group，新文件必须显式登记）。
- 已有蓝牙：`App/BLEBootstrap.swift` 是**本机当 BLE 外设（peripheral）**，不是扫描方；本次诊断是 `CBCentralManager` 中央角色，两者互不复用。
- 权限文案：`App/Info.plist` 已有 `NSBluetoothAlwaysUsageDescription`，本次未改。
- entitlements：仅 `com.apple.developer.networking.wifi-info`，与蓝牙诊断无关，未改。

### B. CoreBluetooth 前台扫描

- `CBCentralManager(delegate:queue:options:)`，`queue: .main`，关闭系统电源弹窗（`CBCentralManagerOptionShowPowerAlertKey: false`），状态由我们自己显示。
- 只有 `state == .poweredOn` 才允许扫描；其余状态（`poweredOff` / `unauthorized` / `unsupported` / `resetting` / `unknown`）分别落到不同中文状态，不合并成一句“失败”。
- 扫描用 `scanForPeripherals(withServices: nil, options: [AllowDuplicates: true])`，不做任何服务 UUID 过滤，也不硬编码杜卡迪 UUID。
- **有界扫描**：30 秒自动停止，另有显式“停止扫描”按钮；连接前自动停扫，避免后台无限扫描。
- 记录字段：本地名（若有）、`identifier` UUID、RSSI、广播服务 UUID 列表、厂商数据（十六进制）、发射功率、可连接标志、首次/最近发现时间、广播次数、当前连接态。
- **按 `identifier` 去重**：重复广播只更新 RSSI/时间/次数，不新增行。
- 连接/断开均由用户点选触发，`didConnect` / `didFailToConnect` / `didDisconnect` 三个回调各自写日志，错误原因原样记录，不修饰成“基本成功”。

### C. GATT 只读枚举

- 连接成功后 `discoverServices(nil)`，再到每个服务 `discoverCharacteristics(nil, for:)`。
- 输出服务/特征 UUID 与属性位（read / write / writeNoResp / notify / indicate / broadcast / signedWrite / extended）。
- **不读特征值、不写特征、不订阅通知**，日志里明写这一句。
- 服务数为 0 时明确提示“该设备未暴露任何 GATT 服务（可能只支持经典蓝牙）”——这正是我们要验证的关键分叉。

### D. ExternalAccessory 可见性

- `EAAccessoryManager.shared().registerForLocalNotifications()`，监听 `EAAccessoryDidConnect` / `EAAccessoryDidDisconnect`，事件到达即刷新快照。
- 快照字段：`name` / `manufacturer` / `modelNumber` / `connectionID` / `isConnected` / `protocolStrings`。
- 列表页脚固定写明：ExternalAccessory 只对 MFi 认证配件开放，不是通用 RFCOMM；系统蓝牙列表能看到车机 ≠ 本 App 能交换数据。
- **没有创建任何 `EASession`**，因为协议字符串尚未取得；空快照也标注为“正常结果，不是错误”。

### E. 日志与导出

- 每行带毫秒时间戳；上限 4000 行，超出丢最旧。
- 日志头固定写入：App 版本/build、iOS 版本、机型（`uname` machine 串）、蓝牙授权状态、`NSBluetoothAlwaysUsageDescription` 是否存在、本次边界声明。
- 导出为 `ducati-probe-<时间戳>.txt` 到临时目录，走系统分享面板；导出尾部追加脱敏说明。
- 无网络上传、无第三方 SDK、无持久化写入。

## 三、验证到什么程度（区分实测与未实测）

| 项目 | 结果 | 证据 |
|---|---|---|
| Swift 语法解析 | 通过 | `tree-sitter-swift` 解析三个改动源文件，`ERROR`/missing 节点均为 0 |
| `project.pbxproj` 结构 | 通过 | 自写 OpenStep 解析器完整解析到文件末尾，无游离 token；`{}`/`()` 配平；新增 4 个 ID 引用数分别为 3/2/3/2，与预期一致 |
| 编译（`xcodebuild`） | **未实测** | 当前执行环境是 Linux 云主机，无 Xcode/Swift 工具链；「YYX的MacBook Pro」环境此刻不可用 |
| 真机运行 | **未实测** | 无设备、无签名材料，且本任务不允许出 IPA |
| 实车验证 | **未实测** | 需要用户按第四节操作 |

**必须说清楚**：语法解析不等于类型检查。`UIListContentConfiguration`、`CBManager.authorization`、`EAAccessory` 这些 API 的可用性是按 iOS 16 deployment target 选的，但**没有经过 Swift 编译器验证**。第一次编译若报错，最可能出在 Auto Layout 约束或 `UIListContentConfiguration.TextProperties` 字段名这类细节，改动量很小。

## 四、用户侧怎么跑这次真实验证

**本机编译（Mac，需要你的 Xcode）**

1. `git fetch && git checkout diag/ducati-direct-connect-probe`
2. 打开 `TDSCarKit.xcodeproj`，选 `TDSCarKit` scheme
3. 在 Scheme → Run → Arguments Passed On Launch 里加一项 `-ducatiProbe`（或 Edit Scheme 里设环境变量 `DUCATI_PROBE=1`）
4. 用自己的 Apple ID 签名，装到 iPhone
5. 启动后直接进入「杜卡迪蓝牙诊断」界面，不进投屏页

**命令行等价写法**

```
xcodebuild -project TDSCarKit.xcodeproj -scheme TDSCarKit \
  -destination 'platform=iOS,id=<你的设备UDID>' \
  -allowProvisioningUpdates build
```

**在车上要做的三件事（按顺序，互不替代）**

1. 车机上电、开蓝牙（不用开官方 Ducati Connect），点「开始扫描」30 秒，看「已发现设备」里有没有车机。
2. 如果有，点那一行「连接」，看状态是否变成「已连接」，以及「GATT 服务与特征」是否列出内容。
3. 点「ExternalAccessory 配件」看有没有可见配件与协议字符串；没有是正常结果。

然后把「导出诊断日志」的 txt 发我。

**三个结果分别意味着**

- 扫都扫不到 → iOS 层这套公开 API 看不到车机，CoreBluetooth 这条路在 BLE 侧不成立（只能走 MFi/EA 或放弃）。
- 扫到但连不上 → BLE 连接被拒或对端不支持，记录错误码即可判定。
- 连上但服务为 0 → 车机确实是经典蓝牙设备，只广告不提供 GATT。这条几乎可以确定是真实情况，因为 Android 侧证据是 RFCOMM。

## 五、已知限制

1. 未编译、未真机、未实车（见第三节）。
2. `identifier` UUID 是 iOS 侧按设备生成的稳定标识，不是 MAC；日志里保留它是为了区分设备，不含个人信息。
3. 第一阶段**没有**任何 Wi-Fi 唤醒、没有 `EASession`、没有 mySPIN 报文，所以“能不能投屏”这次一定测不出来——这是刻意设计，避免和第二阶段混在一起。
4. 经典蓝牙 RFCOMM 在 iOS 上没有公开的通用入口。若第一步结果落在“连上但服务为 0”，结论就是：**要么拿到车机宣告的 MFi 协议字符串走 EA，要么这条路在 iOS 上不成立**，不存在第三条公开 API 路径。

## 六、下一步（等评审）

Phase 1 到此为止。Phase 2 需要先拿到下面任一材料才能启动，否则只能停在“看得到、开不了”：

- 官方 iOS `Ducati Connect` 的 ipa（解 `UISupportedExternalAccessoryProtocols` 协议名字符串）
- 或车机侧 MFi 认证信息 / 配件协议文档
