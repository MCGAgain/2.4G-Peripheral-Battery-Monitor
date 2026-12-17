# BatteryMonitor

在 macOS 菜单栏查看 2.4 GHz 无线键盘和鼠标的电量、连接状态与充电状态。无需授予「输入监控」权限。

[下载最新版](https://github.com/MCGAgain/2.4G-Peripheral-Battery-Monitor/releases/latest) · 预编译安装包适用于搭载 Apple 芯片、运行 macOS 13 或更高版本的 Mac。

## 设备兼容性

| 设备 | 连接方式 | USB ID（VID:PID） |
| --- | --- | --- |
| Akko Air 01 | 2.4 GHz 接收器 | `38EE:0004` |
| Akko Air 01 | USB 有线充电 | `38EE:0005` |
| 小米无线鼠标 4 Pro（XMWXMS04PYM） | 2.4 GHz 接收器 | `2717:50FC` |

其他采用融圆（Rongyuan）方案的键鼠，可在 Mac 的「系统信息 → USB」中查看厂商 ID 和产品 ID，对照[接收器列表](Sources/BatteryCore/Drivers/RongyuanDriver.swift)或[有线键盘列表](Sources/BatteryCore/Drivers/RongyuanWiredDriver.swift)确认兼容性。

## 安装

1. 打开下载的 `BatteryMonitor-*-arm64.dmg`，将 `BatteryMonitor.app` 拖入「应用程序」。
2. 启动 BatteryMonitor，接入兼容的 USB 接收器，点击菜单栏图标查看设备详情。

安装包采用本地签名，未经 Apple 公证。若首次启动时 macOS 提示无法验证开发者，请确认下载来源后，前往「系统设置 → 隐私与安全性」点击「仍要打开」。

## 主要功能

- **多设备显示**：选择在菜单栏显示的键鼠，也可将电量同步到 macOS「电池」小组件。
- **续航估算**：查看电量走势和每日活跃时长，分别估算连续使用和日常使用时的剩余续航。
- **低电量提醒**：电量降至 20%、10% 和 5% 时，通过通知中心提醒充电或更换电池。
- **隔空快传**：将文件或文件夹拖到菜单栏图标，选择 AirDrop、小米互联、鸿蒙星河或荣耀互联发送。

vivo 互联和 OPPO 互联为实验性快传功能，需先启动对应的 Mac 客户端并连接手机。OPPO 互联暂不支持发送文件夹。

## 从源码构建

安装 Xcode 命令行工具（Swift 5.9 或更高版本），在仓库根目录运行：

```bash
swift run BatteryMonitor --probe  # 探测本机接收器
swift test                        # 运行单元测试
bash scripts/build-dmg.sh         # 运行测试并生成 arm64 安装包
```

安装包输出到 `dist/`。如需添加设备支持，请在 [Drivers](Sources/BatteryCore/Drivers/) 中实现 `HIDBatteryDriver`，在 [DriverRegistry.default](Sources/BatteryCore/Drivers/DriverRegistry.swift) 中注册，并补充[报文解析测试](Tests/BatteryCoreTests/)。

## 许可证

[MIT](LICENSE)
