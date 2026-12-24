# Phase 1 诊断模块 · 独立代码审查记录

审查范围：`760ac03..f317d86`（提交 `539398c`、`f317d86`），6 文件 +902/−2。
审查方式：逐文件通读 + tree-sitter 语法解析 + pbxproj 结构解析。
**边界声明：本机为 Linux，无 Xcode。以下所有结论都不等于「Xcode 编译通过」或「真机/实车通过」。**

## 一、iOS 16 API 可用性

| 项 | 结论 |
| --- | --- |
| `CBCentralManager(delegate:queue:options:)` + `CBCentralManagerOptionShowPowerAlertKey` | 可用，iOS 10+ |
| `scanForPeripherals(withServices:options:)` + `AllowDuplicatesKey` | 可用；允许无限扫描时长，本例另设 30 秒自停 |
| 广播键 `LocalName / ServiceUUIDs / ManufacturerData / TxPowerLevel / IsConnectable` | 全部为 iOS 7+ 公开键，取值类型分别 `String`、`[CBUUID]`、`Data`、`NSNumber`、`NSNumber` |
| `CBManager.authorization`（`CBManagerAuthorization`） | iOS 13+，已用 `#available` 包裹；iOS 16 目标下恒可用 |
| `CBPeripheralState` 四态 | 可用 |
| `CBCharacteristicProperties` 八个成员（含 iOS 16 新增 `extendedProperties`） | 可用；用 `contains` 判位，不含位运算硬编码 |
| `EAAccessoryManager.shared()` / `connectedAccessories` / `registerForLocalNotifications()` | 可用，iOS 3+ |
| `EAAccessory` 的 `name/manufacturer/modelNumber/connectionID/isConnected/protocolStrings` | 均公开；`connectionID` 为 `UInt`，本模块转 `Int` 展示，未参与逻辑 |
| `UISupportedExternalAccessoryProtocols` | 未添加——协议名未知，加空数组或错值会静默失效，故保持不动 |
| `UIListContentConfiguration` | iOS 14+，目标 16，可用 |

## 二、类型与代理回调

- `Device: Hashable` 由合成实现，所有存储属性（`UUID/String/Int/[String]/Date`）均可哈希，成立。
- `didDiscover` 中 `RSSI: NSNumber` → `intValue`；`advertisementData` 各键均先 `as?` 再解包，无强转。
- `peripheral.delegate = self` 在 `didConnect` 里才设置，`discoverServices` 紧随其后，回调顺序正确。
- `describe(_ state: CBManagerState)` 与 `describe(_ state: CBPeripheralState)` 为重载，签名不冲突。

## 三、状态机与生命周期

- `phase` 由 `centralManagerDidUpdateState` 单点赋值，六态 + `@unknown default` 全覆盖。
- `startScan` 前置校验 `state == .poweredOn`，另在状态变为非 poweredOn 时主动收起 `isScanning` 并 `teardownTimers()`。
- `scanTimer` 为 `repeats: false`，回调内 `stopScan()` 会 `invalidate` 自身——在回调中失效定时器是合法用法，无递归。
- `deinit` 顺序：先停定时器、再移除通知观察者；本次补上 `eaObservers.removeAll()` 与 `EAAccessoryManager.unregisterForLocalNotifications()`，避免长生命周期 App 里通知中心悬挂注册。

## 四、本次审查发现并已修复（提交见仓库）

1. **广播字段被 nil 覆盖（真实缺陷）**：`AllowDuplicates` 下同一设备会收到多种广播包，主包带名称/厂商数据、后续包可能只带服务 UUID；原实现无条件赋值，会把已采集到的厂商数据与服务列表冲空。改为「缺失字段保留上一次值」。
2. **扫描期 UI 刷新失控（性能缺陷）**：每次广播都 `notify()` → `tableView.reloadData()`，每秒可达数十次。改为同一轮事件循环内合并为一次回调。
3. **界面日志无上限（内存缺陷）**：引擎侧有 4000 行上限，但 `UITextView` 文本只增不减。改为界面层保留最近 600 行。
4. **EA 通知注册未注销**：见上。

## 五、明确未验证项

- Xcode 编译、链接、`xcodebuild archive`、IPA 打包与结构校验：**均未执行**。
- 真机、实车、真实车机蓝牙可见性：**均未执行**。
- 上文「API 可用」判断来自 SDK 文档口径与代码审读，不等于编译期符号解析已通过。

## 六、默认启动路径影响面

- 唯一入口改动在 `SceneDelegate.scene(_:willConnectTo:options:)`：仅当 `-ducatiProbe` 参数或 `DUCATI_PROBE=1` 环境变量存在时短路到诊断界面，否则下一行原样构造 `ReceiverViewController`。
- 未改 `Info.plist`、entitlements、Bundle ID、签名配置、MFi 材料、投屏链路任何一行。
