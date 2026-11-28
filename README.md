# MacTouch Pro 🖐️✨

**macOS 外接触摸屏全手势驱动 + 蓝牙键盘触控板原生引擎 + 2x Retina HiDPI 高清渲染（一体化开源方案）**  
*All-in-One External Touchscreen Driver, Bluetooth Keyboard Trackpad Engine, Full Magic Trackpad Gestures & 2x Retina HiDPI Scaler for macOS (Apple Silicon & Intel)*

[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)
[![Version: v3.5.0](https://img.shields.io/badge/Version-v3.5.0-blue.svg)](https://github.com/lion8606/MacTouch-Pro/releases)
[![Platform: macOS 13+](https://img.shields.io/badge/macOS-13.0%2B%20(Ventura%20%E2%86%92%20Sequoia)-success.svg)](https://github.com/lion8606/MacTouch-Pro/releases)
[![Arch: Universal](https://img.shields.io/badge/Arch-Universal%20(Apple%20Silicon%20%2B%20Intel)-orange.svg)](https://github.com/lion8606/MacTouch-Pro/releases)

---

## 为什么做 MacTouch Pro？

macOS 天生没有为外接 USB 多点触摸屏（便携屏、桌面副屏、Mac mini 无头工控屏）以及部分仅上报原始 Digitizer 触控报文的第三方平板蓝牙键盘触控板（如 `SMARTDEVIL` / Hailuck 方案）提供可用驱动；同时在 Apple Silicon 芯片上默认屏蔽了 1080p / 2K 外接显示器的 **2x Retina HiDPI** 高清渲染，导致字体发虚、点击小按钮极易误触、点输入框乱弹虚拟键盘。

**MacTouch Pro** 将纯用户态零内核扩展（Zero-Kext）的 HID 多点触控引擎、**独立高优先级蓝牙触控板平滑驱动**、完整复刻的 **Magic Trackpad 原生触控板手势状态机**、以及基于 `CGVirtualDisplay` 硬件镜像的 **2x Retina HiDPI 无闪烁缩放引擎** 合而为一——一个轻量常驻菜单栏应用同时接管外接触摸屏与蓝牙触控板。

---

## 核心特性 (Key Features)

### 1. 蓝牙键盘触控板原生级驱动（v3.5.0 新增 · SMARTDEVIL / Hailuck BLE）
针对仅输出原始 Digitizer Touch Pad 报文（无标准 HID 鼠标集合）的蓝牙键盘触控板，实现媲美苹果原生的全套操控体验：
- **底层丝滑度管线**：
  - **独立高优先级后台 HID 线程（`.userInteractive`）**：与 AppKit 主线程菜单模态事件循环（`NSEventTrackingRunLoopMode`）完全隔离，用触控板点击软件自身菜单栏图标与展开子菜单绝不卡死。
  - **影子浮点指针 + 120Hz 输出解抖分发器**：根治 BLE 连接间隔内多包并发覆盖丢步，把不均匀的蓝牙突发帧铺平为丝滑连续帧级移动与滚屏。
  - **1€（One-Euro）自适应滤波 + `C∞` 无拐点加速曲线**：普通移动、双指滚动、物理按住拖拽与三指拖移全链路滤波，低速微调精准细腻、快速甩动一气呵成跨屏。
  - **85ms 按压前回滚防漂移**：保留极轻的 `0.38mm` 起步防抖，按下物理微动瞬间自动抵消指腹挤压偏移，兼顾“移动极跟手 + 点击不跑偏”。
- **苹果原生级点击与多指手势**：
  - **物理左右键 & 轻点点按**：支持单指物理按压、右下角物理右键、双指按压右键、拇指按住+食指拖移，以及单指左键 / 双指右键轻点点按（双指轻点坐标锁存 + 移动即刻弹出不延迟错位）。
  - **完整多指手势**：120Hz 自然方向惯性滚屏、双指捏合缩放（自动联动快捷键缩放应用列表）、双指双击智能缩放 (Smart Zoom)、双指旋转 (Rotate)、右边缘双指轻扫打开通知中心、三指轻点查询 (`⌃⌘D`)、三指拖移（含 `0.35s` 换手接力窗口）、三/四指调度中心 / App Exposé / 切换桌面空间 / 启动台 / 显示桌面。
- **全场景防误触与稳定性**：
  - 联动全局任意键盘（内置 / USB / 蓝牙）的打字防误触 + 左右 `7.5mm` 边缘掌托屏蔽；
  - 定期上报系统用户活动（防止单用蓝牙触控板时自动熄屏）+ 禁止 App Nap 后台降频；
  - 锁屏/休眠自动释放按键与状态，深度休眠唤醒后自动检测并自愈失效 HID 句柄；
  - 菜单栏图标支持 **`⌥ + 点击` 或右键点击**一键快速启停蓝牙触控板（硬件开关为键盘 `Fn + 空格`）。

### 2. 开箱即用的外接触摸屏全套 Mac 原生触控板手势（默认全开）
无需繁琐调参，安装后默认内置完整的 macOS 触控板控制逻辑：
- **光标与点按**：
  - **单指轻点 + 小目标磁吸增强**：针对 macOS 窗口左上角红绿灯（关闭/最小化/全屏 `16×16 pt`）及小按钮内置无障碍坐标磁吸，解决手指遮挡与屏幕边缘畸变，一触即中。
  - **单指双击 / 三击并拖移**：按词、按行快速选词；窗口标题栏单指直接拖动；窗口四周边框触控缩放。
  - **双指轻点 / 单指长按圆环**：触发右键菜单（长按出现圆环后移动手指自动转为拖拽）。
  - **三指轻点**：触发系统级 **查询与数据检测器 (`⌃⌘D`)**。
  - **三指拖移（可选）**：经典三指拖移窗口与选区（开启后桌面切换自动顺延为四指）。
- **滚动与缩放**：
  - **单指 & 双指 120Hz 物理惯性滚屏**：同时兼顾 iPad 直觉（单指滚屏）与 Mac 触控板直觉（双指滚屏），轻触即停。
  - **双指捏合无级缩放**：发送原生 `kIOHIDEventTypeZoom` 连续缩放手势（对 Chrome / VS Code / Electron / Antigravity 应用自动智能适配缩放）。
  - **双指双击智能缩放 (Smart Zoom)**：发送原生 `NSEvent.smartMagnify` 区块聚焦放大。
  - **双指旋转 (Rotate)**：发送原生 `NSEvent.rotate` 连续旋转图片与画布。
- **更多桌面空间手势**：
  - **三指 / 四指上滑**：打开 **调度中心 (Mission Control)**
  - **三指 / 四指下滑**：打开 **App Exposé**
  - **三指 / 四指左右滑**：丝滑切换左右全屏空间 (Spaces)
  - **四指 / 五指张开**：**显示桌面 (Show Desktop)**
  - **四指 / 五指捏合**：**打开启动台 (Launchpad)**
  - **双指从屏幕右边缘向左轻扫**：呼出 / 收起 **macOS 通知中心**

### 3. 一键解锁 2x Retina HiDPI 超清渲染（零闪烁双向同步）
- 突破 Apple Silicon 对 1080p / 2K 外接屏的 HiDPI 限制，内置 `2560×1440 (2K)`、`2048×1152`、`1920×1080`、`1600×900 (推荐黄金比例)`、`1440×810`、`1280×720` 全套 **2x Retina HiDPI** 档位。
- **双向实时同步**：既可在顶部菜单栏秒级无黑屏切换，也可直接在 **macOS「系统设置 ▸ 显示器」** 中点选，触控坐标始终 1:1 精准对齐，拔线自动无感还原。

### 4. 主机副屏 & Mac mini 无头电脑双场景智能键盘
- 自动激活 Chrome / Electron 等应用的无障碍焦点树，触摸输入框精准落焦。
- **智能免打扰**：当检测到外接/内置物理键盘或近期敲击行为时，自动抑制屏幕虚拟键盘弹出，直接用实体键盘打字；在纯触控无头 Mac mini 上自动唤起/收起系统辅助键盘（完美兼容简中/英文系统）。

### 5. 精简清晰的双设备中文菜单栏 + 创意触控套件
- v3.5.0 重新梳理菜单栏层级，顶层直观呈现蓝牙触控板与外接触摸屏在线状态；外接触摸屏未连接时自动折叠进子菜单，插上后自动浮出快捷开关与触控工具（18 点非线性校准向导、多屏靶心配对、全屏白板、透明屏幕批注画笔、多指触控乐器）。

---

## 快速安装 (Installation)

### 方式一：下载安装包 / 直接拷贝 `MacTouch.app`（支持所有 M1~M4 与 Intel Mac）

1. 前往 [**Releases 页面**](https://github.com/lion8606/MacTouch-Pro/releases) 下载通用架构安装包，或直接将编译好的 **`MacTouch.app`** 放入 **`Applications`（应用程序）** 文件夹。
2. 由于开源项目未购买 Apple 商业公证签名，首次打开前请在「终端 (Terminal)」运行一行命令移除隔离标记：
   ```bash
   xattr -cr /Applications/MacTouch.app
   open /Applications/MacTouch.app
   ```
3. 点击屏幕右上角菜单栏的 🖐️ 图标，按提示在 **「系统设置 ▸ 隐私与安全性」** 中开启两项权限：
   - **输入监控 (Input Monitoring)** — 允许读取触摸屏与蓝牙触控板多指原始坐标
   - **辅助功能 (Accessibility)** — 允许合成原生触控板手势与按钮磁吸
4. 在菜单中勾选 **「开机自动启动」** 即可长期无感运行。

### 方式二：从源码一键编译通用版本并配置后台守护

要求已安装 Xcode Command Line Tools（`xcode-select --install`）：

```bash
git clone https://github.com/lion8606/MacTouch-Pro.git
cd MacTouch-Pro
./install.sh
```

`install.sh` 默认编译 **Universal (`arm64` + `x86_64`)** 双架构版本到 `~/Applications/MacTouch.app`，可直接拷贝到其他 Intel / Apple Silicon Mac 使用。如需自行打包通用架构 `.dmg` 镜像：

```bash
./package_dmg.sh
```

---

## 版本更新记录 (Changelog)

### v3.5.0
- 新增 **SMARTDEVIL (Hailuck BLE) 蓝牙键盘触控板原生驱动**（独立高优先级后台 HID 线程、1€ 滤波、影子浮点指针、120Hz 输出解抖、按压前回滚防漂移、全套多指手势与 `0.35s` 三指拖移换手接力）。
- 新增全键盘联动 + 边缘掌托防误触、防熄屏用户活动上报、App Nap 防降频、以及蓝牙深度休眠唤醒后的 HID 假死自愈机制。
- 重构菜单栏 UI 层级，精简清晰分离双设备状态与设置；支持 `⌥ + 点击` 或右键菜单栏图标一键启停蓝牙触控板。
- `install.sh` 默认输出 Apple Silicon + Intel 通用二进制（Universal），`--check` / `--self-test` / `--reset` 全面覆盖蓝牙触控板模块（244 项自测通过）。

### v3.4.0
- 首个开源正式版：外接触摸屏多指手势引擎、2x Retina HiDPI 无闪烁缩放、小目标磁吸增强、双场景智能虚拟键盘与全简体中文界面。

---

## 开源协议与致谢 (License & Acknowledgements)

本项目基于 [MIT License](LICENSE) 开源：
- 底层用户态 HID 多点触控与校准框架基于 [kashmeister/mactouch](https://github.com/kashmeister/mactouch)（MIT License）演进，谨向原作者致以诚挚感谢。
- 2x Retina HiDPI 虚拟显示器硬件镜像机制参考了 macOS `CGVirtualDisplay` 社区最佳实践（[BetterDisplay](https://github.com/waydabber/BetterDisplay) / [hidpi-mirror](https://github.com/pasky/hidpi-mirror)）。
