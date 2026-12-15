# BatteryMonitor

轻量、原生、开源的 macOS 2.4GHz 无线键鼠电量菜单栏工具（纯 Swift + AppKit + `IOKit.hid`，零第三方依赖）。

## 特性

- **极低系统占用**：无 WebView、无常驻 GPU 渲染循环；实测常驻内存远低于 50 MB，空闲 CPU ≈ 0%，GPU = 0%，熄屏/锁屏自动暂停轮询。
- **无需「输入监控」权限**：仅访问 2.4G 接收器的 Vendor-Defined HID 接口，不监听任何键鼠输入事件。
- **原生同步到 macOS「电池」桌面小组件**：通过 IOKit 系统配件电源表（免 root、免额外权限），直接将 2.4G / 有线键鼠电量与充电状态同步到苹果原生桌面「电池」小组件与控制中心（可在设置页一键开关）。
- **跨端隔空快传（原生拓展：AirDrop / 小米互联 / 鸿蒙星河 / 荣耀互联；实验性：vivo 互联 / OPPO 互联）**：
  - **单图标位无缝变形**：无需额外菜单栏图标；未添加/未显示外设时菜单栏静默展示极简静态小飞机，添加外设后自动切换为电量环；将文件或文件夹拖拽至菜单栏区域时，立即锁宽并经 Apple 弹簧动效平滑变形为「小飞机 + 浮动省略号波浪」等待态（纯 `isTemplate = true` 矢量模板渲染，自动适配深浅壁纸、退出即销毁所有动画，闲置 0% GPU/CPU）。
  - **分层毛玻璃快传浮窗**：悬停自动展开与主界面一致的毛玻璃浮窗——主行集中展示具备 macOS 原生系统共享拓展的 **AirDrop / 小米互联 / 鸿蒙星河 / 荣耀互联**；已安装且启用实验性本机互联通道时，下方独立分区展示标注「实验」徽标的 **vivo 互联 / OPPO 互联**（需目标桌面软件运行并已连接手机；OPPO 实验接口暂不支持文件夹）。移至任意目标松手直达发送，松手在菜单栏图标上则保持等待态，支持点击或按 `1`–`6` 发送（`Esc` 取消）。
  - **主页底部快传入口与设置管理**：主面板底部内置「隔空快传 · 选择文件」按钮，浏览选择文件后直接复用同一套菜单栏等待态与分层浮窗；设置页按原生拓展与「实验性」分组管理，支持总开关、六端独立开关与状态检测（未启用一键直达系统设置，未启动/未连设备一键唤起宿主应用）。
  - **严格零拷贝与零泄漏**：原生拓展仅传递原始 `file://` URL，vivo/OPPO 实验通道仅通过本机回环 HTTP（`127.0.0.1`）传递原始路径，均不读文件内容、不创建临时副本、零后台轮询；实测常驻进程 0 leaks。
- **原生 Apple / Stats 风格**：
  - 菜单栏单个图标位展示 1..N 台设备，纯黑白 `NSImage(isTemplate: true)` + **100% 透明背景**，自动随 macOS 浅色/深色壁纸切换。
  - 支持 3 种菜单栏排版（图标+环+百分比 / 上下双行紧凑 / 字母+环内数字）。
  - 点击弹出原生毛玻璃详情面板，支持多设备管理（单设备控制是否在菜单栏显示、移除断连缓存设备）与轻量历史电量曲线。
- **实时在线 / 充电 / 换电反馈与 `O(1)` 动态续航预估**：
  - 休眠与唤醒秒级响应（支持小米 `0x0A` 硬件中断推送、融圆 30s 本地接收器快检与零权限休眠唤醒探测）。
  - **动态耗电速度与剩余使用时长预估（`O(1)` 复杂度、零新增轮询）**：
    - 完全伴随电量实际变化更新（不新增轮询、电量未变时零额外计算）；首次有效掉电（`≥ 60s`）即刻给出初步预估，后续随数据增多通过自适应双敏感度 EWMA 越算越准（键盘开关背光等负载突变快速收敛）；
    - 检测到电量增幅 `≥ +3%` 自动判定已充电并清空旧耗电数据重新开始计算（忽略 `+1%～+2%` 轻微电压回弹）；启动时自动从本地持久化历史恢复；
    - 仅统计活跃在线时段，设备休眠或 Mac 息屏/睡眠后立即冻结剩余时长、不计入耗电；电量历史按 **24 小时 TTL + 48 点上限**、耗电模型按 **7 天无活跃 TTL** 自动清理，零磁盘日志。
  - 融圆三模键盘切换至 USB 有线充电时自动合并同一设备并秒级显示充电状态（弹窗打开时带柔和呼吸光环，关闭即销毁）。
  - 干电池鼠标换电（电量跳升 `≥ +15%`）自动重置历史、耗电模型与提醒，并播放一次性环形注满动效与系统通知。
- **三档原生低电量提醒**：电量降至 **20% / 10% / 5%** 时通过 macOS 通知中心各提醒一次，带 `+5%` 防抖滞回与跨档合并防刷屏，自动区分可充电设备（提示「充电」）与干电池设备（提示「更换电池」）。
- **插件化 2.4G 驱动架构**：内置 **Rongyuan（融圆）90 款 2.4G 接收器 + 105 款有线充电驱动** 与 **小米无线鼠标 4 Pro 驱动**，便于社区按协议新增更多外设。

## 已支持设备

| 驱动模块 | 覆盖范围 | 说明 |
| :--- | :--- | :--- |
| `RongyuanDriver` | **Akko Air 01** (`38EE:0004`) 及 **90 款融圆 2.4G 接收器**（Attack Shark、AJAZZ、EWEADN 等） | 自动识别同接收器下的键盘与鼠标槽位 |
| `RongyuanWiredDriver` | **Akko Air 01** (`38EE:0005`) 及 **105 款融圆有线键盘** | 切至 USB 有线档自动与 2.4G 设备合并并显示充电状态 |
| `XiaomiMouseDriver` | **小米无线鼠标 4 Pro** (`2717:50FC`, `XMWXMS04PYM`) | 精确 1% 干电池电量读取 + `0x0A` 休眠/唤醒硬件推送 |

## 安装与打包

### 直接下载（推荐）

前往 [GitHub Releases](https://github.com/MCGAgain/2.4G-Peripheral-Battery-Monitor/releases/latest) 下载最新的 `BatteryMonitor-*-arm64.dmg`，双击打开后把 `BatteryMonitor.app` 拖入 `Applications` 即可。

> **首次打开说明**：安装包使用 ad-hoc 本地签名（未付费 Apple Developer 公证）。若 macOS 提示“无法验证开发者”，在「系统设置 → 隐私与安全性」底部点击「仍要打开」即可。

### 从源码构建 `.dmg`

需要 macOS 13.0+ 与 Xcode Command Line Tools（Swift 5.9+）：

```bash
bash scripts/build-dmg.sh
```

打包产物位于 `dist/BatteryMonitor-*-arm64.dmg`，双击打开后拖入 `Applications` 即可。

### GitHub Actions 自动构建与发布 Release

仓库已内置 [CI](.github/workflows/ci.yml) 与 [Release](.github/workflows/release.yml) 工作流：
- 推送或提交 PR 到 `main` 时自动在 Apple Silicon macOS runner 上运行 `swift test` 并验证打包 `.dmg`。
- 推送版本标签即可自动构建签名 `.dmg`、生成 `.sha256` 校验文件并通过 GitHub CLI (`gh release create`) 发布 Release：

```bash
git tag v1.0.0
git push origin v1.0.0
```

### 命令行快速探测本机接收器

```bash
swift run BatteryMonitor --probe
```

## 贡献新的 2.4G 设备驱动

1. 在 `Sources/BatteryCore/Drivers/` 下新增一个遵循 `HIDBatteryDriver` 协议的驱动文件（只需实现 `matchCriteria`、`matches(_:)`、`poll(info:session:)`）。
2. 在 `Sources/BatteryCore/Drivers/DriverRegistry.swift` 的 `DriverRegistry.default` 中注册该驱动。
3. 在 `Tests/BatteryCoreTests/` 中补充报文解析单元测试，运行 `swift test` 确认全部通过后提交 PR。

## 开源协议

[MIT License](LICENSE)
