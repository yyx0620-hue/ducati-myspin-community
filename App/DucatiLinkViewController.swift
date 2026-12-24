//
//  DucatiLinkViewController.swift
//  Build40 · 杜卡迪 mySPIN 蓝牙直连唤醒面板（正常 App 入口，不依赖启动参数）
//
//  流程：
//   1. 打开面板，会话主动枚举 EA 配件并建立 EASession；
//   2. 按 mySPIN 握手时序发起 detect → init → WLAN 状态 → AP 连接请求；
//   3. 车机下发热点凭证后，面板展示 SSID / 频段 / 密码，提供复制与入网引导；
//   4. 用户在系统设置手动加入仪表 Wi-Fi，返回面板点“开始投屏”，衔接现有
//      DucatiMySpinOutput 投屏流程（TCP 7195 / UDP 8158 保持不变）。
//
//  失败只在本面板内提示阶段与错误；不影响主界面原有的手动加入 Wi-Fi 后投屏方式。
//  实车握手/唤醒尚未取得真机证据前，界面文案不宣称“必然唤醒成功”。
//

import UIKit

final class DucatiLinkViewController: UIViewController {

    /// 用户点“开始投屏”后回调；由主控制器接入现有启动 CarPlay 流程。
    var onStartProjection: (() -> Void)?

    private let link = DucatiLinkSession()

    private let statusLabel = UILabel()
    private let phaseLabel = UILabel()
    private let logView = UITextView()

    // MARK: 凭证卡片
    private let credentialCard = UIStackView()
    private let ssidLabel = UILabel()
    private let bandLabel = UILabel()
    private let passwordLabel = UILabel()
    private let copySSIDButton = UIButton(type: .system)
    private let copyPasswordButton = UIButton(type: .system)
    private let openSettingsButton = UIButton(type: .system)
    private let startProjectionButton = UIButton(type: .system)
    private let retryButton = UIButton(type: .system)

    private var credential: DucatiLinkCredential?
    private var logLines: [String] = []
    private static let maxLogLines = 4000

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGroupedBackground
        title = "蓝牙直连唤醒仪表 Wi-Fi"
        navigationItem.leftBarButtonItem = UIBarButtonItem(
            barButtonSystemItem: .close, target: self, action: #selector(closeTapped))

        buildUI()
        link.delegate = self
        startHandshake()
    }

    // MARK: - UI

    private func buildUI() {
        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)
        let content = UIStackView()
        content.axis = .vertical
        content.spacing = 16
        content.isLayoutMarginsRelativeArrangement = true
        content.layoutMargins = UIEdgeInsets(top: 16, left: 16, bottom: 24, right: 16)
        content.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(content)

        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
            content.topAnchor.constraint(equalTo: scroll.topAnchor),
            content.leadingAnchor.constraint(equalTo: scroll.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: scroll.trailingAnchor),
            content.bottomAnchor.constraint(equalTo: scroll.bottomAnchor),
            content.widthAnchor.constraint(equalTo: scroll.widthAnchor),
        ])

        // 阶段状态
        statusLabel.font = .preferredFont(forTextStyle: .headline)
        statusLabel.numberOfLines = 0
        phaseLabel.font = .preferredFont(forTextStyle: .subheadline)
        phaseLabel.textColor = .secondaryLabel
        phaseLabel.numberOfLines = 0
        let statusCard = cardStack(arranged: [statusLabel, phaseLabel])
        content.addArrangedSubview(statusCard)

        // 凭证卡片
        credentialCard.axis = .vertical
        credentialCard.spacing = 10
        credentialCard.isHidden = true
        ssidLabel.numberOfLines = 0
        bandLabel.numberOfLines = 0
        passwordLabel.numberOfLines = 0
        ssidLabel.font = .preferredFont(forTextStyle: .body)
        bandLabel.font = .preferredFont(forTextStyle: .footnote)
        bandLabel.textColor = .secondaryLabel
        passwordLabel.font = .monospacedSystemFont(ofSize: 16, weight: .semibold)

        let copyRow = UIStackView()
        copyRow.axis = .horizontal
        copyRow.spacing = 12
        copySSIDButton.configuration = .tinted()
        copySSIDButton.configuration?.title = "复制 Wi-Fi 名称"
        copyPasswordButton.configuration = .tinted()
        copyPasswordButton.configuration?.title = "复制密码"
        copySSIDButton.addAction(UIAction { [weak self] _ in self?.copySSID() }, for: .touchUpInside)
        copyPasswordButton.addAction(UIAction { [weak self] _ in self?.copyPassword() }, for: .touchUpInside)
        copyRow.addArrangedSubview(copySSIDButton)
        copyRow.addArrangedSubview(copyPasswordButton)

        openSettingsButton.configuration = .tinted()
        openSettingsButton.configuration?.title = "打开 Wi-Fi 设置"
        openSettingsButton.addAction(UIAction { _ in
            DucatiLinkWlanJoiner.openSettings()
        }, for: .touchUpInside)

        startProjectionButton.configuration = .filled()
        startProjectionButton.configuration?.title = "已连接 Wi-Fi，开始投屏"
        startProjectionButton.configuration?.cornerStyle = .large
        startProjectionButton.addAction(UIAction { [weak self] _ in self?.startProjectionTapped() }, for: .touchUpInside)

        credentialCard.addArrangedSubview(ssidLabel)
        credentialCard.addArrangedSubview(bandLabel)
        credentialCard.addArrangedSubview(passwordLabel)
        credentialCard.addArrangedSubview(copyRow)
        credentialCard.addArrangedSubview(openSettingsButton)
        credentialCard.addArrangedSubview(startProjectionButton)
        content.addArrangedSubview(credentialCard)

        // 日志
        logView.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        logView.isEditable = false
        logView.backgroundColor = .secondarySystemBackground
        logView.layer.cornerRadius = 12
        logView.textContainerInset = UIEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        logView.heightAnchor.constraint(equalToConstant: 260).isActive = true
        content.addArrangedSubview(cardStack(arranged: [logView]))

        retryButton.configuration = .tinted()
        retryButton.configuration?.title = "重新尝试直连"
        retryButton.addAction(UIAction { [weak self] _ in self?.startHandshake() }, for: .touchUpInside)
        content.addArrangedSubview(retryButton)
    }

    private func cardStack(arranged: [UIView]) -> UIStackView {
        let stack = UIStackView(arrangedSubviews: arranged)
        stack.axis = .vertical
        stack.spacing = 8
        stack.isLayoutMarginsRelativeArrangement = true
        stack.layoutMargins = UIEdgeInsets(top: 14, left: 14, bottom: 14, right: 14)
        stack.backgroundColor = .secondarySystemBackground
        stack.layer.cornerRadius = 16
        return stack
    }

    // MARK: - 动作

    private func startHandshake() {
        credential = nil
        credentialCard.isHidden = true
        appendLog("开始一次蓝牙直连握手……")
        link.start()
    }

    private func copySSID() {
        guard let credential else { return }
        DucatiLinkWlanJoiner.copySSID(credential.ssid)
        appendLog("已复制 Wi-Fi 名称。")
    }

    private func copyPassword() {
        guard let credential else { return }
        DucatiLinkWlanJoiner.copyPassword(credential.password)
        appendLog("已复制 Wi-Fi 密码。")
    }

    private func startProjectionTapped() {
        let callback = onStartProjection
        dismiss(animated: true) {
            callback?()
        }
    }

    @objc private func closeTapped() {
        link.stop()
        dismiss(animated: true)
    }

    // MARK: - 日志与状态

    private func appendLog(_ line: String) {
        logLines.append(line)
        if logLines.count > Self.maxLogLines {
            logLines.removeFirst(logLines.count - Self.maxLogLines)
        }
        logView.text = logLines.joined(separator: "\n")
        logView.scrollToBottom()
    }

    private func showCredential(_ credential: DucatiLinkCredential) {
        self.credential = credential
        ssidLabel.text = "Wi-Fi 名称：\(credential.ssid)"
        bandLabel.text = credential.frequencyBand.isEmpty ? "频段：未知" : "频段：\(credential.frequencyBand)"
        passwordLabel.text = "密码：\(credential.password)"
        credentialCard.isHidden = false
    }

    private func applyPhase(_ phase: DucatiLinkPhase) {
        phaseLabel.text = "当前阶段：\(phase.rawValue)"
        switch phase {
        case .accessoryNotFound:
            statusLabel.text = "未发现已配对的仪表蓝牙"
            appendLog("未发现宣告 mySPIN 协议的 EA 配件。请确认手机已在系统设置里与仪表蓝牙配对，且未先启动官方 Ducati Connect。")
        case .protocolMismatch:
            statusLabel.text = "仪表协议不匹配"
            appendLog("已连接配件的协议字符串与候选 mySPIN 协议不一致。")
        case .opening, .open, .awaitingDetect, .awaitingInit, .awaitingWlanState, .awaitingApCredential:
            statusLabel.text = "正在通过蓝牙与仪表握手"
        case .credentialReady:
            statusLabel.text = "已取得仪表 Wi-Fi 凭证"
            appendLog("请在系统 Wi-Fi 列表选择上面的热点并输入密码；入网后返回本界面点“开始投屏”。")
        case .failed:
            statusLabel.text = "直连失败，请查看下方日志"
        case .closed:
            statusLabel.text = "会话已关闭"
        case .idle:
            statusLabel.text = "空闲"
        }
    }
}

// MARK: - DucatiLinkSessionDelegate

extension DucatiLinkViewController: DucatiLinkSessionDelegate {

    func linkSession(_ session: DucatiLinkSession, phaseChanged phase: DucatiLinkPhase) {
        applyPhase(phase)
    }

    func linkSession(_ session: DucatiLinkSession, log line: String) {
        appendLog(line)
    }

    func linkSession(_ session: DucatiLinkSession, didReceiveCredential credential: DucatiLinkCredential) {
        showCredential(credential)
    }
}

private extension UITextView {
    func scrollToBottom() {
        guard text.count > 0 else { return }
        let end = NSRange(location: text.count - 1, length: 1)
        scrollRangeToVisible(end)
    }
}
