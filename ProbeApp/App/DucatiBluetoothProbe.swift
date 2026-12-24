//
//  DucatiBluetoothProbe.swift
//  Phase 1 诊断模块（仅检测，不发送任何业务报文）
//
//  设计边界（见 DUCATI-PROBE-PHASE1-TASK.md）：
//  - 只使用公开 API：CoreBluetooth + ExternalAccessory
//  - 前台扫描，withServices: nil，不硬编码杜卡迪服务 UUID
//  - 连接后只做 GATT 只读枚举，不写特征、不订阅通知
//  - 不打开 EASession（协议名未取得前一律不试）
//  - 不发送任何 Wi-Fi 唤醒或蓝牙业务报文
//

import Foundation
import UIKit
import CoreBluetooth
import ExternalAccessory

final class DucatiBluetoothProbe: NSObject {

    // MARK: - 状态模型

    enum Phase: String {
        case unknown = "未知"
        case resetting = "蓝牙重置中"
        case unsupported = "本机不支持 BLE"
        case unauthorized = "未授权蓝牙"
        case poweredOff = "蓝牙已关闭"
        case poweredOn = "蓝牙就绪"
    }

    struct Device: Hashable {
        let identifier: UUID
        var localName: String?
        var rssi: Int
        var serviceUUIDs: [String]
        var manufacturerData: String?
        var txPower: String?
        var connectable: String?
        var firstSeen: Date
        var lastSeen: Date
        var advertisementCount: Int
        var connectionState: String = "未连接"
        var gattLines: [String] = []
    }

    struct AccessoryInfo {
        var name: String
        var manufacturer: String
        var model: String
        var connectionID: Int
        var isConnected: Bool
        var protocolStrings: [String]
    }

    // MARK: - 对外状态

    private(set) var phase: Phase = .unknown
    private(set) var isScanning = false
    private(set) var devices: [Device] = []
    private(set) var accessories: [AccessoryInfo] = []
    private(set) var logLines: [String] = []
    private(set) var lastError: String?

    /// 状态变化回调（在主线程调用）
    var onChange: (() -> Void)?
    /// 每一次追加日志的回调
    var onLog: ((String) -> Void)?

    var statusText: String {
        var text = "蓝牙状态：" + phase.rawValue
        if isScanning { text += " · 扫描中" }
        if let lastError = lastError { text += " · 上次错误：" + lastError }
        return text
    }

    // MARK: - 内部对象

    private var central: CBCentralManager?
    private var pendingConnect: UUID?
    private let scanLimit: TimeInterval = 30
    private var scanTimer: Timer?
    private var startedAt: Date?
    private var eaObservers: [NSObjectProtocol] = []
    private var logCap = 4000

    // MARK: - 生命周期

    func start() {
        guard central == nil else { return }
        recordSystemHeader()
        central = CBCentralManager(delegate: self, queue: .main, options: [
            CBCentralManagerOptionShowPowerAlertKey: false
        ])
        installAccessoryObservers()
        refreshAccessories()
        notify()
    }

    deinit {
        teardownTimers()
        eaObservers.forEach { NotificationCenter.default.removeObserver($0) }
        eaObservers.removeAll()
        EAAccessoryManager.shared().unregisterForLocalNotifications()
    }

    // MARK: - 扫描

    func startScan() {
        guard let central = central else { return }
        guard central.state == .poweredOn else {
            lastError = "蓝牙未就绪，无法扫描"
            log("扫描取消：central.state=\(describe(central.state))")
            notify()
            return
        }
        lastError = nil
        isScanning = true
        startedAt = Date()
        log("开始扫描（前台，withServices: nil，上限 \(Int(scanLimit)) 秒）")
        central.scanForPeripherals(withServices: nil, options: [
            CBCentralManagerScanOptionAllowDuplicatesKey: true
        ])
        teardownTimers()
        scanTimer = Timer.scheduledTimer(withTimeInterval: scanLimit, repeats: false) { [weak self] _ in
            self?.log("扫描到时限，自动停止")
            self?.stopScan()
        }
        notify()
    }

    func stopScan() {
        guard isScanning else { return }
        isScanning = false
        teardownTimers()
        central?.stopScan()
        let seconds = startedAt.map { Int(Date().timeIntervalSince($0)) } ?? 0
        log("停止扫描（持续 \(seconds) 秒，累计发现 \(devices.count) 台）")
        notify()
    }

    // MARK: - 连接

    func connect(_ identifier: UUID) {
        guard let central = central, central.state == .poweredOn else {
            lastError = "蓝牙未就绪，无法连接"
            notify()
            return
        }
        guard let device = devices.first(where: { $0.identifier == identifier }) else { return }
        guard let peripheral = knownPeripheral(identifier) else {
            lastError = "该设备已不在本次会话的发现列表里，请重新扫描"
            log("连接失败：找不到 peripheral 对象 \(identifier.uuidString)")
            notify()
            return
        }
        stopScanIfNeeded()
        pendingConnect = identifier
        updateDevice(identifier) { $0.connectionState = "连接中" }
        log("发起连接：\(device.localName ?? "未命名") \(identifier.uuidString)")
        central.connect(peripheral, options: nil)
        notify()
    }

    func disconnect(_ identifier: UUID) {
        guard let peripheral = knownPeripheral(identifier) else { return }
        log("主动断开：\(identifier.uuidString)")
        central?.cancelPeripheralConnection(peripheral)
        updateDevice(identifier) { $0.connectionState = "断开中" }
        notify()
    }

    private var peripherals: [UUID: CBPeripheral] = [:]

    private func knownPeripheral(_ identifier: UUID) -> CBPeripheral? {
        peripherals[identifier]
    }

    private func stopScanIfNeeded() {
        if isScanning { stopScan() }
    }

    // MARK: - ExternalAccessory

    private func installAccessoryObservers() {
        let center = NotificationCenter.default
        eaObservers.append(center.addObserver(forName: .EAAccessoryDidConnect, object: nil, queue: .main) { [weak self] note in
            let accessory = note.userInfo?[EAAccessoryKey] as? EAAccessory
            self?.log("EA 连接事件：" + (accessory?.name ?? "未知配件"))
            self?.refreshAccessories()
        })
        eaObservers.append(center.addObserver(forName: .EAAccessoryDidDisconnect, object: nil, queue: .main) { [weak self] note in
            let accessory = note.userInfo?[EAAccessoryKey] as? EAAccessory
            self?.log("EA 断开事件：" + (accessory?.name ?? "未知配件"))
            self?.refreshAccessories()
        })
        EAAccessoryManager.shared().registerForLocalNotifications()
    }

    func refreshAccessories() {
        let list = EAAccessoryManager.shared().connectedAccessories
        accessories = list.map { item in
            AccessoryInfo(name: item.name,
                          manufacturer: item.manufacturer,
                          model: item.modelNumber,
                          connectionID: item.connectionID,
                          isConnected: item.isConnected,
                          protocolStrings: item.protocolStrings)
        }
        log("ExternalAccessory 快照：可见配件 \(accessories.count) 个")
        for item in accessories {
            log("  · \(item.name) / 厂商 \(item.manufacturer) / 型号 \(item.model) / ID \(item.connectionID) / 已连接 \(item.isConnected) / 协议 [\(item.protocolStrings.joined(separator: ", "))]")
        }
        if accessories.isEmpty {
            log("  · 没有可见 MFi 配件。ExternalAccessory 只对已认证配件开放，不能当作通用 RFCOMM 通道。")
        }
        notify()
    }

    // MARK: - 日志

    func clearLog() {
        logLines.removeAll()
        notify()
    }

    func exportLog() -> String {
        var out = logLines.joined(separator: "\n")
        out += "\n\n# 说明：本日志已脱敏，仅含设备标识符，不含配对口令、Wi-Fi 密码或 MFi 身份材料。"
        out += "\n# 第一阶段只做检测与连接，未向车机发送任何报文。"
        return out
    }

    private func recordSystemHeader() {
        let info = Bundle.main.infoDictionary ?? [:]
        let version = info["CFBundleShortVersionString"] as? String ?? "?"
        let build = info["CFBundleVersion"] as? String ?? "?"
        log("Ducati 蓝牙诊断 · 第一阶段")
        log("App \(version) (\(build)) · iOS \(UIDevice.current.systemVersion) · 机型 \(deviceModel())")
        log("权限：蓝牙=\(bluetoothAuthText()) · 说明文案=\(info["NSBluetoothAlwaysUsageDescription"] != nil ? "存在" : "缺失")")
        log("边界：只检测、只连接、只读枚举；不发送 Wi-Fi 唤醒，不打开 EASession。")
    }

    private func deviceModel() -> String {
        var system = utsname()
        uname(&system)
        let machine = withUnsafeBytes(of: &system.machine) { raw -> String in
            let bytes = raw.prefix(while: { $0 != 0 })
            return String(decoding: bytes, as: UTF8.self)
        }
        return machine
    }

    private func bluetoothAuthText() -> String {
        guard #available(iOS 13.0, *) else { return "未知" }
        switch CBManager.authorization {
        case .allowedAlways: return "允许"
        case .denied: return "已拒绝"
        case .restricted: return "受限"
        case .notDetermined: return "未询问"
        @unknown default: return "未知"
        }
    }

    private func teardownTimers() {
        scanTimer?.invalidate()
        scanTimer = nil
    }

    private func log(_ text: String) {
        let stamp = Self.formatter.string(from: Date())
        let line = "[\(stamp)] \(text)"
        logLines.append(line)
        if logLines.count > logCap { logLines.removeFirst(logLines.count - logCap) }
        onLog?(line)
    }

    private var notifyPending = false

    /// 扫描期 AllowDuplicates 会把广播速率（每秒数十包）直接放大成每秒数十次 UI 刷新。
    /// 这里把同一轮事件循环内的多次状态变化合并成一次回调，降低主线程与表格重载压力。
    private func notify() {
        guard !notifyPending else { return }
        notifyPending = true
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.notifyPending = false
            self.onChange?()
        }
    }

    private func updateDevice(_ identifier: UUID, _ mutate: (inout Device) -> Void) {
        guard let index = devices.firstIndex(where: { $0.identifier == identifier }) else { return }
        mutate(&devices[index])
    }

    private func describe(_ state: CBManagerState) -> String {
        switch state {
        case .unknown: return "unknown"
        case .resetting: return "resetting"
        case .unsupported: return "unsupported"
        case .unauthorized: return "unauthorized"
        case .poweredOff: return "poweredOff"
        case .poweredOn: return "poweredOn"
        @unknown default: return "unknown-default"
        }
    }

    private func describe(_ state: CBPeripheralState) -> String {
        switch state {
        case .disconnected: return "已断开"
        case .connecting: return "连接中"
        case .connected: return "已连接"
        case .disconnecting: return "断开中"
        @unknown default: return "未知"
        }
    }

    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()
}

// MARK: - CBCentralManagerDelegate

extension DucatiBluetoothProbe: CBCentralManagerDelegate {

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn: phase = .poweredOn
        case .poweredOff: phase = .poweredOff
        case .unauthorized: phase = .unauthorized
        case .unsupported: phase = .unsupported
        case .resetting: phase = .resetting
        case .unknown: phase = .unknown
        @unknown default: phase = .unknown
        }
        log("central 状态变化：\(describe(central.state)) · 授权 \(bluetoothAuthText())")
        if central.state != .poweredOn, isScanning {
            isScanning = false
            teardownTimers()
            log("蓝牙状态不满足扫描条件，已停止扫描")
        }
        notify()
    }

    func centralManager(_ central: CBCentralManager,
                        didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any],
                        rssi RSSI: NSNumber) {
        peripherals[peripheral.identifier] = peripheral

        let name = advertisementData[CBAdvertisementDataLocalNameKey] as? String
        let services = (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID])?.map { $0.uuidString } ?? []
        let manufacturer = (advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data).map { data in
            data.map { String(format: "%02X", $0) }.joined()
        }
        let txPower = (advertisementData[CBAdvertisementDataTxPowerLevelKey] as? NSNumber).map { "\($0.intValue) dBm" }
        let connectable = (advertisementData[CBAdvertisementDataIsConnectable] as? NSNumber).map { $0.boolValue ? "可连接" : "不可连接" }
        let now = Date()

        if let index = devices.firstIndex(where: { $0.identifier == peripheral.identifier }) {
            devices[index].localName = name ?? devices[index].localName
            devices[index].rssi = RSSI.intValue
            // 广播包是轮转的：主包带名称与厂商数据、后续包可能只带服务 UUID。
            // 缺失字段保持上一次的值，避免被 nil 覆盖掉已采集到的信息。
            if !services.isEmpty { devices[index].serviceUUIDs = services }
            if let manufacturer = manufacturer { devices[index].manufacturerData = manufacturer }
            if let txPower = txPower { devices[index].txPower = txPower }
            if let connectable = connectable { devices[index].connectable = connectable }
            devices[index].lastSeen = now
            devices[index].advertisementCount += 1
        } else {
            var device = Device(identifier: peripheral.identifier,
                                localName: name,
                                rssi: RSSI.intValue,
                                serviceUUIDs: services,
                                manufacturerData: manufacturer,
                                txPower: txPower,
                                connectable: connectable,
                                firstSeen: now,
                                lastSeen: now,
                                advertisementCount: 1)
            device.connectionState = describe(peripheral.state)
            devices.append(device)
            log("发现设备：\(name ?? "未命名") · \(peripheral.identifier.uuidString) · RSSI \(RSSI.intValue) dBm · 服务 \(services.isEmpty ? "无" : services.joined(separator: ", "))")
        }
        notify()
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        pendingConnect = nil
        updateDevice(peripheral.identifier) { $0.connectionState = "已连接" }
        log("连接成功：\(peripheral.name ?? "未命名") \(peripheral.identifier.uuidString)")
        log("连接态说明：这只证明 BLE GATT 链路建立，不代表能打开 mySPIN 数据通道。")
        peripheral.delegate = self
        peripheral.discoverServices(nil)
        notify()
    }

    func centralManager(_ central: CBCentralManager,
                        didFailToConnect peripheral: CBPeripheral,
                        error: Error?) {
        pendingConnect = nil
        let reason = error?.localizedDescription ?? "无错误信息"
        lastError = "连接失败：" + reason
        updateDevice(peripheral.identifier) { $0.connectionState = "连接失败" }
        log("连接失败：\(peripheral.identifier.uuidString) · \(reason)")
        notify()
    }

    func centralManager(_ central: CBCentralManager,
                        didDisconnectPeripheral peripheral: CBPeripheral,
                        error: Error?) {
        let reason = error?.localizedDescription ?? "无错误信息"
        updateDevice(peripheral.identifier) { $0.connectionState = "已断开" }
        log("已断开：\(peripheral.identifier.uuidString) · \(reason)")
        notify()
    }
}

// MARK: - CBPeripheralDelegate（只读枚举）

extension DucatiBluetoothProbe: CBPeripheralDelegate {

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        if let error = error {
            log("GATT 服务发现失败：\(error.localizedDescription)")
            updateDevice(peripheral.identifier) { $0.gattLines.append("服务发现失败：\(error.localizedDescription)") }
            notify()
            return
        }
        let services = peripheral.services ?? []
        log("GATT 服务发现：\(services.count) 个")
        updateDevice(peripheral.identifier) { device in
            device.gattLines.append("服务 \(services.count) 个")
        }
        if services.isEmpty {
            log("该设备未暴露任何 GATT 服务（可能只支持经典蓝牙）")
            notify()
            return
        }
        for service in services {
            log("  服务 \(service.uuid.uuidString)")
            updateDevice(peripheral.identifier) { $0.gattLines.append("服务 " + service.uuid.uuidString) }
            peripheral.discoverCharacteristics(nil, for: service)
        }
        notify()
    }

    func peripheral(_ peripheral: CBPeripheral,
                    didDiscoverCharacteristicsFor service: CBService,
                    error: Error?) {
        if let error = error {
            log("特征发现失败 \(service.uuid.uuidString)：\(error.localizedDescription)")
            notify()
            return
        }
        let characteristics = service.characteristics ?? []
        log("  服务 \(service.uuid.uuidString) 特征 \(characteristics.count) 个")
        for item in characteristics {
            let props = describeProperties(item.properties)
            log("    特征 \(item.uuid.uuidString) · 属性 \(props)")
            updateDevice(peripheral.identifier) {
                $0.gattLines.append("特征 " + item.uuid.uuidString + " · " + props)
            }
        }
        log("  第一阶段不读取特征值、不写特征、不订阅通知。")
        notify()
    }

    private func describeProperties(_ properties: CBCharacteristicProperties) -> String {
        var parts: [String] = []
        let map: [(CBCharacteristicProperties, String)] = [
            (.read, "read"), (.write, "write"), (.writeWithoutResponse, "writeNoResp"),
            (.notify, "notify"), (.indicate, "indicate"),
            (.broadcast, "broadcast"), (.authenticatedSignedWrites, "signedWrite"),
            (.extendedProperties, "extended")
        ]
        for (flag, name) in map where properties.contains(flag) { parts.append(name) }
        return parts.isEmpty ? "无属性位" : parts.joined(separator: "/")
    }
}
