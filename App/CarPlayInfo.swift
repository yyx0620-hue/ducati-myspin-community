// SPDX-License-Identifier: GPL-3.0-or-later
// Capability profile adapted from PlayPort AirPlayInfoPlist/AirPlayHid.
import Foundation

enum CarPlayInfo {
    static let displayID = "b7e6c5a0-1111-4000-8000-000000000001"
    /// HID device uuids; reports name them in hidSendReport.
    enum HID {
        static let touch = "2a2a2a2a"
        static let knob = "2a2a2a2b"
        static let media = "2a2a2a2c"
        static let telephony = "2a2a2a2d"
        /// build 37：独立的键盘设备（新 UUID），不碰既有旋钮设备的描述符。
        static let keyboard = "2a2a2a2e"
    }
    /// Touch slots declared in the descriptor. CarPlay Maps uses two for pinch and rotate.
    static let touchContacts = 2
    private static let displayFeatureKnobs = 0x02
    private static let displayFeatureHighFidelityTouch = 0x08
    static let defaultWidthPhysicalMM = 200

    static func features(audio: Bool) -> UInt64 {
        // Keep the authentication capability advertised for both audio routes.
        audio ? 0x615653aee2 : 0x615653aee2 & ~UInt64(0x10000540a00)
    }

    /// 30–60 in steps of 5 (round half up), as the iPhone expects for maxFPS.
    static func sanitizedFPS(_ fps: Int) -> Int {
        let clamped = min(60, max(30, fps))
        return ((clamped - 30) + 2) / 5 * 5 + 30
    }

    static func build(_ config: ReceiverConfiguration) -> [String: Any] {
        let drawn = config.viewArea.rect(width: config.width, height: config.height)
        let area: [String: Any] = ["widthPixels": drawn.width, "heightPixels": drawn.height,
                                   "originXPixels": drawn.x, "originYPixels": drawn.y]
        var view = area; var safe = area; safe["drawUIOutsideSafeArea"] = true; view["safeArea"] = safe
        let widthPhysical = config.widthPhysicalMM
        let heightPhysical = max(1, Int((Double(widthPhysical) * Double(config.height) / Double(config.width)).rounded()))
        let display: [String: Any] = ["uuid": displayID, "type": 110, "maxFPS": sanitizedFPS(config.maxFPS),
            "widthPixels": config.width, "heightPixels": config.height,
            "widthPhysical": widthPhysical, "heightPhysical": heightPhysical,
            "features": displayFeatureHighFidelityTouch | displayFeatureKnobs, "primaryInputDevice": 1,
            // 0 = automatic; the live day/night state follows with setNightMode.
            "uiAppearanceMode": 0, "uiAppearanceSetting": 0, "mapAppearanceMode": 0, "mapAppearanceSetting": 0,
            "viewAreas": [view], "initialViewArea": 0]
        let resource: [String: Any] = ["resourceID": 1, "transferType": 1, "transferPriority": 100,
            "takeConstraint": 100, "borrowConstraint": 100, "unborrowConstraint": 100]
        var resources = [resource]
        if config.audioEnabled { var audio = resource; audio["resourceID"] = 2; resources.append(audio) }
        let modes: [String: Any] = ["resources": resources, "appStates": [
            ["appStateID": 2, "state": false], ["appStateID": 1, "speechMode": -1], ["appStateID": 3, "state": false]]]
        var hidDevices = [
            hidDevice(HID.touch, name: CWL("CarWithin 触控屏"), descriptor: touchDescriptor(width: config.width, height: config.height)),
            hidDevice(HID.knob, name: CWL("CarWithin 旋钮"), descriptor: knobDescriptor(KnobDirections.current)),
            hidDevice(HID.media, name: CWL("CarWithin 多媒体键"), descriptor: mediaDescriptor),
            hidDevice(HID.telephony, name: CWL("CarWithin 电话键"), descriptor: telephonyDescriptor)
        ]
        // 键盘设备只在「键盘方向键」档挂出来：其它档的设备集合与 build 36 逐字节一致，避免引入额外变量。
        if KnobDirections.current == .keyboard {
            hidDevices.append(hidDevice(HID.keyboard, name: CWL("CarWithin 方向键"), descriptor: keyboardDescriptor))
        }
        var info: [String: Any] = ["sourceVersion": "509.11", "features": NSNumber(value: features(audio: config.audioEnabled)), "statusFlags": 4,
            "model": "CarWithin1,1", "manufacturer": "CarWithin", "deviceID": config.deviceID,
            "bluetoothIDs": [config.deviceID], "name": config.name, "rightHandDrive": config.rightHandDrive,
            "keepAliveLowPower": false, "keepAliveSendStatsAsBody": false, "modes": modes,
            "extendedFeatures": ["vocoderInfo", "enhancedRequestCarUI"],
            "displays": [display], "hidDevices": hidDevices]
        if config.videoCodec == .h265 { info["hevcInfo"] = [String: Any]() }
        if let icon = config.oemIconPNG, let size = vehicleButtonSize(in: config) {
            // The car button on the CarPlay home screen; tapping it sends requestUI.
            info["oemIconVisible"] = true
            info["oemIconLabel"] = config.oemIconLabel
            info["oemIcons"] = [["imageData": icon, "widthPixels": size, "heightPixels": size, "prerendered": true] as [String: Any]]
        }
        if config.audioEnabled {
            // Wireless CarPlay requires a compressed codec for every interactive
            // voice/alternate category, even when only music is currently playing.
            let types: [(Int, String)] = [(100,"compatibility"),(101,"compatibility"),(100,"default"),
                (100,"media"),(100,"alert"),(100,"telephony"),(100,"speechRecognition"),(101,"default")]
            let profiles: [(Int, String, Int, Int)] = [
                (100, "compatibility", 0x8854, 0x54),
                (101, "compatibility", 0x8800, 0),
                (100, "default", 0x30000050, 0x30000050),
                (100, "media", 0x8800, 0),
                (100, "alert", 0x40008800, 0),
                (100, "telephony", 0x70000150, 0x70000150),
                (100, "speechRecognition", 0x20000040, 0x20000040),
                (101, "default", 0x40008800, 0),
                (102, "media", 0xc00000, 0)]
            info["audioFormats"] = profiles.map { type, audioType, output, input -> [String: Any] in
                var entry: [String: Any] = ["type": type, "audioType": audioType, "audioOutputFormats": output]
                if input != 0 { entry["audioInputFormats"] = input }
                return entry
            }
            // A type-only latency entry is the fallback for requests without an audioType.
            // Non-zero output latency matches the real prebuffer in CarPlayAudio (40 ms PCM/Opus, 180 ms AAC).
            info["audioLatencies"] = (types + [(102,"media"),(102,"default")]).map { ["type": $0.0, "audioType": $0.1, "inputLatencyMicros": 0, "outputLatencyMicros": $0.0 == 102 ? 200000 : 50000] as [String: Any] }
                + [100, 101, 102].map { ["type": $0, "inputLatencyMicros": 0, "outputLatencyMicros": $0 == 102 ? 200000 : 50000] as [String: Any] }
        }
        return info
    }

    /// Width of a square PNG from its IHDR chunk; nil unless it is square and at most 192 px.
    static func vehicleButtonSize(in config: ReceiverConfiguration) -> Int? {
        guard let png = config.oemIconPNG else { return nil }
        let bytes = [UInt8](png.prefix(24))
        guard bytes.count == 24, bytes[0] == 0x89, bytes[1] == 0x50 else { return nil }
        let width = bytes[16..<20].reduce(0) { $0 << 8 | Int($1) }, height = bytes[20..<24].reduce(0) { $0 << 8 | Int($1) }
        return width == height && (1...192).contains(width) ? width : nil
    }

    private static func hidDevice(_ uuid: String, name: String, descriptor: Data) -> [String: Any] {
        ["hidProductID": 1, "hidVendorID": 2, "hidCountryCode": 0, "uuid": uuid, "name": name,
         "displayUUID": displayID, "hidDescriptor": descriptor]
    }

    // MARK: HID reports

    struct TouchContact { let slot: Int; let x: UInt16; let y: UInt16; let down: Bool }
    /// 6 bytes per slot: [slot, tip, xL, xH, yL, yH]. Slots without a contact report up.
    static func touchReport(_ contacts: [TouchContact]) -> Data {
        var report = Data(count: 6 * touchContacts)
        for slot in 0..<touchContacts {
            let offset = slot * 6
            report[offset] = UInt8(slot)
            guard let contact = contacts.first(where: { $0.slot == slot }) else { continue }
            report[offset + 1] = contact.down ? 1 : 0
            report[offset + 2] = UInt8(truncatingIfNeeded: contact.x); report[offset + 3] = UInt8(truncatingIfNeeded: contact.x >> 8)
            report[offset + 4] = UInt8(truncatingIfNeeded: contact.y); report[offset + 5] = UInt8(truncatingIfNeeded: contact.y >> 8)
        }
        return report
    }
    /// [select | home<<1 | back<<2, x, y, wheel].
    /// x / y 是描述符里已声明的 Generic Desktop X(0x30) / Y(0x31)，8 位有符号，
    /// 用来表达方向盘式的四向移动；`wheel` 仍是相对滚轮。旧调用不传 x / y，取值与以前完全一致。
    static func knobReport(select: Bool = false, home: Bool = false, back: Bool = false,
                           wheel: Int8 = 0, x: Int8 = 0, y: Int8 = 0,
                           up: Bool = false, down: Bool = false, left: Bool = false, right: Bool = false,
                           directions: KnobDirections = KnobDirections.current) -> Data {
        var buttons = UInt8((select ? 1 : 0) | (home ? 2 : 0) | (back ? 4 : 0))
        switch directions {
        case .wheel, .smart, .keyboard:
            break
        case .buttons:
            // 分开写：合成一个表达式会让类型检查超时。
            if up { buttons |= 0x08 }
            if down { buttons |= 0x10 }
            if left { buttons |= 0x20 }
            if right { buttons |= 0x40 }
        case .hat:
            // 0 = 上、2 = 右、4 = 下、6 = 左；15 = 居中（释放）。
            var hat: UInt8 = 15
            if up { hat = 0 } else if right { hat = 2 } else if down { hat = 4 } else if left { hat = 6 }
            buttons |= (hat & 0x0f) << 3
        }
        return Data([buttons, UInt8(bitPattern: x), UInt8(bitPattern: y), UInt8(bitPattern: wheel)])
    }

    /// 全松开的报文；hat 变体的居中值是 15，不是 0（0 在 hat 里表示正上）。
    static func knobIdle() -> Data {
        knobReport()
    }
    /// Indices into the media descriptor's usage array.
    enum MediaKey: UInt8 { case play = 1, pause = 2, playPause = 3, next = 4, previous = 5 }
    /// Indices into the telephony descriptor's usage array.
    enum TelephonyKey: UInt8 { case hookSwitch = 1, flash = 2, drop = 3, mute = 4 }

    // MARK: HID descriptors

    private static func touchDescriptor(width: Int, height: Int) -> Data {
        let finger: [UInt8] = [0x05,0x0d,0x09,0x22,0xa1,0x02,0x09,0x38,0x75,0x08,0x95,0x01,0x81,0x02,
            0x15,0x00,0x25,0x01,0x09,0x33,0x75,0x01,0x95,0x01,0x81,0x02,0x95,0x07,0x81,0x03,
            0x05,0x01,0x26,UInt8(truncatingIfNeeded: width),UInt8(truncatingIfNeeded: width >> 8),
            0x09,0x30,0x75,0x10,0x95,0x01,0x81,0x02,0x26,UInt8(truncatingIfNeeded: height),UInt8(truncatingIfNeeded: height >> 8),
            0x09,0x31,0x81,0x02,0xc0]
        return Data([0x05,0x0d,0x09,0x04,0xa1,0x01] + Array(repeating: finger, count: touchContacts).flatMap { $0 } + [0xc0])
    }
    /// 旋钮设备的方向声明方式（build 35 实验）。
    /// `wheel` = 现状：第 3 位起是填充位，只用滚轮做一维移动（已实车可用）。
    /// `buttons` = 变体 A：声明 Button 2–5 分别是上/下/左/右。
    /// `hat` = 变体 B：声明 Generic Desktop Hat switch(0x39)，0–7 表示八个方向。
    enum KnobDirections: String {
        case wheel, buttons, hat
        /// 智能四向：仍然只发滚轮，但把上/下折算成整行步数（build 36）。
        case smart
        /// 独立键盘 HID 通道：上/下/左/右/确认 发标准方向键与 Enter（build 37）。
        case keyboard
        static var current: KnobDirections {
            KnobDirections(rawValue: UserDefaults.standard.string(forKey: "ducatiInputScheme") ?? "wheel") ?? .wheel
        }
    }

    /// Multi-axis controller: button 1 = select, consumer AC Home / AC Back,
    /// 然后按方向声明方式填充一个字节余下的 5 位，
    /// 最后是绝对 X/Y（build 34 已证伪，保留 0）与相对滚轮。
    /// 三种变体的报文长度都是 4 字节。
    static func knobDescriptor(_ directions: KnobDirections) -> Data {
        var body: [UInt8] = [
            0x05,0x01,0x09,0x08,0xa1,0x01,
            0x05,0x09,0x09,0x01,0x15,0x00,0x25,0x01,0x75,0x01,0x95,0x01,0x81,0x02,
            0x05,0x0c,0x0a,0x23,0x02,0x0a,0x24,0x02,0x95,0x02,0x81,0x02]
        switch directions {
        case .wheel, .smart, .keyboard:
            // smart 只用滚轮，描述符与 C 档完全一致（70 字节）；keyboard 档的旋钮保持原样，方向走独立键盘设备。
            body += [0x95,0x05,0x81,0x01]
        case .buttons:
            // Button 2–5 = 上 / 下 / 左 / 右，4 位数据 + 1 位填充。
            body += [0x05,0x09,0x09,0x02,0x09,0x03,0x09,0x04,0x09,0x05,0x95,0x04,0x81,0x02,0x95,0x01,0x81,0x01]
        case .hat:
            // Hat switch：逻辑 0–7，四位；0 = 正上，顺时针递增；15 表示居中。
            body += [0x05,0x01,0x09,0x39,0x15,0x00,0x25,0x07,0x75,0x04,0x95,0x01,0x81,0x02,0x95,0x01,0x81,0x01]
        }
        body += [0x05,0x01,0x09,0x01,0xa1,0x00,
                 0x09,0x30,0x09,0x31,0x15,0x81,0x25,0x7f,0x75,0x08,0x95,0x02,0x81,0x02,0xc0,
                 0x09,0x38,0x15,0x81,0x25,0x7f,0x75,0x08,0x95,0x01,0x81,0x06,0xc0]
        return Data(body)
    }
    /// 标准 Boot Keyboard：8 字节报文 [修饰键, 保留, 6 个键码]。
    /// 只用来发方向键与 Enter，不声明 LED、不声明多媒体位。
    static let keyboardDescriptor = Data([
        0x05,0x01,0x09,0x06,0xa1,0x01,
        0x05,0x07,0x19,0xe0,0x29,0xe7,0x15,0x00,0x25,0x01,0x75,0x01,0x95,0x08,0x81,0x02,
        0x95,0x01,0x75,0x08,0x81,0x03,
        0x95,0x06,0x75,0x08,0x15,0x00,0x25,0x65,0x05,0x07,0x19,0x00,0x29,0x65,0x81,0x00,
        0xc0])

    /// 键盘按下报文；释放用 8 个 0。
    static func keyboardReport(key: UInt8) -> Data {
        Data([0x00, 0x00, key, 0x00, 0x00, 0x00, 0x00, 0x00])
    }
    static func keyboardRelease() -> Data { Data(repeating: 0, count: 8) }

    /// Consumer control, 1-byte array: none, Play, Pause, Play/Pause, Next, Previous, AC Search.
    private static let mediaDescriptor = Data([
        0x05,0x0c,0x09,0x01,0xa1,0x01,0x15,0x00,0x25,0x06,0x05,0x0c,
        0x0a,0x00,0x00,0x0a,0xb0,0x00,0x0a,0xb1,0x00,0x0a,0xcd,0x00,
        0x0a,0xb5,0x00,0x0a,0xb6,0x00,0x0a,0x9e,0x02,
        0x75,0x08,0x95,0x01,0x81,0x00,0xc0])
    /// Telephony, 1-byte array: none, Hook Switch, Flash, Drop, Mute, keypad 0–9 * #, keyboard delete.
    private static let telephonyDescriptor = Data([
        0x05,0x0b,0x09,0x07,0xa1,0x01,0x15,0x00,0x25,0x11,0x05,0x0b,
        0x09,0x00,0x09,0x20,0x09,0x21,0x09,0x26,0x09,0x2f,
        0x09,0xb0,0x09,0xb1,0x09,0xb2,0x09,0xb3,0x09,0xb4,0x09,0xb5,
        0x09,0xb6,0x09,0xb7,0x09,0xb8,0x09,0xb9,0x09,0xba,0x09,0xbb,
        0x05,0x07,0x09,0x2a,
        0x75,0x08,0x95,0x01,0x81,0x00,0xc0])
}
