# Ducati Direct Connect Probe — Phase 1 Implementation Task

## Assignment

Build a **standalone, diagnostic-only iOS Bluetooth probe** for the Ducati MTS V4 project. This is Phase 1 only: discover and classify what iOS can see, and test only connection mechanisms that are genuinely supported by public iOS APIs. The goal is to establish whether CarWithin can discover the Ducati device and open a usable application-level channel without launching Ducati Connect.

This task is authorized on branch `diag/ducati-direct-connect-probe` only.

## Absolute safety boundaries

- Do not modify, merge, cherry-pick into, or rebase onto `main`, `stable/build-30`, Build30–37, or any release/stable branch.
- Do not change existing CarPlay projection, mySPIN TCP 7195, handlebar input, HID, MFi identity, signing, entitlements, or production configuration except the minimum app permission text/config needed for this isolated diagnostic target.
- Do not include, copy, generate, expose, or commit any MFi private keys, certificates, provisioning profiles, personal data, Wi-Fi passwords, or pairing secrets.
- Do not send any Bluetooth protocol payloads intended to wake the motorcycle Wi-Fi in Phase 1.
- Do not implement guessed RFCOMM APIs, private APIs, jailbreak-only behavior, or claim that ExternalAccessory is a generic RFCOMM socket.
- Do not claim success based on seeing the Ducati name in iOS Settings. App-level discovery and an actual data channel must be separately evidenced.
- No new IPA distribution, no TestFlight/release, no installation or overwrite of the user's existing app.
- Keep all changes on this branch. Do not push to any other branch.

## Required investigation and implementation

### A. Inspect the current project before coding

Read and summarize the current app architecture, deployment target, project file/build system, existing Bluetooth code and permission strings. In particular inspect:
- `App/BLEBootstrap.swift` (existing code makes the iPhone act as a BLE peripheral; do not mistake it for a Ducati central/client).
- `App/ReceiverViewController.swift` and any existing BLE scan client code (e.g. ANT/BMS/ThinkerRide paths; reuse only generic safe patterns).
- `App/Info.plist`
- `App/TDSCarKit.entitlements`
- `App/DirectAccessoryTransport.h/.m` (local iAP2/CoreAccessories diagnostic; not Ducati RFCOMM).
- Existing project/workspace and app entry point.

Report the actual project structure and target before changing files. Do not assume paths or build settings.

### B. Implement foreground CoreBluetooth discovery

Add a separate, clearly labelled diagnostic screen/module, not mixed into production projection behavior.

Requirements:
- Use public `CoreBluetooth` APIs: `CBCentralManager`, `scanForPeripherals`, `CBPeripheral`, delegates.
- Wait until Bluetooth state is powered on before scanning.
- Start with an unfiltered foreground scan (`withServices: nil`) so unknown advertised service UUIDs are not filtered out.
- Provide Start Scan / Stop Scan / Connect / Disconnect controls.
- Show discovered peripheral local name (if provided), identifier UUID, RSSI, advertised service UUIDs, connectability/advertisement fields when available, discovery timestamp, and connection state.
- Deduplicate by peripheral identifier while updating latest RSSI/time.
- On user-selected Connect, call the public CoreBluetooth connection API and report didConnect / didFailToConnect / didDisconnect accurately.
- After connection, discover services and characteristics only if the peripheral supports GATT; enumerate UUIDs and properties. Do not write to characteristics or enable notifications in Phase 1.
- Clearly distinguish: Bluetooth powered off, unauthorized, unsupported, scanning, no advertisements seen, peripheral discovered, connection pending, connected, GATT discovery result, connection failure, disconnected.
- Include a bounded scan duration or an explicit Stop control; avoid infinite background scanning.
- Do not hardcode an assumed Ducati BLE service UUID. The Android RFCOMM UUID below is not a BLE GATT service UUID.

### C. Add ExternalAccessory visibility diagnostics

Use only public `ExternalAccessory` APIs:
- Register local connect/disconnect notifications.
- Snapshot `EAAccessoryManager.shared().connectedAccessories`.
- For each visible accessory, log/display name, manufacturer, model, connection ID, connected state, and `protocolStrings`.
- Do not attempt an `EASession` unless a real connected accessory exposes a protocol string and there is a legitimate, verified protocol to use.
- Explain in UI/report that ExternalAccessory is for supported MFi accessories and is not a generic way to open arbitrary Bluetooth RFCOMM sockets.
- The system Bluetooth picker is optional; do not imply that picker success means the app can exchange Ducati application data.

### D. Logging and evidence

Provide an exportable, redacted diagnostic log (plain text or JSON) with:
- App version/build, iOS version, device model if available.
- Bluetooth authorization and manager state.
- Scan start/stop timestamps.
- Every discovered advertisement's relevant fields and RSSI.
- User connection attempts and delegate outcomes/errors.
- GATT service/characteristic UUIDs and properties, if any.
- ExternalAccessory snapshots and protocol strings.
- Explicit labels for unavailable/inaccessible information.

Do not log stable personal identifiers unnecessarily. Offer a clear-log action. No network upload.

### E. Technical truth that must be preserved

- `CBCentralManager` scans for BLE peripherals advertising GATT services; it does not provide a general scan/connect API for arbitrary classic Bluetooth RFCOMM devices.
- A device appearing in iOS Settings does not prove that a third-party app can see it through CoreBluetooth or open its data channel.
- `ExternalAccessory` is for MFi accessories and manufacturer-authorized protocols; it is not a generic RFCOMM socket.
- The Ducati Android APK research previously identified RFCOMM service name `MySpinBluetooth` and UUID `31FD954E-8138-4367-A201-0276B9716FB1`. Treat these strictly as Android RFCOMM clues, not BLE UUIDs and not proof of the iOS app's implementation.
- If the Ducati is only discoverable through classic Bluetooth and neither public CoreBluetooth nor an authorized ExternalAccessory protocol exposes the required channel, report that as an API/platform limitation and stop. Do not fabricate a workaround.

## UI wording

Use Chinese labels:
- 蓝牙状态
- 开始扫描 / 停止扫描
- 已发现设备
- 连接 / 断开
- GATT 服务与特征
- ExternalAccessory 配件
- 导出诊断日志

The screen must clearly say: “本工具第一阶段只检测和连接，不发送 Wi-Fi 唤醒指令。”

## Build and verification

- Build the diagnostic target/scheme only, using the repository's actual available build configuration.
- Run unit tests or static checks where available.
- Do not install on, replace, or modify the user's existing app.
- If no Apple signing credentials/device are available, report that limitation; do not invent a successful device build.
- Provide exact changed-file list, build command/result, test result, screenshots if available, and known limitations.

## Deliverables

1. Working Phase 1 diagnostic screen/module.
2. Redacted sample log format and one simulated/sample log only if clearly labelled as simulated.
3. `DUCATI-PROBE-PHASE1-REPORT.md` describing architecture, what was implemented, what was tested, what was not testable, and evidence.
4. A commit on `diag/ducati-direct-connect-probe` only.
5. Do not merge or create a release IPA.

## Acceptance criteria

- The app accurately reports CoreBluetooth state and scans in the foreground.
- It lists discovered BLE peripherals and their available advertisement data.
- It can attempt a user-initiated connection to a discovered BLE peripheral and reports the real delegate result.
- It enumerates GATT services/characteristics without writing to them.
- It reports ExternalAccessory visibility and protocol strings accurately.
- It exports a redacted diagnostic log.
- It never equates Settings visibility with app-level connectivity.
- It never claims classic RFCOMM support through CoreBluetooth or ExternalAccessory without evidence.
- No production projection, Build30–37, signing, identity, or stable branch changes.

## Return instructions

When finished, report the branch name and commit SHA, list every changed file, include the build/test output, and summarize the exact real-world test the user should perform. Stop after Phase 1; wait for review before any Wi-Fi wake protocol work.
