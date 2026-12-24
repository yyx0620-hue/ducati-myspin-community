//
//  DucatiMySpinOutput.swift
//  TDSCarKit
//
//  Ducati mySPIN 2.0 (Bosch) 输出引擎：把 CarPlay 的 H.264 画面转成 JPEG，
//  按车机 type 25 请求回 type 26 帧，投到 MTS V4 S 的 6.5 寸 TFT（848×304）。
//
//  协议来自 carplay-bridge 的 MySpinSession/MySpinWire（已对实车抓包校验）：
//    - 手机是 TCP 客户端，连车机 hostname:7195（UDP 8158 广播发现）
//    - 握手：车机 type1 → 手机 type2 → 车机 type11 ClientInit →
//            手机 type12/14("iOS")/18 → 车机 type17 ClientInitDone
//    - 之后车机按需发 type25 FramebufferUpdateRequest，手机回 type26（一条全屏矩形 JPEG）
//    - type128/129 Ping 保活（0.5 s 一次）
//

import CoreGraphics
import CoreVideo
import Foundation
import Network

// MARK: - Wire types

enum DucatiMySpinType: UInt8 {
    case clientProtocolVersion = 1
    case serverProtocolAck = 2
    case clientInit = 11
    case serverInitAck = 12
    case serverInit = 14
    case clientInitDone = 17
    case serverInitDone = 18
    case overrideCompression = 23
    case overrideCompressionAck = 24
    case framebufferUpdateRequest = 25
    case framebufferUpdate = 26
    case softkeyEvent = 31
    case touchEvent = 33
    case clientState = 35
    case serverState = 36
    case positionInformation = 37
    case vehicleData = 55
    case clientCustomData = 67
    case serverCustomData = 68
    case clientSettings = 69
    case setMaxFrameSize = 169
    case ping = 128
    case pingAck = 129
    case oemData = 161
    case request = 162
}

private struct DucatiWireReader {
    private let bytes: [UInt8]
    private var pos = 0

    init(_ data: Data) { bytes = [UInt8](data) }

    private mutating func need(_ n: Int) throws {
        if pos + n > bytes.count { throw DucatiMySpinError.shortPayload }
    }

    mutating func u8() throws -> UInt8 {
        try need(1); defer { pos += 1 }; return bytes[pos]
    }

    mutating func u16() throws -> UInt16 {
        try need(2); defer { pos += 2 }
        return UInt16(bytes[pos]) | (UInt16(bytes[pos + 1]) << 8)
    }

    mutating func u32() throws -> UInt32 {
        try need(4); defer { pos += 4 }
        var value: UInt32 = 0
        for i in 0..<4 { value |= UInt32(bytes[pos + i]) << UInt32(8 * i) }
        return value
    }

    mutating func u64() throws -> UInt64 {
        try need(8); defer { pos += 8 }
        var value: UInt64 = 0
        for i in 0..<8 { value |= UInt64(bytes[pos + i]) << UInt64(8 * i) }
        return value
    }

    mutating func data(_ n: Int) throws -> Data {
        try need(n); defer { pos += n }
        return Data(bytes[pos..<(pos + n)])
    }

    mutating func string() throws -> String {
        _ = try u8()                       // 1 = UTF-8, 2 = ISO-8859-1
        let n = Int(try u16())
        let raw = try data(n)
        return String(data: raw, encoding: .utf8) ?? String(raw.map { Character(UnicodeScalar($0)) })
    }
}

private struct DucatiWireWriter {
    private(set) var payload = Data()

    mutating func u8(_ value: UInt8) { payload.append(value) }
    mutating func u16(_ value: UInt16) { appendLE(UInt64(value), 2) }
    mutating func u32(_ value: UInt32) { appendLE(UInt64(value), 4) }
    mutating func u64(_ value: UInt64) { appendLE(value, 8) }
    mutating func bytes(_ data: Data) { payload.append(data) }

    mutating func string(_ text: String) {
        let data = Data(text.utf8)
        u8(1)
        u16(UInt16(min(data.count, 0xFFFF)))
        bytes(data)
    }

    private mutating func appendLE(_ value: UInt64, _ count: Int) {
        for i in 0..<count { payload.append(UInt8((value >> UInt64(8 * i)) & 0xFF)) }
    }

    func frame(type: DucatiMySpinType) -> Data {
        var out = Data(capacity: payload.count + 9)
        out.append(type.rawValue)
        out.append(contentsOf: [0, 0, 0, 0])
        var length = UInt32(payload.count)
        for _ in 0..<4 { out.append(UInt8(length & 0xFF)); length >>= 8 }
        out.append(payload)
        return out
    }
}

// MARK: - 车机自述（type 11 ClientInit）

private struct DucatiClientInit {
    var name = ""
    var width: UInt16 = 0
    var height: UInt16 = 0
    var physicalWidthMM: UInt16 = 0
    var physicalHeightMM: UInt16 = 0
    var capabilities: UInt32 = 0
    var pixelFormat: UInt8 = 0
    var pixelEndianness: UInt8 = 0
    var compressionOverride: UInt32 = 0
    var frameExtra: UInt8 = 0
    var compressionSupported: UInt32 = 0
    var customData: [UInt16] = []
    var keyCodes: [UInt8] = []

    static func parse(_ data: Data) throws -> DucatiClientInit {
        var reader = DucatiWireReader(data)
        var init0 = DucatiClientInit()
        init0.name = try reader.string()
        init0.width = try reader.u16()
        init0.height = try reader.u16()
        init0.physicalWidthMM = try reader.u16()
        init0.physicalHeightMM = try reader.u16()
        init0.capabilities = try reader.u32()
        init0.pixelFormat = try reader.u8()
        init0.pixelEndianness = try reader.u8()
        init0.compressionOverride = try reader.u32()
        init0.frameExtra = try reader.u8()
        init0.compressionSupported = try reader.u32()
        let customCount = Int(try reader.u8())
        for _ in 0..<max(0, customCount) { init0.customData.append(try reader.u16()) }
        let keyCount = Int(try reader.u8())
        for _ in 0..<max(0, keyCount) { init0.keyCodes.append(try reader.u8()) }
        return init0
    }

    var supportsJPEG: Bool { (compressionSupported & 1) != 0 }
}

// MARK: - 手机 → 车机报文

private enum DucatiMySpinBuild {
    static func serverProtocolAck() -> Data {
        var writer = DucatiWireWriter(); writer.u8(1); return writer.frame(type: .serverProtocolAck)
    }

    static func serverInitAck() -> Data {
        var writer = DucatiWireWriter(); writer.u8(1); return writer.frame(type: .serverInitAck)
    }

    static func serverInit(os: String = "iOS") -> Data {
        var writer = DucatiWireWriter()
        writer.u8(1)              // soft-key count
        writer.u8(1)              // key
        writer.u32(14)            // server type
        writer.string(os)
        writer.u8(1); writer.u16(0)
        return writer.frame(type: .serverInit)
    }

    static func serverInitDone() -> Data {
        var writer = DucatiWireWriter(); writer.u8(1); return writer.frame(type: .serverInitDone)
    }

    static func overrideCompressionAck() -> Data {
        var writer = DucatiWireWriter(); writer.u8(1); return writer.frame(type: .overrideCompressionAck)
    }

    static func ping(_ counter: UInt32, ack: Bool = false) -> Data {
        var writer = DucatiWireWriter(); writer.u32(counter)
        return writer.frame(type: ack ? .pingAck : .ping)
    }

    static func clock(subtype: UInt16, seconds: UInt64) -> Data {
        var writer = DucatiWireWriter()
        writer.u8(2); writer.u16(subtype); writer.u16(8); writer.u64(seconds)
        return writer.frame(type: .serverCustomData)
    }

    static func framebufferUpdate(screen: UInt32, width: UInt16, height: UInt16,
                                  dash: DucatiClientInit, jpeg: Data) -> Data {
        var writer = DucatiWireWriter()
        writer.u32(screen)
        writer.u8(1)                    // 一个矩形
        writer.u16(0); writer.u16(0)
        writer.u16(width); writer.u16(height)
        writer.u8(dash.pixelFormat); writer.u8(dash.pixelEndianness)
        writer.u32(1)                   // compression = JPEG
        writer.u8(dash.frameExtra)
        writer.u8(100); writer.u8(100)  // x/y scale
        writer.u32(UInt32(jpeg.count))
        writer.bytes(jpeg)
        return writer.frame(type: .framebufferUpdate)
    }
}

// MARK: - 车机发现（UDP 8158 广播）

struct DucatiDashAnnouncement {
    let hostname: String
    let port: Int
    let model: String

    static func parse(_ data: Data) -> DucatiDashAnnouncement? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let identification = json["identification"] as? [String: Any],
              let maker = (identification["manufacturer"] as? String)?.lowercased(),
              maker == "ducati" || maker == "kawasaki" || maker == "bsot",
              let hostname = json["hostname"] as? String, !hostname.isEmpty,
              let port = (json["port"] as? NSNumber)?.intValue, port > 0, port <= 65535 else { return nil }
        let model = (identification["model"] as? String) ?? ""
        return DucatiDashAnnouncement(hostname: hostname, port: port, model: model)
    }
}

// MARK: - 输出引擎

/// 车把摇杆语义键。键值来自 ClientInit 的 `keyCodes=[12,14,30,31,32,33]`，
/// 其中 30/31/32/33/12 已由实车日志与操作顺序对齐验证；14 从未出现，不猜测语义。
enum DucatiHandlebarKey: UInt8 {
    case enter = 12
    case up = 30
    case down = 31
    case left = 32
    case right = 33

    var title: String {
        switch self {
        case .enter: return "确认"
        case .up: return "上"
        case .down: return "下"
        case .left: return "左"
        case .right: return "右"
        }
    }
}

final class DucatiMySpinOutput {
    private let queue = DispatchQueue(label: "CarWithin.DucatiMySpin", qos: .userInitiated)
    private let frameQueue = DispatchQueue(label: "CarWithin.DucatiMySpin.frames", qos: .userInitiated)

    private var canvasWidth: Int
    private var canvasHeight: Int

    // 生命周期
    private var running = false
    private var startedAt = 0.0
    private var stateHandler: ((String) -> Void)?
    private var logHandler: ((String) -> Void)?
    private var keyframeHandler: (() -> Void)?

    /// 车把摇杆 → 语义按键回调（build 32 引入，build 33 改为语义化）。
    /// 由 `NativeReceiver` 赋值，最终转发到现成的 `press(_:)`，不新增任何 mySPIN 报文。
    /// 这里只上报"哪个键"，具体映射哪种 CarPlay 动作由界面层决定。
    var onHandlebarKey: ((DucatiHandlebarKey) -> Void)?

    // 车把摇杆 LEFT 的长短按判定（build 32）
    private var leftPressStartedAt: Double?
    private var leftLongPressDetected = false
    private var leftTimeoutWork: DispatchWorkItem?
    /// 短按/长按分界。实测 LEFT 短按按下-抬起 0–17ms，原厂长按约 1000ms，
    /// 取 400ms：短侧余量 23 倍、长侧余量 2.5 倍。属保护参数，非功能参数。
    private let leftLongPressThreshold = 0.4
    private var unmappedHandlebarKeys = Set<UInt8>()

    // 发现与连接
    private var listener: NWListener?
    private var connection: NWConnection?
    private var rxBuffer = Data()
    private var targetHost: String?
    private var targetPort = 7195
    private var retryCount = 0
    private var retryWork: DispatchWorkItem?
    private var directFallbackWork: DispatchWorkItem?

    // MARK: 连接诊断（build 40）
    //
    // build 37 的日志里看不出「车机为什么在 4 s 内关掉 7195」：没有 Wi-Fi 上下文、
    // 没有首包方向、分不清对端 FIN 还是 RST。这里把这三样全部落盘，并给每次尝试编号，
    // 让「连接 → 首包 → 关闭」能用 attemptID 对齐。只加观测，不改协议报文。
    private var attemptID = 0
    private var attemptStartedAt = 0.0
    private var firstInboundAt = 0.0
    private var inboundBytes = 0
    private var outboundPackets = 0
    private var protocolSeen = false
    private let pathMonitor = NWPathMonitor()
    private var latestPath: NWPath?
    private var pathMonitorStarted = false
    /// build 40：退避重连。原来固定 1.5 s、连砸 12 次；实车日志里正是车机 4 s 窗口
    /// 反复被拒的时段，越砸越像攻击。改成 3/6/12/24/48 s 共 5 次，用尽进入「等待唤醒」。
    private let retryDelays: [Double] = [3, 6, 12, 24, 48]
    /// build 40：握手前不发 ping。默认等车机先手 type1 到达后再起 0.5 s 保活；
    /// 需要回退 build 37 行为时，把 UserDefaults 的 ducatiPingAfterProtocol 置 false 即可。
    private var defersPingUntilProtocol: Bool {
        UserDefaults.standard.object(forKey: "ducatiPingAfterProtocol") as? Bool ?? true
    }

    // 会话
    private var dash = DucatiClientInit()
    private var screenID: UInt32 = 0
    private var handshakeDone = false
    private var pingTimer: DispatchSourceTimer?
    private var pingCounter: UInt32 = 1

    /// 给「智能四向」用：拿最近一帧估主页图标网格（几列几行）。
    /// 估不出来就返回 unknown，调用方按一维步进处理，不会比现在更差。
    func gridLayout() -> DucatiGridMapper.Layout {
        slotLock.lock()
        let buffer = latest
        slotLock.unlock()
        guard let buffer else { return .unknown }
        return DucatiGridMapper.analyze(buffer)
    }

    // 解码
    private var parameters = VideoParameterSets(codec: .h264)
    private var decoder: TailingH264Decoder?
    private var waitingForKeyframe = true
    private var latest: CVPixelBuffer?
    private var fresh = false
    private let slotLock = NSLock()
    /// 解码输入端用「有序小队列」，不是单槽：单槽丢帧会断掉 H.264 的参考链，
    /// 车机上就是一块块花屏，直到下一个关键帧才恢复。队列上限很小（3 帧），
    /// 超了不硬丢，而是整体对齐到关键帧重来。
    private var pendingSamples: [(data: Data, keyframe: Bool)] = []
    private let maxPendingSamples = 3
    private var decodingSample = false
    /// 只有拿到关键帧之后解码器输出的图才算干净，之前一律不外发。
    private var publishDecodedFrames = false
    private var lastDiagnostic = -Double.infinity
    private let canvas = InstrumentVideoCanvas()

    // 出画节拍与统计
    private var pacer: DispatchSourceTimer?
    private var lastFrameAt = 0.0
    private var lastJPEG: Data?
    private var lastRequestAt = 0.0
    private var requestGaps: [Double] = []
    private var framesPaused = false
    private var pausedAt = 0.0
    private var pushEnabled = true
    private var framesSent = 0
    private var framesDecoded = 0
    private var framesDropped = 0
    private var encodeCount = 0
    private var encodeMsTotal = 0.0
    private var requestsSeen = 0
    private var statsAt = 0.0

    init(width: Int = 848, height: Int = 304) {
        canvasWidth = width
        canvasHeight = height
    }

    // MARK: 启动 / 停止

    func start(local: String, address: String, width: Int, height: Int,
               state: @escaping (String) -> Void, log: @escaping (String) -> Void,
               keyframe: @escaping () -> Void) {
        queue.async { [weak self] in
            guard let self else { return }
            self.stopLocked()
            self.canvasWidth = width
            self.canvasHeight = height
            self.stateHandler = state
            self.logHandler = log
            self.keyframeHandler = keyframe
            self.running = true
            self.startedAt = ProcessInfo.processInfo.systemUptime
            self.report(CWL("正在连接杜卡迪车机（mySPIN 7195）…"))

            // 车机不广播 mySPIN 服务，直接连 profile 地址；不再监听 UDP 8158，
            // 既省掉每次启动的端口占用报错，也让启动更快。
            // build 40：优先用当前 Wi-Fi 的默认网关（车机热点就是网关），192.168.10.2 只兜底。
            self.startPathMonitorIfNeeded()
            self.attemptID = 0
            self.protocolSeen = false
            let resolved = self.resolveTarget(address)
            let target = resolved.host
            self.log("Wi-Fi 上下文：\(self.networkContext())")
            self.log("车机地址 \(target):7195（来源：\(resolved.source)）")
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.running, self.connection == nil else { return }
                self.log("连接车机 \(target):7195")
                self.connect(host: target, port: 7195)
            }
            self.directFallbackWork = work
            // 路径监视刚起时还没有快照，多等 0.4 s 让网关/接口类型先落地。
            let delay: Double = self.latestPath == nil ? 0.8 : 0.4
            self.queue.asyncAfter(deadline: .now() + delay, execute: work)
        }
    }

    private func startPathMonitorIfNeeded() {
        guard !pathMonitorStarted else { return }
        pathMonitorStarted = true
        pathMonitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            self.latestPath = path
            self.log("网络路径变化：\(self.networkContext())")
        }
        pathMonitor.start(queue: queue)
    }

    /// 车机热点通常就是默认网关。网关拿不到时才退回 192.168.10.2，
    /// 保留 build 37 的可用性，只是不再把它当第一选择。
    private func resolveTarget(_ address: String) -> (host: String, source: String) {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return (trimmed, "配置") }
        for endpoint in latestPath?.gateways ?? [] {
            if case .hostPort(host: .ipv4(let ip), port: _) = endpoint {
                let value = String(describing: ip)
                if ReceiverConfiguration.validCarLinkAddress(value) { return (value, "Wi-Fi 网关") }
            }
        }
        return ("192.168.10.2", "兜底常量")
    }

    /// 「蓝牙唤醒 WiFi」这一步在本进程里看不到（入热点/SSID 由系统完成），
    /// 所以这里记录我们实际能观察到的三样：本机 IP、默认网关、接口类型。
    private func networkContext() -> String {
        let ip = ReceiverConfiguration.wifiIPv4Address() ?? "无"
        var gateways: [String] = []
        for endpoint in latestPath?.gateways ?? [] {
            if case .hostPort(host: .ipv4(let value), port: _) = endpoint {
                gateways.append(String(describing: value))
            }
        }
        var flags: [String] = []
        if let path = latestPath {
            flags.append(path.status == .satisfied ? "已连通" : "未连通")
            flags.append(path.usesInterfaceType(.wifi) ? "Wi-Fi" : "非 Wi-Fi")
            if path.isExpensive { flags.append("计费") }
            if path.isConstrained { flags.append("低数据") }
        } else {
            flags.append("路径未知")
        }
        return "本机 \(ip) · 网关 \(gateways.first ?? "无") · \(flags.joined(separator: "/"))"
    }

    private func elapsedMs() -> Int {
        Int((ProcessInfo.processInfo.systemUptime - attemptStartedAt) * 1000)
    }

    func stop() {
        queue.async { [weak self] in self?.stopLocked() }
    }

    private func stopLocked() {
        if running {
            // build 40：每次收尾留一行，方便对照「启动 N 秒后自己停了」到底是哪条路径。
            log("会话收尾：运行 \(Int((ProcessInfo.processInfo.systemUptime - startedAt) * 1000)) ms · 尝试 #\(attemptID) · 握手\(handshakeDone ? "已完成" : "未完成") · 收 \(inboundBytes) 字节")
        }
        running = false
        directFallbackWork?.cancel(); directFallbackWork = nil
        retryWork?.cancel(); retryWork = nil
        listener?.cancel(); listener = nil
        stopPings()
        connection?.cancel(); connection = nil
        rxBuffer.removeAll()
        dash = DucatiClientInit()
        screenID = 0
        handshakeDone = false
        retryCount = 0
        protocolSeen = false
        inboundBytes = 0
        outboundPackets = 0
        pingCounter = 1
        stopPacer()
        decoder?.invalidate(); decoder = nil
        parameters = VideoParameterSets(codec: .h264)
        waitingForKeyframe = true
        latest = nil
        fresh = false
        publishDecodedFrames = false
        slotLock.lock()
        pendingSamples.removeAll()
        decodingSample = false
        slotLock.unlock()
        lastJPEG = nil
        lastFrameAt = 0
        lastRequestAt = 0
        requestGaps.removeAll()
        framesPaused = false
        pausedAt = 0
        framesSent = 0
        framesDecoded = 0
        framesDropped = 0
        encodeCount = 0
        encodeMsTotal = 0
        requestsSeen = 0
        // 诊断计数随会话重置：40/3 条的额度按"每次 start/stop"重新计算，
        // 避免多轮采集被上一轮的额度吃掉。只清诊断字典，不动任何协议状态。
        diagnosticDumpCounts.removeAll()
        unrecognizedDumpCounts.removeAll()
        // build 32：清掉摇杆计时，避免上一次会话的按下残留在新会话里被判成长按。
        leftTimeoutWork?.cancel(); leftTimeoutWork = nil
        leftPressStartedAt = nil
        leftLongPressDetected = false
    }

    // MARK: 发现

    private func startDiscovery() {
        do {
            let listener = try NWListener(using: .udp, on: 8158)
            listener.stateUpdateHandler = { [weak self] state in
                if case .failed(let error) = state { self?.log("mySPIN 发现失败：\(error)") }
            }
            listener.newConnectionHandler = { [weak self] conn in
                guard let self else { conn.cancel(); return }
                conn.stateUpdateHandler = { state in
                    if case .ready = state {
                        conn.receiveMessage { [weak self] data, _, _, _ in
                            guard let self, let data else { return }
                            self.handleAnnouncement(data)
                        }
                    }
                }
                conn.start(queue: self.queue)
            }
            self.listener = listener
            listener.start(queue: queue)
        } catch {
            log("无法监听 UDP 8158：\(error)")
        }
    }

    private func handleAnnouncement(_ data: Data) {
        guard running, let dash = DucatiDashAnnouncement.parse(data) else { return }
        log("发现车机 \(dash.model) @ \(dash.hostname):\(dash.port)")
        listener?.cancel(); listener = nil
        directFallbackWork?.cancel(); directFallbackWork = nil
        connect(host: dash.hostname, port: dash.port)
    }

    // MARK: 连接

    private func connect(host: String, port: Int) {
        guard running else { return }
        directFallbackWork?.cancel(); directFallbackWork = nil
        attemptID += 1
        attemptStartedAt = ProcessInfo.processInfo.systemUptime
        firstInboundAt = 0
        inboundBytes = 0
        outboundPackets = 0
        protocolSeen = false
        targetHost = host
        targetPort = port
        connection?.cancel()
        connection = nil
        rxBuffer.removeAll()
        handshakeDone = false
        // 车机断电/重新投屏后，CarPlay 那边往往是新一路流：SPS 可能变、
        // 参考链一定断。这里把解码器和画面全部归零，等新的关键帧再开闸，
        // 否则旧会话的残帧 + 新会话的 P 帧会直接花屏。
        decoder?.invalidate()
        decoder = nil
        parameters = VideoParameterSets(codec: .h264)
        waitingForKeyframe = true
        publishDecodedFrames = false
        latest = nil
        fresh = false
        lastJPEG = nil
        slotLock.lock()
        pendingSamples.removeAll()
        slotLock.unlock()
        report(CWL("正在连接车机 {1}:{2}…", [host, String(port)]))
        log("连接尝试 #\(attemptID) → \(host):\(port)（\(networkContext())）")
        let endpoint = NWEndpoint.hostPort(host: NWEndpoint.Host(host),
                                           port: NWEndpoint.Port(integerLiteral: UInt16(port)))
        let conn = NWConnection(to: endpoint, using: .tcp)
        connection = conn
        conn.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                self.log("mySPIN TCP 已连接 #\(self.attemptID)（+\(self.elapsedMs()) ms），等待车机首包")
                self.report(CWL("已连接车机，正在握手…"))
                // build 40：默认把 0.5 s 保活推迟到车机先手 type1 到达。build 37 在 .ready
                // 后立刻开始 ping，4 s 窗口里我方先说了话，车机侧一字节未发就关连接。
                if !self.defersPingUntilProtocol { self.startPings() }
                self.receiveLoop()
                self.keyframeHandler?()
            case .failed(let error):
                self.log("mySPIN TCP 失败 #\(self.attemptID)：\(error)（+\(self.elapsedMs()) ms）")
                if self.handshakeDone {
                    // build 32：握手完成后的连接失败可能来自车机侧主动结束投屏
                    //（例如原厂长按 LEFT 退回仪表）。此时不重连，避免把仪表抢回来。
                    self.stopPings()
                    self.report(CWL("车机已断开投屏会话（握手后连接失败，不自动重连）"))
                } else {
                    self.scheduleRetry()
                }
            case .cancelled:
                if self.running, !self.handshakeDone { self.scheduleRetry() }
            default:
                break
            }
        }
        conn.start(queue: queue)
    }

    private func scheduleRetry() {
        guard running else { return }
        retryWork?.cancel()
        stopPings()
        connection?.cancel()
        connection = nil
        guard retryCount < retryDelays.count else {
            log("重连用尽（\(retryCount) 次连续失败，#\(attemptID)）：进入等待唤醒，不再自行重连")
            report(CWL("车机持续拒绝连接：已停止自动重连。请在车机上退出/重进投屏，或在 App 里重新启动投屏"))
            return
        }
        let delay = retryDelays[retryCount]
        retryCount += 1
        if retryCount == 1 {
            log("车机拒绝连接：先彻底退出原厂 Ducati Connect（原厂 App 会独占 7195）")
        }
        log("重连计划 #\(retryCount)/\(retryDelays.count)：\(Int(delay)) s 后重连")
        report(CWL("车机会话被占用，自动重连 {1}/{2}…", [String(retryCount), String(retryDelays.count)]))
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.running, let host = self.targetHost else { return }
            self.connect(host: host, port: self.targetPort)
        }
        retryWork = work
        queue.asyncAfter(deadline: .now() + delay, execute: work)
    }

    // MARK: 收包

    private func receiveLoop() {
        guard let conn = connection else { return }
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let error {
                self.log("mySPIN 收包错误 #\(self.attemptID)：\(error)（+\(self.elapsedMs()) ms，已收 \(self.inboundBytes) 字节，我方发 \(self.outboundPackets) 包）")
                self.scheduleRetry()
                return
            }
            if let data, !data.isEmpty {
                if self.inboundBytes == 0 {
                    self.firstInboundAt = ProcessInfo.processInfo.systemUptime
                    self.log("车机首包 #\(self.attemptID)：\(data.count) 字节（建连后 \(self.elapsedMs()) ms）")
                }
                self.inboundBytes += data.count
                self.rxBuffer.append(data)
                self.drain()
            }
            if isComplete {
                // build 40：明确区分「对端 FIN」与错误分支的 RST，并把窗口时长与收发量一起记下。
                self.log("车机关闭连接 #\(self.attemptID)：对端 FIN（建连后 \(self.elapsedMs()) ms，收 \(self.inboundBytes) 字节，发 \(self.outboundPackets) 包，握手\(self.handshakeDone ? "已完成" : "未完成")）")
                self.stopPings()
                if !self.handshakeDone { self.scheduleRetry() }
                else { self.report(CWL("车机已断开投屏会话")) }
                return
            }
            self.receiveLoop()
        }
    }

    private func drain() {
        while rxBuffer.count >= 9 {
            let header = [UInt8](rxBuffer.prefix(9))
            var length: UInt32 = 0
            for i in 0..<4 { length |= UInt32(header[5 + i]) << UInt32(8 * i) }
            let total = 9 + Int(length)
            guard rxBuffer.count >= total, total <= 9 + 8 * 1024 * 1024 else { break }
            let frame = Data(rxBuffer.prefix(total))
            rxBuffer.removeSubrange(0..<total)
            guard let type = DucatiMySpinType(rawValue: frame[frame.startIndex]) else { continue }
            let payload = frame.subdata(in: 9..<total)
            handle(type: type, payload: payload)
        }
    }

    private func handle(type: DucatiMySpinType, payload: Data) {
        switch type {
        case .clientProtocolVersion:
            var reader = DucatiWireReader(payload)
            let major = (try? reader.u16()) ?? 0
            let minor = (try? reader.u16()) ?? 0
            let revision = (try? reader.u16()) ?? 0
            log("车机 mySPIN 协议 \(major).\(minor).\(revision)")
            // build 40：先手到达也算一次「车机说话了」。4 s 窗口里它就是**没说话**那种拒绝。
            log("握手先手 #\(attemptID)：type1 到达（建连后 \(elapsedMs()) ms）")
            protocolSeen = true
            if defersPingUntilProtocol { startPings() }
            send(DucatiMySpinBuild.serverProtocolAck())

        case .clientInit:
            do {
                let info = try DucatiClientInit.parse(payload)
                dash = info
                if info.width > 0, info.height > 0 {
                    canvasWidth = Int(info.width)
                    canvasHeight = Int(info.height)
                }
                log("车机屏幕 \(info.width)×\(info.height) JPEG=\(info.supportsJPEG) fmt=\(info.pixelFormat)")
                // 阶段 1 诊断（只读）：把 ClientInit 里已解析但此前从未打印的字段全部摊开，
                // 用来判断车机是否在 capabilities / keyCodes 里声明了软键（摇杆）能力。
                log(diagnosticClientInit(info))
                log("诊断：本机 serverInit 声明 softkey 数量=1 key=1（未改动，仅记录）")
                report(CWL("车机屏幕 {1}×{2}，开始握手", [String(info.width), String(info.height)]))
                send(DucatiMySpinBuild.serverInitAck())
                send(DucatiMySpinBuild.serverInit(os: "iOS"))
                send(DucatiMySpinBuild.serverInitDone())
            } catch {
                log("ClientInit 解析失败：\(error)")
            }

        case .clientInitDone:
            handshakeDone = true
            retryCount = 0
            report(CWL("车机握手完成，等待画面请求"))
            sendClock()
            startPacer()
            keyframeHandler?()

        case .framebufferUpdateRequest:
            var reader = DucatiWireReader(payload)
            screenID = (try? reader.u32()) ?? screenID
            noteRequest()
            frameQueue.async { [weak self] in self?.serveFrame(requested: true) }

        case .overrideCompression:
            var reader = DucatiWireReader(payload)
            let compression = (try? reader.u32()) ?? 1
            log("车机指定压缩方式 \(compression)")
            send(DucatiMySpinBuild.overrideCompressionAck())

        case .ping:
            var reader = DucatiWireReader(payload)
            let value = (try? reader.u32()) ?? 0
            send(DucatiMySpinBuild.ping(value, ack: true))

        case .clientState:
            var reader = DucatiWireReader(payload)
            let kind = (try? reader.u8()) ?? 0
            let value = (try? reader.u8()) ?? 0
            if kind == 3 {
                framesPaused = value > 0
                pausedAt = value > 0 ? ProcessInfo.processInfo.systemUptime : 0
                log(value > 0 ? "车机暂停拉帧" : "车机恢复拉帧")
            }
            if kind == 4 { log(value > 0 ? "车机屏幕可见" : "车机屏幕隐藏") }

        case .softkeyEvent, .touchEvent, .clientCustomData:
            // 阶段 1 诊断（只读）：这三类是与输入相关的候选通道，此前一律落到 default
            // 只打长度。这里只补原文记录，不解析成动作、不发任何新报文。
            logInboundInputCandidate(type: type, payload: payload)
            // build 32：只有 clientCustomData 承载车把摇杆按键（kind=5）。
            // 解析只读本地字节，不改变任何上行报文。
            if type == .clientCustomData { handleHandlebar(payload: payload) }

        default:
            if !loggedTypes.contains(type.rawValue), loggedTypes.count < 24 {
                loggedTypes.insert(type.rawValue)
                log("车机报文 type=\(type.rawValue) 长度 \(payload.count)（未处理）")
            }
            // Q3 受限扩展：未识别类型的首次出现也记录前 64 字节，每类最多 3 条，
            // 最多覆盖 24 个类型（合计上限 72 行），避免把常规数据变成刷屏。
            logUnrecognizedPayload(type: type, payload: payload)
        }
    }

    private var loggedTypes = Set<UInt8>()

    // MARK: - 车把摇杆（build 32）

    /// type=67 载荷：u8 kind=5 | u16 id(1=按下 2=抬起) | u16 长度=9 | u8 key | u32 毫秒时间戳 | 4×0
    /// 只读解析；不下发任何报文，只把按键转发到现成的 CarPlayControl 注入入口。
    private func handleHandlebar(payload: Data) {
        var reader = DucatiWireReader(payload)
        guard let kind = try? reader.u8(), kind == 5,
              let ident = try? reader.u16(),
              let _ = try? reader.u16(),
              let keyByte = try? reader.u8() else { return }
        guard let key = DucatiHandlebarKey(rawValue: keyByte) else {
            if unmappedHandlebarKeys.insert(keyByte).inserted {
                log("摇杆：未映射 key=\(keyByte) id=\(ident)（只记录首次）")
            }
            return
        }
        if key == .left {
            // LEFT 必须等抬起再判定：短按才上报，长按完全不注入，
            // 交给车机原生退出（回杜卡迪仪表），保证一次物理操作只产生一个动作。
            if ident == 1 { beginLeftPress() } else if ident == 2 { endLeftPress() }
        } else if ident == 1 {
            report(key)
        }
    }

    private func report(_ key: DucatiHandlebarKey) {
        log("摇杆 \(key.title) 按下")
        onHandlebarKey?(key)
    }

    private func beginLeftPress() {
        leftPressStartedAt = ProcessInfo.processInfo.systemUptime
        leftLongPressDetected = false
        leftTimeoutWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, let started = self.leftPressStartedAt else { return }
            self.leftLongPressDetected = true
            let held = (ProcessInfo.processInfo.systemUptime - started) * 1000
            self.log(String(format: "摇杆 LEFT 按住 %.0fms 仍未抬起 → 判定长按，不注入返回（交由车机原生退出）", held))
        }
        leftTimeoutWork = work
        queue.asyncAfter(deadline: .now() + leftLongPressThreshold, execute: work)
    }

    private func endLeftPress() {
        leftTimeoutWork?.cancel(); leftTimeoutWork = nil
        guard let started = leftPressStartedAt else {
            log("摇杆 LEFT 抬起但无按下起点，忽略")
            return
        }
        let held = (ProcessInfo.processInfo.systemUptime - started) * 1000
        let wasLong = leftLongPressDetected
        leftPressStartedAt = nil
        leftLongPressDetected = false
        if wasLong || held >= leftLongPressThreshold * 1000 {
            log(String(format: "摇杆 LEFT 按住 %.0fms ≥ %.0fms → 不注入（车机原生长按退出）",
                       held, leftLongPressThreshold * 1000))
        } else {
            log(String(format: "摇杆 LEFT 短按 %.0fms → 上报左键", held))
            report(.left)
        }
    }

    // MARK: 阶段 1 诊断（纯日志，不改变协议行为）

    /// 每类报文最多打印的原文条数，避免长会话刷屏。
    private let diagnosticDumpLimit = 40
    private var diagnosticDumpCounts: [UInt8: Int] = [:]

    /// 打印 ClientInit 的全部已解析字段。`keyCodes` 与 `capabilities` 是本阶段最关键的证据：
    /// 二者此前被解析进结构体却从未被读取过。
    private func diagnosticClientInit(_ info: DucatiClientInit) -> String {
        let custom = info.customData.map { String($0) }.joined(separator: ",")
        let keys = info.keyCodes.map { String($0) }.joined(separator: ",")
        return "诊断：ClientInit name=\(info.name) 画布=\(info.width)×\(info.height)"
            + " 物理=\(info.physicalWidthMM)×\(info.physicalHeightMM)mm"
            + " caps=0x\(String(info.capabilities, radix: 16))"
            + " fmt=\(info.pixelFormat) endian=\(info.pixelEndianness)"
            + " compOverride=\(info.compressionOverride) frameExtra=\(info.frameExtra)"
            + " compSupported=0x\(String(info.compressionSupported, radix: 16))"
            + " custom=\(info.customData.isEmpty ? "（空）" : "[\(custom)]")"
            + " keyCodes=\(info.keyCodes.isEmpty ? "（空）" : "[\(keys)]")"
            + " keyCount=\(info.keyCodes.count)"
    }

    /// 记录 type 31/33/67 的时间、类型、长度与前 64 字节十六进制。
    private func logInboundInputCandidate(type: DucatiMySpinType, payload: Data) {
        let seen = (diagnosticDumpCounts[type.rawValue] ?? 0) + 1
        diagnosticDumpCounts[type.rawValue] = seen
        if seen == diagnosticDumpLimit + 1 {
            log("诊断：type=\(type.rawValue) 已记录 \(diagnosticDumpLimit) 条，后续同类报文不再打印（仅计数）")
            return
        }
        guard seen <= diagnosticDumpLimit else { return }
        let elapsed = ProcessInfo.processInfo.systemUptime - startedAt
        log(String(format: "诊断报文 t=%.3fs type=%d len=%d hex=%@",
                   elapsed, Int(type.rawValue), payload.count, diagnosticHexPreview(payload)))
    }

    private func diagnosticHexPreview(_ data: Data, limit: Int = 64) -> String {
        let head = data.prefix(limit).map { String(format: "%02x", $0) }.joined(separator: " ")
        return data.count > limit ? head + " …（共 \(data.count) 字节）" : head
    }

    /// Q3：未识别类型的前 64 字节，每类最多 3 条、最多 24 个类型。
    /// 只打原文，不解释语义——出现某类型不等于它就是手把事件。
    private let unrecognizedDumpLimit = 3
    private var unrecognizedDumpCounts: [UInt8: Int] = [:]

    private func logUnrecognizedPayload(type: DucatiMySpinType, payload: Data) {
        let seen = (unrecognizedDumpCounts[type.rawValue] ?? 0) + 1
        unrecognizedDumpCounts[type.rawValue] = seen
        guard unrecognizedDumpCounts.count <= 24, seen <= unrecognizedDumpLimit else { return }
        let elapsed = ProcessInfo.processInfo.systemUptime - startedAt
        log(String(format: "诊断报文(未识别) t=%.3fs type=%d len=%d hex=%@",
                   elapsed, Int(type.rawValue), payload.count, diagnosticHexPreview(payload)))
    }

    private func sendClock() {
        let now = UInt64(Date().timeIntervalSince1970)
        send(DucatiMySpinBuild.clock(subtype: 4, seconds: now))
        send(DucatiMySpinBuild.clock(subtype: 6, seconds: now))
    }

    // MARK: Ping 保活

    private func startPings() {
        stopPings()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 0.5, repeating: 0.5)
        timer.setEventHandler { [weak self] in
            guard let self, self.connection != nil else { return }
            let counter = self.pingCounter
            self.pingCounter &+= 1
            self.send(DucatiMySpinBuild.ping(counter))
        }
        timer.resume()
        pingTimer = timer
    }

    private func stopPings() {
        pingTimer?.cancel()
        pingTimer = nil
    }

    private func send(_ data: Data) {
        outboundPackets += 1
        // build 40：写失败不再静默丢弃，落一行日志（Errno 32 Broken pipe 在日志里出现过）。
        connection?.send(content: data, completion: .contentProcessed { [weak self] error in
            guard let self, let error else { return }
            self.log("控制通道写入失败 #\(self.attemptID)：\(error)（已发 \(self.outboundPackets) 包）")
        })
    }

    // MARK: 发帧

    private func noteRequest() {
        requestsSeen += 1
        lastRequestAt = ProcessInfo.processInfo.systemUptime
        // 车机整场只会请求一两次，随后靠手机持续推帧；收到请求就当作“开闸”。
        framesPaused = false
    }

    private func startPacer() {
        stopPacer()
        let timer = DispatchSource.makeTimerSource(queue: frameQueue)
        timer.schedule(deadline: .now() + 0.08, repeating: 0.08)   // ≈12 fps
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            self.serveFrame(requested: false)
        }
        timer.resume()
        pacer = timer
    }

    private func stopPacer() {
        pacer?.cancel()
        pacer = nil
    }

    /// 只在 frameQueue 上调用。
    private func serveFrame(requested: Bool) {
        guard running, handshakeDone else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if framesPaused, pausedAt > 0, now - pausedAt > 4 {
            // 车机偶尔会停在“暂停拉帧”上不再发恢复；超过 4 秒就自己恢复出画。
            framesPaused = false
            pausedAt = 0
            log("车机长时间未恢复拉帧，自动恢复推帧")
        }
        guard !framesPaused else { return }
        let gapFloor: Double = requested ? 0.045 : 0.07     // 主动推送最多 ~14 fps
        guard now - lastFrameAt >= gapFloor else { return }
        if !requested, !fresh { return }        // 主动推送时不重复发旧帧

        var jpeg = lastJPEG
        if fresh || jpeg == nil {
            guard let image = latest else { return }
            let encodeStarted = ProcessInfo.processInfo.systemUptime
            jpeg = canvas.quickJPEG(image, width: canvasWidth, height: canvasHeight,
                                    byteLimit: 2_500_000, qualities: [0.92, 0.85, 0.7])
            if jpeg == nil {
                // 长宽比或像素格式不匹配时退回 Core Image（已改为 GPU 渲染）。
                let bounds = CGRect(x: 0, y: 0, width: canvasWidth, height: canvasHeight)
                jpeg = canvas.boundedJPEG(image, in: bounds, refresh: true,
                                          byteLimit: 2_500_000, qualities: [0.92, 0.85, 0.7])
            }
            encodeMsTotal += (ProcessInfo.processInfo.systemUptime - encodeStarted) * 1000
            encodeCount += 1
            fresh = false
            lastJPEG = jpeg
        }
        guard let jpeg else { return }

        let packet = DucatiMySpinBuild.framebufferUpdate(
            screen: screenID,
            width: UInt16(canvasWidth), height: UInt16(canvasHeight),
            dash: dash, jpeg: jpeg)
        lastFrameAt = now
        queue.async { [weak self] in
            guard let self, self.running, self.handshakeDone else { return }
            self.send(packet)
            self.framesSent += 1
            if !self.announcedStreaming {
                self.announcedStreaming = true
                self.report(CWL("车机正在出画 · {1}×{2} mySPIN", [String(self.canvasWidth), String(self.canvasHeight)]))
            }
            self.reportStatsIfNeeded()
        }
    }

    private func reportStatsIfNeeded() {
        let now = ProcessInfo.processInfo.systemUptime
        guard now - statsAt >= 5 else { return }
        statsAt = now
        let average = requestGaps.isEmpty ? 0 : requestGaps.reduce(0, +) / Double(requestGaps.count)
        let encodeMs = encodeCount > 0 ? encodeMsTotal / Double(encodeCount) : 0
        log("mySPIN 统计：请求 \(requestsSeen) 次（间隔 \(Int(average * 1000)) ms）· 解码 \(framesDecoded) 帧 · 丢 \(framesDropped) · 发帧 \(framesSent) · JPEG \(Int(encodeMs)) ms · \(framesPaused ? "车机暂停" : "推帧中")")
    }

    private var announcedStreaming = false

    // MARK: 输入（CarPlay H.264）

    func append(_ data: Data, codec: VideoCodec, keyframe: Bool) {
        guard codec == .h264 else { return }
        queue.async { [weak self] in
            guard let self, self.running else { return }
            self.slotLock.lock()
            if self.pendingSamples.count >= self.maxPendingSamples {
                // 真的跟不上时不能只丢中间一两帧（会断参考链），
                // 直接清空队列、丢掉整条 GOP，等关键帧重新开始。
                let dropped = self.pendingSamples.count
                self.pendingSamples.removeAll()
                self.framesDropped += dropped
                self.slotLock.unlock()
                self.log("解码落后 \(dropped) 帧，丢弃整段并重新对齐关键帧")
                self.queue.async { [weak self] in
                    guard let self, self.running else { return }
                    self.decoder?.invalidate()
                    self.decoder = nil
                    self.waitingForKeyframe = true
                    self.publishDecodedFrames = false
                    self.keyframeHandler?()
                }
                return
            }
            self.pendingSamples.append((data, keyframe))
            let startNow = !self.decodingSample
            if startNow { self.decodingSample = true }
            self.slotLock.unlock()
            if startNow { self.drainSamples() }
        }
    }

    /// 串行解码循环：按顺序取队列里的样本，绝不跳帧；队列清空后退出。
    /// 延迟控制靠的是「只把最新解出来的那一帧发出去」，不靠丢输入样本。
    private func drainSamples() {
        frameQueue.async { [weak self] in
            guard let self else { return }
            while true {
                self.slotLock.lock()
                let item = self.pendingSamples.isEmpty ? nil : self.pendingSamples.removeFirst()
                if item == nil { self.decodingSample = false }
                self.slotLock.unlock()
                guard let item else { break }
                self.decode(item.data, keyframe: item.keyframe)
            }
        }
    }

    /// 只在 frameQueue 上调用。
    private func decode(_ data: Data, keyframe: Bool) {
        do {
            var picture: [Data] = []
            var formatChanged = false
            for unit in try AnnexB.units(in: data) {
                if VideoCodec.h264.parameterSet(unit) != nil {
                    if parameters.absorb(unit) { formatChanged = true }
                } else {
                    picture.append(unit)
                }
            }
            if formatChanged { waitingForKeyframe = true }
            if waitingForKeyframe || decoder == nil {
                guard parameters.isComplete, keyframe, !picture.isEmpty else {
                    let now = ProcessInfo.processInfo.systemUptime
                    if keyframe, now - lastDiagnostic >= 2 {
                        lastDiagnostic = now
                        log("等待 H.264 参数集或关键帧")
                        keyframeHandler?()
                    }
                    return
                }
                decoder?.invalidate()
                decoder = try TailingH264Decoder(
                    configuration: parameters.decoderConfigurationRecord(),
                    output: { [weak self] image in
                        guard let self, self.publishDecodedFrames else { return }
                        self.latest = image
                        self.fresh = true
                    },
                    failure: { [weak self] message in
                        guard let self else { return }
                        self.queue.async {
                            self.waitingForKeyframe = true
                            self.publishDecodedFrames = false
                            self.latest = nil
                            self.log("mySPIN 解码器异常：\(message)")
                            self.keyframeHandler?()
                        }
                    })
                waitingForKeyframe = false
                publishDecodedFrames = true
                if let decoder { log("mySPIN 解码器就绪：\(decoder.backendDescription)") }
            }
            guard !picture.isEmpty else { return }
            try decoder?.decode(AnnexB.lengthPrefixed(picture),
                                presentationTimeMicroseconds: Int64(ProcessInfo.processInfo.systemUptime * 1_000_000),
                                isKeyframe: keyframe)
            decoder?.waitForFrames()
            framesDecoded += 1
        } catch {
            decoder?.invalidate()
            decoder = nil
            waitingForKeyframe = true
            let now = ProcessInfo.processInfo.systemUptime
            if now - lastDiagnostic >= 2 {
                lastDiagnostic = now
                log("mySPIN 解码恢复：\(error.localizedDescription)")
            }
            keyframeHandler?()
        }
    }

    // MARK: 状态

    private func report(_ message: String) {
        guard running else { return }
        DispatchQueue.main.async { [weak self] in self?.stateHandler?(message) }
    }

    private func log(_ message: String) {
        logHandler?(message)
    }
}

enum DucatiMySpinError: LocalizedError {
    case shortPayload

    var errorDescription: String? {
        switch self {
        case .shortPayload: return "mySPIN 报文过短"
        }
    }
}