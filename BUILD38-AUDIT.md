# Build 38 代码审查报告（审计，不含代码改动）

- 审查基线：分支 `build33/ducati-dpad`，HEAD `292a6ba`（代码等同 tag `build-37` / `e41df80`，其后仅文档提交）
- 审查时间：2026-12-12 夜
- 审查范围：`App/` 全部 Ducati 相关代码、`CarPlayInfo` / `CarPlayMediaSession` / `NativeReceiver` / `DucatiMySpinOutput` / `DucatiGridMapper` / 设置页、CI 工作流、许可与身份材料
- 结论：**发现 2 个 P0（安全）、9 个 P1（功能与可诊断性）、4 个 P2（文档与合规）；ChatGPT 提的 A1/A2/A3/A5/B/C1/C2 全部成立，C3 比它预想的更严重（私钥确实在 IPA 里）。**

---

## 0. 一句话结论

功能层面没有新的"致命 bug"，代码能稳定跑；真正需要先处理的是**安全边界**——MFi 私钥被打进了每一个 IPA，而 IPA 是要发给别人安装的。功能类问题集中在"日志说得比实际多"和"档位切换没有守卫"，都是可诊断性问题，不影响现有 C/D 档可用性。

---

## 1. P0：安全（建议 Build 38 第一优先）

### P0-1 MFi 私钥随 IPA 分发

`Payload/TDSCarKit.app/` 内实测存在三个文件：

```
certificate.p7b   607 B
leaf.cer          558 B
private.x963       97 B   ← 私钥
```

build 30–37 的 IPA 结构相同，也就是**每一个已经发出去的包都带着私钥**。任何拿到 IPA 的人解压即可提取。这不是"可能泄露"，是已经发生。

同源问题：`App/BundledIdentity/private.x963` 以明文提交在仓库里（虽然是私有仓库，但协作者、CI 日志、产物都能触达）。

建议（Build 38 只做第一步，不轮换身份）：

1. 构建时不再把 `BundledIdentity` 拷进 `.app`，改为首次启动从用户本地导入（文件选择器 / 一次性口令），落 Keychain；
2. 从仓库移除明文私钥，改用环境变量或 Actions Secret 注入；
3. 对已分发的 IPA 做一次风险评估结论（是否需要走 MFi 授权重置），**这一步必须人工拍板，代码决定不了**。

### P0-2 `private.x963` 与证书在 git 历史里

即使现在删掉文件，历史提交仍可检出。要么接受"历史里有"，要么在确认身份可由官方重新签发的条件下清理历史——同样属于人工决策。

---

## 2. P1：功能与可诊断性

| 编号 | 问题 | 证据 | 影响 |
|---|---|---|---|
| P1-1 | 默认档位不一致：设置页无值时显示 D「智能四向」，运行时 `KnobDirections.current` 无值时返回 `wheel` | `ReceiverViewController.swift:4137` `?? "smart"` vs `CarPlayInfo.swift:190` `?? "wheel"` | 全新安装用户看到 D，实际跑 C，会误判"智能四向没效果" |
| P1-2 | 日志语义超前：`摇杆 … → 键盘 52` 在 `pressHID` **之前**打印，且 `pressHID` 内释放报文的结果被 `_ =` 丢弃 | `NativeReceiver.swift:624`、`CarPlayMediaSession.swift:261-264` | 日志无法区分"本地未写入""写入成功""释放失败"，正是这轮 E 档判定要用的信息 |
| P1-3 | 会话中改档无任何守卫 | `ReceiverViewController.swift:4140` 只写 UserDefaults | 旧会话继续跑旧设备集合，用户以为已生效；A/B 档上一轮的无效数据就是这么来的 |
| P1-4 | 智能四向每次按键都做一次整帧分析 | `NativeReceiver.swift:593` → `DucatiGridMapper.analyze` | 按键路径上有分配与排序开销（帧 848×304，约 1000 个格子），连按时可能感知延迟 |
| P1-5 | `latest` 写入未加锁、读取加锁 | `DucatiMySpinOutput.swift:1002` 直接赋值；`gridLayout()` 用 `slotLock` 读 | 数据竞争（概率低，但属于未定义行为） |
| P1-6 | 多步 burst 无间隔；键盘按下后立即发释放（几乎 0 ms） | `NativeReceiver.swift:628-630`、`CarPlayMediaSession.swift:262-263` | 多步可能被合并；键盘按键可能过短被丢，**直接影响 E 档实验结果的可信度** |
| P1-7 | 未知键只记一次且跨会话不重置 | `DucatiMySpinOutput.swift:293` `unmappedHandlebarKeys` 从不清理 | `key=14` 后续再出现不会再有日志，诊断信息丢失 |
| P1-8 | A/B 档仍与 C/D/E 并列在主菜单 | `ReceiverViewController.swift:4131-4135`（菜单项） | 虽有「已证伪」字样，仍容易被当成可用模式 |
| P1-9 | 无 HID 单元测试；测试只在 `pull_request → main` 触发 | `.github/workflows/swift-checks.yml:4`；`Tests/` 下无 `knobReport` / `keyboardReport` 相关用例 | build 30–37 全部没有回归保护，"编译成功"不等于通过 |

### 补充：E 档设计上的一个取舍要在文档里说死

E 档把**五个键全部**送到新键盘设备，确认键不再走旋钮 select。好处是实验变量单一，坏处是若键盘设备被拒，连确认键一起失效。这是有意为之，但必须写进设置页说明，否则会被误判成"App 坏了"。

---

## 3. P2：文档与合规

| 编号 | 问题 | 证据 |
|---|---|---|
| P2-1 | `README1212.md` 头部仍写「当前版本 build 28（画质版）」 | 第 3 行 |
| P2-2 | `CHANGELOG-DUCATI.md` 未覆盖 build 30–37 | 检索无 `Build 3x` 记录 |
| P2-3 | 许可证头三种写法混用：`AGPL-3.0-only` 8 个、`GPL-3.0-or-later` 4 个、`AGPL-3.0-or-later` 1 个；根 `LICENSE` 是 AGPL-3.0 | `App/*.swift` 文件头 vs `LICENSE` |
| P2-4 | 项目文档里保留了车机 WiFi 密码历史值 | `README.md` / `docs/PROTOCOL-DUCATI.md`（密码本身是动态的，但仍建议脱敏） |

### 待人工确认（代码无法判断，不得猜测）

1. MFi 身份的授权来源与可用范围；
2. 许可证最终口径（AGPL 与 GPL 混用必须先定性）；
3. 对外分发资格：现有 unsigned IPA 不是正式安装包，Ad Hoc 需付费账号与设备 UDID，TestFlight 需 App Store Connect 与审核，App Store 不适用于私有 API；
4. 是否允许把 IPA 交给第三方。

---

## 4. Build 38 建议范围（不扩大改动）

**必做**

1. P0-1：身份材料移出 `.app`，改本地导入 + Keychain；仓库明文移除（不轮换身份）。
2. P1-1：统一默认值（建议运行时也用 `smart`，并把 `wheel` 作为回退项）。
3. P1-2：日志分四层——进入分支 / 通道不可用 / 本地写入成功 / 写入失败；释放报文失败单独可见。
4. P1-3：会话中改档时立即提示"需断开重连"，并提供一键"断开并重连"。
5. P1-5 + P1-6：`latest` 读写同锁；burst 与键盘按下-释放之间插入 20–30 ms 间隔。
6. P1-4：按帧缓存布局（同一帧只分析一次）。
7. P1-7：未知键每次会话首次出现都记录。
8. P1-8：A/B 折进「诊断（已证伪）」子页。
9. P1-9：把 HID 描述符与报文构造抽到可测模块，补 6 个用例（三种描述符 + 键盘按下/释放 + 方向映射）；CI 增加测试 job，build 分支也跑。

**只出方案、不动代码**

- 许可证口径、分发渠道评估、车友安装指南与回滚方案、隐私说明。

---

## 5. 本次审查没有做的事

- 没有改任何业务代码，build 37 的产物不受影响，仍可照常上车测试；仅顺手修正了 `README1212.md` 头部的版本行（原写 build 28），这一处属于 P2-1 的直接修正。
- 没有触碰 build 30、没有动 MFi 身份、没有合并 main；
- Build 38 的实现将另开分支 `build38/stability`，本报告先落在当前分支作为审计记录。