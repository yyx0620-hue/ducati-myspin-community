# 官方 APK 静态分析结论（决定性证据）

- 样本：`Ducati Connect 2.26.0`（APKPure，包名 `com.bosch.myspin.ducati_launcherapp`，31 MB，单 dex 6.1 MB）
- 方法：jadx 反编译 `classes.dex`，阅读协议枚举与蓝牙连接类
- 结论：**Wi-Fi 密码由车机生成，不是手机生成。固定密码这条路断了。**

---

## 1. 蓝牙：确认是经典 RFCOMM 服务端（与川崎完全同源）

```java
// defpackage/O6.java
private static final UUID n = UUID.fromString("31FD954E-8138-4367-A201-0276B9716FB1");
...
defaultAdapter.listenUsingRfcommWithServiceRecord("MySpinBluetooth", O6.n);
```

- UUID 与 `hackasaki-spinbridge` 文档里的 `MySpinBluetooth` **逐字符相同**；
- 用的是 `listenUsingRfcommWithServiceRecord` + `BluetoothServerSocket`，即**手机当服务端**、车机主动连进来。

这一条把 iOS 侧彻底钉死在 `ExternalAccessory` 上（核心蓝牙只能做 BLE），而且说明川崎那份协议文档对我们**逐字段适用**，不用再摸。

## 2. Wi-Fi：AP 模式下凭证由车机下发

反编译出的消息枚举（`defpackage/EnumC0911av.java`，mySPIN 蓝牙 JSON 报文类型表）：

```java
PHONE_WLAN_AP_CONNECTION_REQUEST  = "phoneWlanAPConnectionRequest"   → 字段：空
IVI_WLAN_AP_CONNECTION_RESPONSE   = "iviWlanAPConnectionResponse"    → 字段：SSID, FREQUENCY_BAND, PASSWORD

PHONE_WLAN_P2P_PBC_CONNECTION_REQUEST = "phoneWlanP2PPbcConnectionRequest" → 字段：DEVICE_NAME
IVI_WLAN_P2P_PBC_CONNECTION_RESPONSE  = "iviWlanP2PPbcConnectionResponse"  → 字段：DEVICE_NAME

PHONE_WLAN_P2P_PIN_CONNECTION_REQUEST = "phoneWlanP2PPinConnectionRequest" → 字段：空
IVI_WLAN_P2P_PIN_CONNECTION_RESPONSE  = "iviWlanP2PPinConnectionResponse"  → 字段：DEVICE_NAME, FREQUENCY_BAND, PIN
```

三个关键点：

1. **手机发起的 AP 请求是空包**——它什么都不带，只是说"我要连你的热点"；
2. **SSID 和 PASSWORD 出现在 `ivi…Response` 里**，也就是**车机回给手机**的；
3. 所以密码是车机端按会话生成的，手机侧只能接收，**不能指定**。

这解释了实测现象：热点不打开官方 App 就不出现（AP 由握手触发启动）、每次重连密码都变（每次会话新生成）。两者都是车机侧行为，我们改不了。

## 3. 对我们的直接影响

| 之前的设想 | 结论 |
|---|---|
| 我们生成密码、告诉车机，固定下来 | **不成立**，方向反了 |
| 密码固定 → iPhone 记住网络自动重连 → 免费全自动 | **不成立** |
| 车机服务菜单里改密码 | 不成立（V4 手册里设置菜单无网络项，热点配置在固件层） |
| 握手触发热点 → 我们拿密码 → 入网 → 投屏 | **成立**，但入网必须由系统完成 |

## 4. 剩下的路（按成本排序）

| 方案 | 自动 | 成本 | 备注 |
|---|---|---|---|
| 手动加入网络（复制密码粘贴） | 否，约 4 次点击 | 0 | 唯一免费且马上能用的 |
| 越狱 / TrollStore 注入能力 | 是 | 0 | 取决于系统版本（需 ≤ iOS 17.0 才有机会） |
| 付费开发者账号 + `NEHotspotConfiguration` | 是 | 688 元/年 | 官方 API，顺带解决 7 天签名过期 |
| 外挂中转（旧安卓当蓝牙钥匙 + 固定热点） | 是 | 二手设备约 200 元 + 一块固件 | 多一跳、多一个故障点 |

## 5. 仍然未知、且决定成败的一件事

蓝牙那段在 iOS 上能不能做，取决于官方 iOS 包的 `UISupportedExternalAccessoryProtocols` 协议字符串。**这一条不解决，上面四种方案全部落空**（因为连 Wi-Fi 之前必须先完成蓝牙握手）。所以下一步仍是拿到官方 iOS 包。

## 6. 顺带确认的好消息

川崎文档 §10 的报文格式、UUID、握手序列（128→1→2→11→12→14→18→17）对我们**完全适用**，不需要为杜卡迪重新摸一套。这意味着一旦蓝牙通道打通，后面的实现基本是"照文档填字段"的工作量。