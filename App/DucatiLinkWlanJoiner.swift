//
//  DucatiLinkWlanJoiner.swift
//  Build40 · 仪表 Wi-Fi 入网引导（手动兜底 + 可选自动加入）
//
//  边界（Issue #3 §5 / BUILD39-DIRECT-LINK-DESIGN.md §4.2 / BUILD40-DIRECT-LINK.md）：
//  - 自动加入依赖 NEHotspotConfiguration 与 com.apple.developer.networking.HotspotConfiguration
//    能力项；免费个人签名侧载通常拿不到这个 entitlement，失败时必须退回手动路径。
//  - 不在日志/界面里重复明文展示密码；只在用户点「复制密码」时一次性拷贝到剪贴板。
//  - 本阶段不修改任何现有投屏连接参数：入网后仍由现有 DucatiMySpinOutput 连 192.168.10.2:7195。
//

import Foundation
import NetworkExtension
import UIKit

enum DucatiLinkJoinResult {
    /// 已（或正在）加入仪表热点。
    case joined
    /// 未能自动加入，给出可操作的手动说明。
    case manualRequired(message: String)
}

enum DucatiLinkWlanJoiner {

    /// 自动加入是否在「工程配置层面」声明过 HotspotConfiguration 能力。
    /// entitlement 是签名/打包期属性，运行时无法可靠读取；这里只反映工程
    /// entitlements 文件是否包含该键，不代表侧载描述文件一定授予了它。
    static var declaresHotspotEntitlement: Bool {
        guard let entries = Bundle.main.infoDictionary else { return false }
        // entitlement 不会出现在 Info.plist；保留接口供后续在工程侧核对。
        return entries["com.apple.developer.networking.HotspotConfiguration"] as? Bool == true
    }

    /// 尝试自动加入。失败时返回 manualRequired，由界面走手动引导。
    static func applyAutomatic(credential: DucatiLinkCredential,
                               completion: @escaping (DucatiLinkJoinResult) -> Void) {
        let ssid = credential.ssid.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !ssid.isEmpty else {
            completion(.manualRequired(message: "仪表未返回有效的热点名称。"))
            return
        }

        let configuration: NEHotspotConfiguration
        if credential.password.isEmpty {
            configuration = NEHotspotConfiguration(ssid: ssid)
        } else {
            configuration = NEHotspotConfiguration(ssid: ssid, passphrase: credential.password, isWEP: false)
        }
        // 保持配置，避免重启后掉线。
        configuration.joinOnce = false

        NEHotspotConfigurationManager.shared.apply(configuration) { error in
            DispatchQueue.main.async {
                guard let error else {
                    completion(.joined)
                    return
                }
                let ns = error as NSError
                completion(.manualRequired(message: manualMessage(for: ns)))
            }
        }
    }

    /// 手动路径：把 SSID / 密码交给界面，由用户在系统设置里加入。
    static func manualSteps(for credential: DucatiLinkCredential) -> [String] {
        [
            "1. 打开「设置 → Wi-Fi」，在列表里选择热点 \(credential.ssid)。",
            "2. 粘贴密码（点「复制密码」后到密码框长按粘贴）。",
            "3. 连上仪表热点后，返回本 App 开始投屏；现有投屏地址仍为 192.168.10.2:7195。",
        ]
    }

    /// 复制 SSID 到剪贴板。
    static func copySSID(_ ssid: String) {
        UIPasteboard.general.string = ssid
    }

    /// 复制密码到剪贴板（一次性，不落日志）。
    static func copyPassword(_ password: String) {
        UIPasteboard.general.string = password
    }

    /// 打开系统 Wi-Fi 设置（iOS 版本兼容：URL scheme 不可用时退回设置首页）。
    static func openSettings() {
        let candidates = [
            UIApplication.openSettingsURLString,
            "App-prefs:WIFI",
        ]
        for urlString in candidates {
            guard let url = URL(string: urlString), UIApplication.shared.canOpenURL(url) else { continue }
            UIApplication.shared.open(url)
            return
        }
    }

    private static func manualMessage(for error: NSError) -> String {
        if error.domain == NEHotspotConfigurationErrorDomain,
           let code = NEHotspotConfigurationError(rawValue: error.code) {
            switch code {
            case .alreadyAssociated:
                return "已在该热点上。"
            case .userDenied:
                return "已拒绝自动加入，可在系统设置手动连接仪表热点。"
            case .invalidSSIDPrefix:
                return "热点名称前缀无效，请核对仪表下发的 SSID。"
            case .invalid, .invalidSSID, .invalidWPAPassphrase, .invalidWEPPassphrase,
                 .invalidEAPSettings, .invalidHS20Settings, .invalidHS20DomainName:
                return "Wi-Fi 配置无效，请核对热点名称与密码。"
            case .internal, .pending, .systemConfiguration, .unknown,
                 .joinOnceNotSupported, .applicationIsNotInForeground:
                return error.localizedDescription
            default:
                return error.localizedDescription
            }
        }
        return error.localizedDescription
    }
}
