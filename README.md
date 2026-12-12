# BatteryMonitor

轻量、原生、开源的 macOS 2.4GHz 无线键鼠电量菜单栏工具（纯 Swift + AppKit + `IOKit.hid`，零第三方依赖）。

## 特性

- **极低系统占用**：无 WebView、无常驻 GPU 渲染循环；实测常驻内存远低于 50 MB，空闲 CPU ≈ 0%，GPU = 0%，熄屏/锁屏自动暂停轮询。
- **无需「输入监控」权限**：仅访问 2.4G 接收器的 Vendor-Defined HID 接口，不监听任何键鼠输入事件。
- **原生 Apple / Stats 风格**：
  - 菜单栏单个图标位展示 1..N 台设备，纯黑白 `NSImage(isTemplate: true)` + **100% 透明背景**，自动随 macOS 浅色/深色壁纸切换。
  - 支持 3 种菜单栏排版（图标+环+百分比 / 上下双行紧凑 / 字母+环内数字）。
  - 点击弹出原生毛玻璃详情面板，支持多设备管理（单设备控制是否在菜单栏显示、移除断连缓存设备）与轻量历史电量曲线。
- **三档原生低电量提醒**：电量降至 **20% / 10% / 5%** 时通过 macOS 通知中心各提醒一次，带 `+5%` 防抖滞回与跨档合并防刷屏，自动区分可充电设备（提示「充电」）与干电池设备（提示「更换电池」）。
- **插件化 2.4G 驱动架构**：内置 **Rongyuan（融圆）80+ 2.4G 接收器通用驱动** 与 **小米无线鼠标 4 Pro 驱动**，便于社区按协议新增更多外设。

## 已支持设备

| 驱动模块 | 覆盖范围 | 说明 |
| :--- | :--- | :--- |
| `RongyuanDriver` | **Akko Air 01** (`38EE:0004`) 及 **80+ 款融圆 2.4G 接收器**（Attack Shark、AJAZZ、EWEADN 等） | 自动识别同接收器下的键盘与鼠标槽位 |
| `XiaomiMouseDriver` | **小米无线鼠标 4 Pro** (`2717:50FC`, `XMWXMS04PYM`) | 精确 1% 干电池电量读取 |

## 安装与打包

### 直接下载（推荐）

前往 [GitHub Releases](https://github.com/MCGAgain/2.4G-Peripheral-Battery-Monitor/releases/latest) 下载最新的 `BatteryMonitor-*-arm64.dmg`，双击打开后把 `BatteryMonitor.app` 拖入 `Applications` 即可。

> **首次打开说明**：安装包使用 ad-hoc 本地签名（未付费 Apple Developer 公证）。若 macOS 提示“无法验证开发者”，在「系统设置 → 隐私与安全性」底部点击「仍要打开」即可。

### 从源码构建 `.dmg`

需要 macOS 13.0+ 与 Xcode Command Line Tools（Swift 5.9+）：

```bash
bash scripts/build-dmg.sh
```

打包产物位于 `dist/BatteryMonitor-1.0.0-arm64.dmg`，双击打开后拖入 `Applications` 即可。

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
