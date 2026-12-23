# TouchGuard

[English](README_EN.md) · 简体中文

TouchGuard 是面向触屏 Mac 的轻量级原生防误触工具。**1.3 仅锁定手指触屏**，鼠标、触控板、键盘和独立手写笔均不受影响。

## 功能

- **触屏专用锁定**：通过公开 IOKit HID API 临时独占独立触屏数字化器，而非全屏透明拦截窗口或全局鼠标事件过滤。
- **长按解锁**：手指按住悬浮图标 2 秒后松开，恢复系统触屏事件。
- **鼠标可正常操作**：点击、拖动、滚动保持正常，悬浮图标也不截获鼠标。可用鼠标在菜单栏手动解锁或暂停。
- **五分钟自动重新锁定**：解除锁定后只计算触屏活动，鼠标活动不会延迟触屏自动锁。接触过程中不会重新锁定。
- **紧急暂停**：`Control + Shift + U` 暂停保护并释放触屏设备，无需 Fn 或 Esc。
- **离线运行**：仅在锁定时临时计算触点是否位于解锁图标内，解锁时仅监测接触状态。不保存触点坐标、键盘输入或指针轨迹，不联网。

## 系统要求

- Apple Silicon Mac 或运行 macOS 的兼容触屏设备。
- macOS 27.0 或更高版本；需具有单个未旋转的多点触屏，并且系统暴露独立的绝对坐标触屏 HID 设备（Digitizer / Touch Screen）。
- 系统必须允许以独占方式打开该设备。复合鼠标、键盘、触控板或手写笔设备不会被接管。
- 构建需安装支持对应 SDK 的 Xcode Command Line Tools。

若设备不满足条件或独占访问失败，TouchGuard 不会启动锁定，也不会降级为拦截鼠标。系统硬件与安全界面行为仍需实机验证。

## 构建和运行

```sh
git clone https://github.com/ra1nzzz/TouchGuard.git
cd TouchGuard
./build.sh
open TouchGuard.app
```

构建脚本生成 ARM64 应用并进行 ad-hoc 签名，无第三方依赖。首次启动默认暂停。

## 使用

1. 点击菜单栏锁图标，选择「开启触屏防误触」。
2. 首次使用如有提示，在系统设置 → 隐私与安全性 → 输入监控 中允许 TouchGuard，再重新打开。
3. 锁定后鼠标和键盘仍然可以工作；只在右上角悬浮解锁控件区域用手指按住两秒后松开。
4. 也可以用鼠标点击菜单栏，选择「解锁触屏（保留自动锁定）」；五分钟没有触屏活动自动重新锁定。
5. 紧急情况下按 `Control + Shift + U`，或用鼠标从菜单栏暂停/退出。

## 验证与安全边界

```sh
swiftc -swift-version 5 LockState.swift Tests/main.swift -o /tmp/touchguard-tests
/tmp/touchguard-tests

# 可选设备诊断：立即获取并释放独立触屏，可能短暂暂停该触屏的输入。
./TouchGuard.app/Contents/MacOS/TouchGuard --check-touch-device
```

当前 29 项状态机检查通过；目标设备的触屏独占打开与立即关闭已验证。持续锁定、手指长按及不同系统/硬件组合仍需实机测试。睡眠、会话切换、显示配置改变、设备移除或过滤失效时会自动释放设备并暂停。进程退出时也会释放 HID 资源。此工具用于防误触，不是账户安全锁。

## 项目结构

- `main.swift`：菜单栏、悬浮控件、独立 HID 触屏筛选与访问、紧急暂停。
- `LockState.swift`：独立触屏状态机及计时逻辑。
- `Tests/main.swift`：自动化状态机测试。
- `build.sh` / `Info.plist`：原生应用构建、签名及配置。
