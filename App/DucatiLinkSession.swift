//
//  DucatiLinkSession.swift
//  Build40 · 杜卡迪 mySPIN 直连（ExternalAccessory）会话层 · 主动握手 + Wi-Fi 唤醒
//
//  协议出处（互通参考，不复制对方代码/资源/密钥）：
//  - SpinBridge docs/PROTOCOL.md §10.1（公开反编译的蓝牙 JSON 行协议信封与时序）。
//  - 官方 Ducati Connect 2.26.0 APK 反编译枚举：AP 模式凭证字段 SSID / FREQUENCY_BAND / PASSWORD。
//  - 协议候选 com.bosch.myspin.ducati_launcherapp 来自 NConnect 二进制字符串 + 官方包名。
//
//  报文信封（一行一个 JSON，UTF-8，\n 结尾）：
//      {"id": "<uuid>", "type": "<name>", "payload": {…}}
//  响应复用请求 id；其它消息用新随机 id。
//
//  握手时序（手机主动发起；消息名取自 NConnect 二进制实证 + SpinBridge §10.1）：
//    1. phoneDetectRequest   {version:"3"}            -> iviDetectResponse（无 payload）
//    2. phoneInitRequest     {regionCode, version, phoneOS} -> iviInitResponse
//         {version, customerID, connectionType, authenticationType}
//    3. phoneWlanStateNotification {phoneWlanState:"READY"}
//       <- iviWlanStateResponse / iviWlanStateNotification {iviWlanState:"READY"}
//       车机也可能发 iviWlanStateRequest，手机回 phoneWlanStateResponse（同 id）。
//    4. phoneWlanAPConnectionRequest {}               -> iviWlanAPConnectionResponse
//         {SSID, FREQUENCY_BAND, PASSWORD}
//
//  实车待验收项（无证据前不得宣称唤醒成功）：
//  - 车机实际宣告的 EA 协议字符串、EASession 是否能打开（protocolStrings 快照待实车回传）。
//  - iviInitResponse 里 regionCode / phoneOS 字段取值；杜卡迪 AP 模式下是否真用 APConnectionRequest。
//  - 报文字段大小写与额外字段；解析全部按宽松方式处理。
//

import Foundation
import ExternalAccessory
import UIKit

/// 仪表 AP 凭证。密码只在内存里流转，不写日志、不落盘、不上传。
struct DucatiLinkCredential: Equatable {
    let ssid: String
    let frequencyBand: String
    let password: String

    /// 日志/界面用的脱敏摘要：只显示 SSID 与密码长度，不暴露密码。
    func maskedSummary() -> String {
        "SSID \(ssid) · 频段 \(frequencyBand.isEmpty ? "未知" : frequencyBand) · 密码 \(password.count) 位"
    }
}

/// 会话阶段，便于在界面与日志里区分卡在哪一步。
enum DucatiLinkPhase: String {
    case idle = "空闲"
    case accessoryNotFound = "未发现 EA 配件"
    case protocolMismatch = "协议字符串不匹配"
    case opening = "正在打开 EA 会话"
    case open = "EA 会话已打开"
    case awaitingDetect = "等待 iviDetectResponse"
    case awaitingInit = "等待 iviInitResponse"
    case awaitingWlanState = "等待 iviWlanStateResponse"
    case awaitingApCredential = "等待仪表 AP 凭证"
    case credentialReady = "已取得仪表 Wi-Fi 凭证"
    case failed = "会话失败"
    case closed = "会话已关闭"
}

/// 会话对外回调（统一在主线程调用）。
protocol DucatiLinkSessionDelegate: AnyObject {
    func linkSession(_ session: DucatiLinkSession, phaseChanged phase: DucatiLinkPhase)
    func linkSession(_ session: DucatiLinkSession, log line: String)
    func linkSession(_ session: DucatiLinkSession, didReceiveCredential credential: DucatiLinkCredential)
}

final class DucatiLinkSession: NSObject {

    /// EA 候选协议。杜卡迪专用 `ducati_launcherapp` 为优先候选；主协议/pairing 兜底。
    static let candidateProtocols: [String] = [
        "com.bosch.myspin.ducati_launcherapp",
        "com.bosch.myspin",
        "com.bosch.myspin.pairing",
    ]

    weak var delegate: DucatiLinkSessionDelegate?

    private(set) var phase: DucatiLinkPhase = .idle {
        didSet {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.delegate?.linkSession(self, phaseChanged: self.phase)
            }
        }
    }

    /// 最近一次匹配到的配件与协议。
    private(set) var matchedAccessory: EAAccessory?
    private(set) var matchedProtocol: String?

    private var session: EASession?
    private var rxBuffer = Data()
    private var openTimeoutWork: DispatchWorkItem?
    private var stageTimeoutWork: DispatchWorkItem?
    private var eaObservers: [NSObjectProtocol] = []

    /// 握手状态机：当前等待的入站消息与最近一次出站请求 id。
    private var stage: Stage = .idle
    private var pendingRequestId: String?
    private let stageTimeout: TimeInterval = 20

    private enum Stage: Equatable {
        case idle
        case awaitingDetect
        case awaitingInit
        case awaitingWlanState
        case awaitingApCredential
        case done
        case failed
    }

    // MARK: - 配件枚举

    /// 当前已连接 EA 配件快照（只读，不打开会话）。
    static func snapshotAccessories() -> [EAAccessory] {
        EAAccessoryManager.shared().connectedAccessories
    }

    /// 在配件协议列表里找第一个候选协议。返回 (配件, 协议)；找不到为 nil。
    static func matchAccessory(_ accessories: [EAAccessory]) -> (EAAccessory, String)? {
        for accessory in accessories {
            for protocolString in accessory.protocolStrings {
                if candidateProtocols.contains(protocolString) {
                    return (accessory, protocolString)
                }
            }
        }
        return nil
    }

    // MARK: - 生命周期

    /// 开始一次直连握手。配件为空时先从 EAAccessoryManager 快照里取。
    func start(accessory: EAAccessory? = nil) {
        stop()

        let accessories: [EAAccessory] = accessory.map { [$0] } ?? Self.snapshotAccessories()
        guard let match = Self.matchAccessory(accessories) else {
            phase = .accessoryNotFound
            delegate?.linkSession(self, log: "EA 快照：\(accessories.count) 个配件，未宣告 \(Self.candidateProtocols.joined(separator: " / "))。")
            logAccessoryList(accessories)
            return
        }

        matchedAccessory = match.0
        matchedProtocol = match.1
        delegate?.linkSession(self, log: "匹配配件：\(match.0.name) · 厂商 \(match.0.manufacturer) · 型号 \(match.0.modelNumber) · 协议 \(match.1)")

        installAccessoryObservers()

        let eaSession = EASession(accessory: match.0, forProtocol: match.1)
        guard let session = eaSession else {
            phase = .failed
            stage = .failed
            delegate?.linkSession(self, log: "EASession(accessory:forProtocol:) 返回 nil：系统拒绝为该协议打开会话。")
            return
        }

        self.session = session
        session.inputStream?.delegate = self
        session.outputStream?.delegate = self
        session.inputStream?.schedule(in: .main, forMode: .common)
        session.outputStream?.schedule(in: .main, forMode: .common)
        session.inputStream?.open()
        session.outputStream?.open()

        phase = .opening
        scheduleOpenTimeout()
        delegate?.linkSession(self, log: "已打开 EA 会话句柄，等待输入输出流就绪后发起握手。")
    }

    func stop() {
        openTimeoutWork?.cancel(); openTimeoutWork = nil
        stageTimeoutWork?.cancel(); stageTimeoutWork = nil
        rxBuffer.removeAll()
        eaObservers.forEach { NotificationCenter.default.removeObserver($0) }
        eaObservers.removeAll()
        session?.inputStream?.close()
        session?.outputStream?.close()
        session?.inputStream?.remove(from: .main, forMode: .common)
        session?.outputStream?.remove(from: .main, forMode: .common)
        session?.inputStream?.delegate = nil
        session?.outputStream?.delegate = nil
        session = nil
        matchedAccessory = nil
        matchedProtocol = nil
        stage = .idle
        pendingRequestId = nil
        if phase != .idle { phase = .closed }
    }

    // MARK: - 配件连接 / 断开通知

    /// 现代 SDK 的 EASession 没有 delegate 属性；会话生命周期由流代理
    /// （StreamDelegate）+ 配件连接/断开通知共同观察。
    private func installAccessoryObservers() {
        let center = NotificationCenter.default
        eaObservers.append(center.addObserver(forName: .EAAccessoryDidConnect, object: nil, queue: .main) { [weak self] note in
            guard let self else { return }
            let accessory = note.userInfo?[EAAccessoryKey] as? EAAccessory
            self.delegate?.linkSession(self, log: "EA 连接事件：" + (accessory?.name ?? "未知配件"))
        })
        eaObservers.append(center.addObserver(forName: .EAAccessoryDidDisconnect, object: nil, queue: .main) { [weak self] note in
            guard let self else { return }
            let accessory = note.userInfo?[EAAccessoryKey] as? EAAccessory
            let name = accessory?.name ?? "未知配件"
            self.delegate?.linkSession(self, log: "EA 断开事件：\(name)")
            if let matched = self.matchedAccessory, accessory?.connectionID == matched.connectionID {
                self.delegate?.linkSession(self, log: "当前会话配件已断开，关闭会话。")
                self.stop()
            }
        })
        EAAccessoryManager.shared().registerForLocalNotifications()
    }

    // MARK: - 超时

    private func scheduleOpenTimeout() {
        openTimeoutWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.session != nil, self.phase == .opening else { return }
            self.failStage("打开 EA 会话超时（8 秒）：流未进入已就绪状态。")
        }
        openTimeoutWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 8, execute: work)
    }

    private func scheduleStageTimeout(_ message: String) {
        stageTimeoutWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.stage != .done, self.stage != .failed, self.session != nil else { return }
            self.failStage(message)
        }
        stageTimeoutWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + stageTimeout, execute: work)
    }

    private func failStage(_ message: String) {
        stage = .failed
        phase = .failed
        stageTimeoutWork?.cancel()
        delegate?.linkSession(self, log: message)
    }

    // MARK: - 出站报文

    /// 发送一条 mySPIN 报文。responseTo 不为空时复用对端请求 id（应答语义）。
    private func sendMessage(type: String, payload: [String: Any], responseTo requestId: String? = nil) {
        guard let output = session?.outputStream, output.streamStatus == .open else {
            delegate?.linkSession(self, log: "输出流未就绪，无法发送 \(type)。")
            return
        }
        let id = requestId ?? UUID().uuidString
        pendingRequestId = id
        let envelope: [String: Any] = ["id": id, "type": type, "payload": payload]
        guard let data = try? JSONSerialization.data(withJSONObject: envelope, options: [.fragmentsAllowed]),
              var line = data as Data? else {
            delegate?.linkSession(self, log: "报文序列化失败：\(type)")
            return
        }
        line.append(UInt8(10))
        output.write([UInt8](line), maxLength: line.count)
        delegate?.linkSession(self, log: "发送 \(type)（id \(id.prefix(8))…）。")
    }

    /// 按状态机推进：流就绪后发起 detect。
    private func beginHandshake() {
        guard stage == .idle else { return }
        stage = .awaitingDetect
        scheduleStageTimeout("握手超时（20 秒）：未收到 iviDetectResponse。")
        sendMessage(type: "phoneDetectRequest", payload: ["version": "3"])
    }

    // MARK: - 收包

    private func readAvailable(_ stream: InputStream) {
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let read = stream.read(&buffer, maxLength: buffer.count)
            if read <= 0 { break }
            rxBuffer.append(Data(buffer.prefix(read)))
        }
        drainLines()
    }

    /// 按换行拆 JSON 行；非 JSON 内容按原始报文记录。
    private func drainLines() {
        while let newline = rxBuffer.firstIndex(of: UInt8(10)) {
            let line = Data(rxBuffer.prefix(newline))
            rxBuffer.removeSubrange(0...newline)
            handleLine(line)
        }
        // 兜底：超过 64 KiB 仍未遇到换行，按原始二进制记录并清空，避免内存堆积。
        if rxBuffer.count > 64 * 1024 {
            delegate?.linkSession(self, log: "收到 \(rxBuffer.count) 字节无换行原始数据（已截断记录）。")
            rxBuffer.removeAll()
        }
    }

    private func handleLine(_ line: Data) {
        guard !line.isEmpty else { return }
        let trimmed = line.filter { $0 != UInt8(13) }
        let text = String(data: trimmed, encoding: .utf8) ?? trimmed.map { String(format: "%02x", $0) }.joined(separator: " ")

        if let json = Self.parseJSONObject(trimmed) {
            handleJSONObject(json, raw: text)
        } else {
            delegate?.linkSession(self, log: "EA 原始报文：\(Self.preview(text, limit: 320))")
        }
    }

    private static func parseJSONObject(_ data: Data) -> [String: Any]? {
        guard let object = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]),
              let dict = object as? [String: Any] else { return nil }
        return dict
    }

    private func handleJSONObject(_ json: [String: Any], raw: String) {
        let typeHint = Self.messageTypeHint(in: json)
        let payload = Self.payloadDictionary(in: json)
        let requestId = Self.stringValue(json["id"])
        let masked = Self.maskPasswordFields(in: json)
        delegate?.linkSession(self, log: "EA JSON 报文\(typeHint.isEmpty ? "" : "（\(typeHint)）")：\(Self.preview(masked, limit: 320))")

        switch typeHint {
        case "iviDetectResponse":
            handleDetectResponse()
        case "iviInitResponse":
            handleInitResponse(payload)
        case "iviWlanStateResponse", "iviWlanStateNotification":
            handleWlanStateResponse(payload)
        case "iviWlanStateRequest":
            handleWlanStateRequest(payload, requestId: requestId)
        case "iviWlanAPConnectionResponse":
            handleApCredential(payload)
        case "phoneErrorNotification", "iviErrorNotification":
            handleErrorNotification(payload)
        default:
            // 未知类型按协议要求回 unknownType 通知；不猜测报文含义。
            if !typeHint.isEmpty {
                sendMessage(type: "phoneUnknownTypeNotification", payload: ["unknownType": typeHint])
            }
        }
    }

    // MARK: - 握手状态机

    private func handleDetectResponse() {
        guard stage == .awaitingDetect else { return }
        stage = .awaitingInit
        phase = .awaitingInit
        scheduleStageTimeout("握手超时（20 秒）：未收到 iviInitResponse。")
        // regionCode / phoneOS 为示例取值，字段取值待实车复核（见文件头待验收项）。
        sendMessage(type: "phoneInitRequest", payload: [
            "regionCode": "DE",
            "version": 3,
            "phoneOS": "iOS",
        ])
    }

    private func handleInitResponse(_ payload: [String: Any]) {
        guard stage == .awaitingInit else { return }
        let version = Self.stringValue(payload["version"])
        let customerID = Self.stringValue(payload["customerID"])
        let connectionType = Self.stringValue(payload["connectionType"])
        let authenticationType = Self.stringValue(payload["authenticationType"])
        delegate?.linkSession(self, log: "iviInitResponse：version \(version) · customerID \(customerID) · 连接类型 \(connectionType) · 鉴权 \(authenticationType)（取值待实车复核）。")

        stage = .awaitingWlanState
        phase = .awaitingWlanState
        scheduleStageTimeout("握手超时（20 秒）：未收到 iviWlanStateResponse / iviWlanStateNotification。")
        // NConnect 实证：出站 WLAN 只发状态通知，不主动发 StateRequest；
        // 车机可随时发 iviWlanStateRequest，手机回 phoneWlanStateResponse。
        sendMessage(type: "phoneWlanStateNotification", payload: ["phoneWlanState": "READY"])
    }

    private func handleWlanStateResponse(_ payload: [String: Any]) {
        guard stage == .awaitingWlanState else { return }
        let state = Self.stringValue(payload["iviWlanState"]).isEmpty
            ? Self.stringValue(payload["wlanState"])
            : Self.stringValue(payload["iviWlanState"])
        delegate?.linkSession(self, log: "WLAN 状态：\(state.isEmpty ? "未知" : state)。")

        stage = .awaitingApCredential
        phase = .awaitingApCredential
        scheduleStageTimeout("唤醒超时（20 秒）：未收到带 SSID/PASSWORD 的 AP 响应。")
        // 杜卡迪走 AP+动态密码：手机发空的 AP 连接请求，车机下发热点凭证。
        sendMessage(type: "phoneWlanAPConnectionRequest", payload: [:])
    }

    /// 车机询问手机 WLAN 状态（iviWlanStateRequest），按同 id 回 phoneWlanStateResponse。
    private func handleWlanStateRequest(_ payload: [String: Any], requestId: String) {
        _ = payload
        sendMessage(type: "phoneWlanStateResponse", payload: ["phoneWlanState": "READY"], responseTo: requestId)
    }

    private func handleApCredential(_ payload: [String: Any]) {
        guard stage == .awaitingApCredential else { return }
        guard let credential = Self.extractCredential(from: payload) else {
            failStage("AP 响应缺少 SSID 或 PASSWORD 字段，无法取得仪表 Wi-Fi 凭证。")
            return
        }
        stage = .done
        phase = .credentialReady
        stageTimeoutWork?.cancel()
        delegate?.linkSession(self, log: "已解析仪表 AP 凭证：\(credential.maskedSummary())")
        delegate?.linkSession(self, didReceiveCredential: credential)
    }

    private func handleErrorNotification(_ payload: [String: Any]) {
        let phoneError = Self.stringValue(payload["phoneError"])
        let iviError = Self.stringValue(payload["iviError"])
        let error = phoneError.isEmpty ? iviError : phoneError
        delegate?.linkSession(self, log: "车机错误通知：\(error.isEmpty ? "未知错误" : error)。")
    }

    // MARK: - 凭证与报文解析（宽松、防御式）

    /// 从 AP 响应 payload 取 SSID / FREQUENCY_BAND / PASSWORD；保留递归兜底。
    static func extractCredential(from json: [String: Any]) -> DucatiLinkCredential? {
        var ssid: String?
        var band: String = ""
        var password: String?

        func walk(_ node: Any) {
            if let dict = node as? [String: Any] {
                for (key, value) in dict {
                    let lower = key.lowercased()
                    let text = stringValue(value)
                    if lower == "ssid" || lower == "device_name" {
                        if ssid == nil { ssid = text }
                    } else if lower == "frequency_band" || lower == "freq_band" {
                        band = text
                    } else if lower == "password" || lower == "pin" || lower == "wpa_passphrase" {
                        if password == nil { password = text }
                    } else {
                        walk(value)
                    }
                }
            } else if let array = node as? [Any] {
                array.forEach(walk)
            }
        }
        walk(json)

        guard let ssid = ssid?.trimmingCharacters(in: .whitespacesAndNewlines), !ssid.isEmpty,
              let password = password else { return nil }
        return DucatiLinkCredential(ssid: ssid, frequencyBand: band, password: password)
    }

    private static func payloadDictionary(in json: [String: Any]) -> [String: Any] {
        if let payload = json["payload"] as? [String: Any] { return payload }
        // 宽松兜底：payload 缺失时把整包当 payload。
        return json
    }

    private static func messageTypeHint(in json: [String: Any]) -> String {
        for key in ["type", "message", "action", "method", "command", "name", "request"] {
            if let value = json[key] {
                let text = stringValue(value)
                if !text.isEmpty { return text }
            }
        }
        return ""
    }

    private static func stringValue(_ value: Any?) -> String {
        guard let value else { return "" }
        if let string = value as? String { return string }
        if let number = value as? NSNumber { return number.stringValue }
        return ""
    }

    /// 日志脱敏：把 PASSWORD / PIN 等字段值替换为长度，不输出明文。
    private static func maskPasswordFields(in json: [String: Any]) -> String {
        var sanitized = json
        for (key, value) in json {
            let lower = key.lowercased()
            if lower == "password" || lower == "pin" || lower.contains("passphrase") {
                sanitized[key] = "<密码 \(stringValue(value).count) 位>"
            }
        }
        guard let data = try? JSONSerialization.data(withJSONObject: sanitized, options: [.sortedKeys, .fragmentsAllowed]),
              let text = String(data: data, encoding: .utf8) else { return "（JSON 序列化失败）" }
        return text
    }

    private static func preview(_ text: String, limit: Int) -> String {
        text.count <= limit ? text : String(text.prefix(limit)) + " …（共 \(text.count) 字符）"
    }

    private func logAccessoryList(_ accessories: [EAAccessory]) {
        for item in accessories {
            delegate?.linkSession(self, log: "  · \(item.name) / \(item.manufacturer) / \(item.modelNumber) / 协议 [\(item.protocolStrings.joined(separator: ", "))]")
        }
    }
}

// MARK: - StreamDelegate

extension DucatiLinkSession: StreamDelegate {

    func stream(_ aStream: Stream, handle eventCode: Stream.Event) {
        switch eventCode {
        case .openCompleted:
            if phase == .opening {
                phase = .open
                openTimeoutWork?.cancel()
                delegate?.linkSession(self, log: "输入输出流就绪，开始 mySPIN 握手。")
                beginHandshake()
            }
        case .hasBytesAvailable:
            if let input = aStream as? InputStream {
                readAvailable(input)
            }
        case .errorOccurred:
            let error = (aStream.streamError as NSError?)
            failStage("流错误：\(error?.localizedDescription ?? "未知")")
        case .endEncountered:
            delegate?.linkSession(self, log: "流到达末尾（对端关闭）。")
            if phase != .failed { phase = .closed }
        default:
            break
        }
    }
}
