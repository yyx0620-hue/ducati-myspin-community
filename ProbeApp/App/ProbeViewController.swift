//
//  DucatiProbeViewController.swift
//  独立 App：只有一个蓝牙诊断界面，不依赖原投屏工程
//
//  Bundle ID 与旧版 Ducati MTS Connect 完全不同，可并存安装。
//

import UIKit

final class ProbeViewController: UIViewController {

    private let probe = DucatiBluetoothProbe()

    private let statusLabel = UILabel()
    private let bannerLabel = UILabel()
    private let tableView = UITableView(frame: .zero, style: .insetGrouped)
    private let logView = UITextView()
    private let scanButton = UIButton(type: .system)
    private let stopButton = UIButton(type: .system)
    private let exportButton = UIButton(type: .system)
    private let clearButton = UIButton(type: .system)

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGroupedBackground
        title = "杜卡迪蓝牙探针"
        buildUI()

        probe.onChange = { [weak self] in
            self?.refresh()
        }
        probe.onLog = { [weak self] line in
            self?.appendLog(line)
        }
        probe.start()
        refresh()
    }

    // MARK: - UI

    private func buildUI() {
        statusLabel.font = .preferredFont(forTextStyle: .subheadline)
        statusLabel.numberOfLines = 0
        statusLabel.textColor = .secondaryLabel

        bannerLabel.text = "本工具第一阶段只检测和连接，不发送 Wi-Fi 唤醒指令。"
        bannerLabel.font = .preferredFont(forTextStyle: .footnote)
        bannerLabel.numberOfLines = 0
        bannerLabel.textColor = .systemOrange

        for (button, title) in [(scanButton, "开始扫描"), (stopButton, "停止扫描"),
                                (exportButton, "导出诊断日志"), (clearButton, "清空")] {
            button.setTitle(title, for: .normal)
            button.titleLabel?.font = .preferredFont(forTextStyle: .subheadline)
            button.layer.cornerRadius = 8
            button.backgroundColor = .secondarySystemBackground
            button.heightAnchor.constraint(equalToConstant: 36).isActive = true
        }
        scanButton.addTarget(self, action: #selector(tapScan), for: .touchUpInside)
        stopButton.addTarget(self, action: #selector(tapStop), for: .touchUpInside)
        exportButton.addTarget(self, action: #selector(tapExport), for: .touchUpInside)
        clearButton.addTarget(self, action: #selector(tapClear), for: .touchUpInside)

        tableView.dataSource = self
        tableView.delegate = self
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "cell")

        logView.isEditable = false
        logView.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        logView.backgroundColor = .secondarySystemBackground
        logView.layer.cornerRadius = 8
        logView.textContainerInset = UIEdgeInsets(top: 8, left: 8, bottom: 8, right: 8)

        let buttons = UIStackView(arrangedSubviews: [scanButton, stopButton])
        buttons.axis = .horizontal
        buttons.spacing = 8
        buttons.distribution = .fillEqually

        let buttons2 = UIStackView(arrangedSubviews: [exportButton, clearButton])
        buttons2.axis = .horizontal
        buttons2.spacing = 8
        buttons2.distribution = .fillEqually

        let header = UIStackView(arrangedSubviews: [statusLabel, bannerLabel, buttons, buttons2])
        header.axis = .vertical
        header.spacing = 8
        header.translatesAutoresizingMaskIntoConstraints = false

        tableView.translatesAutoresizingMaskIntoConstraints = false
        logView.translatesAutoresizingMaskIntoConstraints = false

        let logTitle = UILabel()
        logTitle.text = "诊断日志"
        logTitle.font = .preferredFont(forTextStyle: .headline)
        logTitle.translatesAutoresizingMaskIntoConstraints = false

        view.addSubview(header)
        view.addSubview(tableView)
        view.addSubview(logTitle)
        view.addSubview(logView)

        let guide = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: guide.topAnchor, constant: 12),
            header.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 16),
            header.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -16),

            tableView.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 12),
            tableView.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: guide.trailingAnchor),
            tableView.heightAnchor.constraint(equalTo: guide.heightAnchor, multiplier: 0.5),

            logTitle.topAnchor.constraint(equalTo: tableView.bottomAnchor, constant: 8),
            logTitle.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 20),

            logView.topAnchor.constraint(equalTo: logTitle.bottomAnchor, constant: 4),
            logView.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 16),
            logView.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -16),
            logView.bottomAnchor.constraint(equalTo: guide.bottomAnchor, constant: -8)
        ])
    }

    // MARK: - 刷新

    private func refresh() {
        statusLabel.text = probe.statusText
        scanButton.isEnabled = !probe.isScanning
        stopButton.isEnabled = probe.isScanning
        tableView.reloadData()
    }

    private var visibleLogLines = 0

    private func appendLog(_ line: String) {
        // 引擎内部日志上限 4000 行；界面这层同样要有上限，否则 UITextView 的
        // 文本存储会一直增长（长时间扫描后表现为内存上涨与滚动卡顿）。
        if visibleLogLines >= 600 {
            let tail = probe.logLines.suffix(600).joined(separator: "\n")
            logView.text = tail
            visibleLogLines = 600
        } else {
            logView.text = (logView.text ?? "") + (logView.text?.isEmpty == false ? "\n" : "") + line
            visibleLogLines += 1
        }
        if let end = logView.text?.count, end > 0 {
            let range = NSRange(location: max(0, end - 1), length: 1)
            logView.scrollRangeToVisible(range)
        }
    }

    // MARK: - 动作

    @objc private func tapScan() { probe.startScan() }

    @objc private func tapStop() { probe.stopScan() }

    @objc private func tapClear() {
        probe.clearLog()
        logView.text = ""
        visibleLogLines = 0
    }

    @objc private func tapExport() {
        let text = probe.exportLog()
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("ducati-probe-\(Int(Date().timeIntervalSince1970)).txt")
        do {
            try text.write(to: url, atomically: true, encoding: .utf8)
        } catch {
            let alert = UIAlertController(title: "导出失败",
                                          message: error.localizedDescription,
                                          preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "好", style: .default))
            present(alert, animated: true)
            return
        }
        let share = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        if let popover = share.popoverPresentationController {
            popover.sourceView = exportButton
            popover.sourceRect = exportButton.bounds
        }
        present(share, animated: true)
    }
}

// MARK: - Table

extension ProbeViewController: UITableViewDataSource, UITableViewDelegate {

    private enum Section: Int, CaseIterable {
        case devices
        case accessories
    }

    func numberOfSections(in tableView: UITableView) -> Int { Section.allCases.count }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch Section(rawValue: section) {
        case .devices: return max(probe.devices.count, 1)
        case .accessories: return max(probe.accessories.count, 1)
        default: return 0
        }
    }

    func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        switch Section(rawValue: section) {
        case .devices: return "已发现设备（\(probe.devices.count)）"
        case .accessories: return "ExternalAccessory 配件（\(probe.accessories.count)）"
        default: return nil
        }
    }

    func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        if Section(rawValue: section) == .accessories {
            return "ExternalAccessory 只对 MFi 认证配件开放，不是通用 RFCOMM 通道。系统蓝牙列表里能看到车机，不代表本 App 能交换数据。"
        }
        return nil
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "cell", for: indexPath)
        var config = UIListContentConfiguration.subtitleCell()
        config.textProperties.numberOfLines = 0
        config.secondaryTextProperties.numberOfLines = 0
        config.secondaryTextProperties.font = .monospacedSystemFont(ofSize: 10, weight: .regular)

        switch Section(rawValue: indexPath.section) {
        case .devices:
            if probe.devices.isEmpty {
                config.text = "暂无"
                config.secondaryText = "点“开始扫描”，并确认蓝牙已开启、已授权。"
                cell.selectionStyle = .none
            } else {
                let device = probe.devices[indexPath.row]
                config.text = (device.localName ?? "未命名") + " · " + device.connectionState
                var lines = ["ID \(device.identifier.uuidString)",
                             "RSSI \(device.rssi) dBm · 广播 \(device.advertisementCount) 次"]
                if !device.serviceUUIDs.isEmpty { lines.append("服务 " + device.serviceUUIDs.joined(separator: ", ")) }
                if let m = device.manufacturerData { lines.append("厂商数据 " + m) }
                if let t = device.txPower { lines.append("发射功率 " + t) }
                if let c = device.connectable { lines.append(c) }
                if !device.gattLines.isEmpty { lines.append(contentsOf: device.gattLines) }
                config.secondaryText = lines.joined(separator: "\n")
                cell.selectionStyle = .default
            }
        case .accessories:
            if probe.accessories.isEmpty {
                config.text = "暂无可见配件"
                config.secondaryText = "没有配件时该项为空是正常结果，不是错误。"
                cell.selectionStyle = .none
            } else {
                let item = probe.accessories[indexPath.row]
                config.text = item.name + (item.isConnected ? " · 已连接" : " · 未连接")
                config.secondaryText = ["厂商 " + item.manufacturer,
                                       "型号 " + item.model,
                                       "连接 ID \(item.connectionID)",
                                       "协议 " + (item.protocolStrings.isEmpty ? "无" : item.protocolStrings.joined(separator: ", "))].joined(separator: "\n")
                cell.selectionStyle = .none
            }
        default:
            break
        }
        cell.contentConfiguration = config
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard Section(rawValue: indexPath.section) == .devices, !probe.devices.isEmpty else { return }
        let device = probe.devices[indexPath.row]
        let sheet = UIAlertController(title: device.localName ?? "未命名", message: device.identifier.uuidString, preferredStyle: .actionSheet)
        sheet.addAction(UIAlertAction(title: "连接", style: .default) { [weak self] _ in
            self?.probe.connect(device.identifier)
        })
        sheet.addAction(UIAlertAction(title: "断开", style: .destructive) { [weak self] _ in
            self?.probe.disconnect(device.identifier)
        })
        sheet.addAction(UIAlertAction(title: "取消", style: .cancel))
        if let popover = sheet.popoverPresentationController {
            popover.sourceView = tableView
            popover.sourceRect = tableView.rectForRow(at: indexPath)
        }
        present(sheet, animated: true)
    }
}
