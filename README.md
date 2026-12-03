# NotchFlow

<div align="center">

**为 macOS 刘海屏打造的极简纯黑灵动岛效率中心**  
**音乐控制与同步歌词 · 硬件按键 HUD 接管 · 分应用音量混音 · AI Agent 实时监控 · 番茄钟 · 系统性能面板**

[![macOS](https://img.shields.io/badge/macOS-14.2%2B-black?logo=apple)](https://www.apple.com/macos/)
[![Swift](https://img.shields.io/badge/Swift-5.10%2B-FA7343?logo=swift)](https://swift.org/)
[![Dependencies](https://img.shields.io/badge/Dependencies-0%20External-success)](#项目结构)
[![License](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)

[English](README_EN.md) | 简体中文

</div>

---

## 项目简介

**NotchFlow** 是一款完全使用原生 **SwiftUI + AppKit + Core Audio / IOKit** 编写的 macOS 灵动刘海辅助工具，**零第三方 Swift 包依赖**。它将原本只起遮挡作用的 MacBook 刘海扩展为一个贴合屏幕物理弧度、无外框纯黑（`#000000`）交互面板，把日常高频的听歌、调音量/亮度、看系统负载、翻剪贴板、番茄专注以及监控 AI Coding Agent 任务集中在一个指尖可及的位置。

---

## 界面预览

<div align="center">
  <img src="docs/screenshots/compact-notch.png" alt="收起态刘海：Agent 与网易云音波" width="520" />
  <br />
  <sub>收起态刘海：左侧超窄单图标贴边不遮挡菜单，右侧按需展示音乐音波与 AI Agent 实时状态</sub>
</div>

<br />

<table>
  <tr>
    <td align="center" width="50%">
      <img src="docs/screenshots/music-player.png" alt="音乐播控与封面取色" width="420" />
      <br />
      <sub><b>网易云播控与封面主题取色</b>（进度条与音波随封面自动配色）</sub>
    </td>
    <td align="center" width="50%">
      <img src="docs/screenshots/music-lyrics.png" alt="双语实时滚动歌词" width="420" />
      <br />
      <sub><b>实时双语滚动歌词</b>（支持逐行高亮与翻译显示）</sub>
    </td>
  </tr>
  <tr>
    <td align="center" width="50%">
      <img src="docs/screenshots/audio-mixer.png" alt="系统音量亮度与分应用混音" width="420" />
      <br />
      <sub><b>系统音量/亮度 &amp; 分应用混音</b>（Core Audio Process Taps）</sub>
    </td>
    <td align="center" width="50%">
      <img src="docs/screenshots/agent-monitor.png" alt="AI Agent 实时监控" width="420" />
      <br />
      <sub><b>AI Agent 多任务监控</b>（自动识别会话、授权审批与完成提醒）</sub>
    </td>
  </tr>
  <tr>
    <td align="center" colspan="2">
      <img src="docs/screenshots/pomodoro.png" alt="番茄专注计时器" width="420" />
      <br />
      <sub><b>番茄专注计时器</b>（专注 / 短休 / 长休与快速加减时长）</sub>
    </td>
  </tr>
</table>

---

## 核心特性

### 1. 无感贴合刘海与克制布局
- **纯黑无轮廓融屏**：只绘制左、下、右边缘及物理刘海顶部凹耳圆角，彻底消除普通悬浮窗常见的硬边框与多余投影。
- **非对称窄翼设计**：左侧翼固定 `38pt` 单图标贴近物理刘海（优先级：Agent 图标 > 专辑封面 > 专注圆环 > 保持唤醒），**绝不遮挡浏览器或软件顶部菜单栏**；右侧翼根据激活状态自适应伸缩。
- **流畅手势交互**：悬停/点击展开，支持固定（Pin），展开面板后支持**触摸板双指左右滑动切换页面**；顶部工具栏严格避开系统 `32pt` 菜单栏区域，与 Thaw / Bartender / Ice 等菜单栏管理工具和平共存。
- **多屏幕适配**：自动识别物理刘海尺寸并支持切换主/副显示器。

### 2. 网易云音乐控制、封面提取与实时滚动歌词
- **抗视频抢占机制**：结合 `media-control`（可选）、Accessibility 读取与 **Core Audio 进程音频输出检测**。即使你在浏览器（如 Edge / Chrome / Safari）看视频导致系统 Now Playing 被抢走，只要网易云还在出声，刘海依然保留音乐显示；当你暂停或退出网易云时自动收起。
- **高清封面与同步歌词**：自动匹配高清专辑封面并提取主题色用于播放进度条与音波动画；支持 LRC 滚动歌词展示与逐词/逐行高亮。
- **居中播控栏**：包含播放顺序切换（顺序 / 列表循环 / 单曲循环 / 随机）、上一曲、播放/暂停、下一曲、歌词视图开关。
- **兼容其他播放器**：可在菜单栏切换是否仅限网易云音乐（支持 Apple Music、Spotify 等）。

### 3. 硬件按键 HUD 接管与分应用音量混音
- **原生音量/亮度 HUD 替换**：通过 `CGEventTap` 接管键盘媒体键，在刘海下方单独一行以极简进度条 + 百分比展示音量与屏幕亮度变化，隐藏系统原生的遮挡弹窗。
- **分应用独立音量调节**：基于 **macOS 14.2+ Core Audio Process Taps**，**无需安装任何虚拟声卡驱动**即可在刘海内独立调节每个正在发声应用的音量（支持 0%~150% 增益）和一键静音。

### 4. AI Agent 多任务监控（Antigravity / Codex / Webhook）
- **零配置本地日志监听**：自动识别 Antigravity 与 Codex CLI 的并发会话（最多同时跟踪多个任务），自动提取真实任务标题并在刘海左侧展示对应品牌动态光环图标。
- **授权与待确认实时提醒**：精准识别需要用户批准的越权/危险命令授权、方案确认及提问步骤；当有任务等待人工确认时，刘海向下平滑展开一行琥珀色提醒横幅并附带轻柔提示音，批准后自动消退。
- **大任务独立完成提醒**：多个 Agent 并行工作时，任一任务完成后各自独立提醒（按任务轮次去重，严格每任务只提醒一次，避免多小步频繁弹窗）。
- **内置本地 HTTP 服务**：监听 `127.0.0.1:47891`，附带开箱即用的 Antigravity Hook 与 Codex CLI Notify 脚本（位于 `integrations/`）。

### 5. 专注与效率工具套件
- **番茄钟（Pomodoro）**：支持专注 / 短休 / 长休模式、时长一键加减（`-5` / `+5` 分钟）、进度刻度环；收起后在刘海右侧以纯数字等宽倒计时呈现。
- **系统性能监控**：按需轮询 6 项核心指标（CPU、内存、GPU、磁盘、网络上下行、电池状态），关闭性能面板时零后台采集开销。
- **剪贴板历史**：自动记录文本与图片复制历史，支持快速搜/点选回写。
- **顶部快捷控制**：一键保持唤醒（防休眠 `☕`）、一键呼出 macOS 系统录屏、窗口固定、开机自启与退出。

---

## 环境要求

- **操作系统**：macOS 14.2 (Sonoma) 或更高版本（推荐 Apple Silicon Mac）
- **构建工具**：Xcode 15+ 或 Command Line Tools（Swift 5.10+）
- **可选增强**：[`media-control`](https://github.com/ungive/media-control)（用于获得更即时的系统媒体流与部分歌词/时间轴读取）
  ```bash
  brew install media-control
  ```

---

## 快速构建与安装

1. 克隆仓库并执行打包脚本：
   ```bash
   git clone https://github.com/yydsunn42/NotchFlow.git
   cd NotchFlow
   bash build_app.sh
   ```
2. 脚本会在当前目录生成完整签名的 `NotchFlow.app`，将其拖入 **「应用程序」**（`/Applications`）即可：
   ```bash
   cp -R NotchFlow.app /Applications/
   open /Applications/NotchFlow.app
   ```

---

## 权限与联网功能

剪贴板历史保存在内存中，可在菜单栏暂停记录。默认开启的「联网获取歌词与封面」会用歌曲名与歌手向网易云音乐查询，缺少封面或歌词时还可能查询 Apple iTunes 或 LRCLIB。可在菜单栏关闭此项。

| 权限名称 | 对应系统设置路径 | 用途说明 |
| :--- | :--- | :--- |
| **辅助功能 / 设备控制和数据访问** | 系统设置 → 隐私与安全性 | 接管硬件音量/亮度按键（隐藏系统原生 HUD）、读取网易云音乐曲目与控制播放 |
| **仅系统音频录制** | 系统设置 → 隐私与安全性 → 录屏与系统音频录制 | 通过 Core Audio Process Taps 调节单个应用的独立音量 |
| **自动化** | 系统设置 → 隐私与安全性 → 自动化 | （关闭“仅网易云”时）读取 Apple Music / Spotify 播放状态 |

> **排错提示**：如果你先从构建目录运行过一次，再把 `NotchFlow.app` 移动到 `/Applications/`，macOS 可能会保留旧路径缓存导致权限列表无法重复添加。退出应用后先在列表点击 `-` 删除旧记录（或运行 `tccutil reset Accessibility com.notchflow.app`），再刷新重启即可。

---

## 接入 AI Agent 状态汇报（可选）

除了开箱即用的本地日志自动嗅探外，你也可以通过内置 HTTP 接口或脚本向 NotchFlow 推送自定义 Agent 状态。

### 通用 HTTP API（`127.0.0.1:47891`）
```bash
curl -s -X POST http://127.0.0.1:47891/api/agent/status \
  -H 'Content-Type: application/json' \
  -d '{
    "id": "build-job-1",
    "agent": "codex",
    "status": "running",
    "title": "正在重构模块并运行单测",
    "detail": "运行中"
  }'
```
支持的状态值：`"running"`（工作中）、`"waiting"`（待确认/需要授权）、`"done"`（已完成）、`"error"`（出错）、`"idle"`（空闲）。

### 附带脚本位置
将应用移入 `/Applications` 后，可直接引用包内脚本（也可在 Agent 面板点击「配置」打开目录）：
- **Antigravity Hooks 示例**：[`integrations/antigravity-hooks.json`](integrations/antigravity-hooks.json)
- **Codex CLI Notify 示例**：[`integrations/codex-notify-example.toml`](integrations/codex-notify-example.toml)
- **通用上报脚本**：[`integrations/notchflow-report.sh`](integrations/notchflow-report.sh)

---

## 项目结构

```text
NotchFlow/
├── Package.swift                              # SwiftPM 配置（零外部依赖）
├── build_app.sh                               # Release 构建、AppIcon 生成与 .app 打包脚本
├── integrations/                              # Antigravity / Codex 集成示例与上报脚本
└── Sources/NotchFlow/
    ├── App/
    │   ├── NotchFlowApp.swift                 # 应用入口、状态栏菜单与开机自启管理
    │   └── AppState.swift                     # 全局协调器、两翼动态宽度与提醒队列
    ├── Notch/
    │   ├── NotchGeometry.swift                # 物理刘海尺寸适配与非对称布局计算
    │   ├── NotchShape.swift                   # 纯黑弧形凹耳路径绘制
    │   └── NotchWindowController.swift        # 置顶无边框 NSPanel、鼠标穿透与双指滑动切换
    ├── Services/
    │   ├── MediaService.swift                 # 网易云 / 系统媒体播放、Core Audio 防抢占监测
    │   ├── LyricsAndCoverService.swift        # 专辑封面搜索与 LRC 歌词解析
    │   ├── PerAppAudioMixerService.swift      # Core Audio Process Taps 分应用混音引擎
    │   ├── SystemHUDService.swift             # CGEventTap 硬件按键接管与亮度控制
    │   ├── AgentMonitorService.swift          # HTTP 服务端、本地多会话日志嗅探与去重提醒
    │   ├── SystemMonitorService.swift         # 按需系统性能采集（CPU/内存/GPU/网络/电池）
    │   ├── ClipboardService.swift             # 剪贴板文本/图片历史管理
    │   ├── PomodoroService.swift              # 番茄钟专注计时服务
    │   ├── KeepAwakeService.swift             # 防休眠服务
    │   └── ScreenRecordService.swift          # 系统录屏快捷触发
    └── Views/                                 # 音乐、混音、性能、剪贴板、AI Agent、番茄钟等 UI 面板
```

---

## 开源协议

本项目基于 [MIT License](LICENSE) 开源。
