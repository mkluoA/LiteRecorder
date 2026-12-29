# LiteRecorder

为 2019 Intel MacBook Pro（i7-9750H / 16GB / macOS 13）定制的轻量录屏工具。
纯原生 ScreenCaptureKit + AVAssetWriter，不用 ffmpeg，录屏时资源占用低。

## 功能

- **录屏 + 系统声音**：1920x1200、≤30fps、H.264 硬件编码、AAC 系统音频
- **麦克风四态循环**：开始 → 暂停 → 继续 → 停止，全程随时切换
- **截图**：全屏 PNG

## 使用

```bash
# 监听快捷键（推荐）
~/LiteRecorder/build/LiteRecorder run

# 启动后立即开始录屏
~/LiteRecorder/build/LiteRecorder record

# 立刻截一张图后退出
~/LiteRecorder/build/LiteRecorder shot

# 指定输出目录
~/LiteRecorder/build/LiteRecorder run --out ~/Desktop/录像
```

## 快捷键（全局生效，终端在后台也有效）

| 快捷键 | 作用 |
|---|---|
| Ctrl+Option+R | 开始 / 停止录屏 |
| Ctrl+Option+M | 麦克风：开始 → 暂停 → 继续 → 停止 |
| Ctrl+Option+S | 截图 |
| Ctrl+C | 结束录制并退出 |

## 输出（默认 `~/Movies/LiteRecorder/`）

- `rec_日期_时间.mov` — 录像，系统声音 + 麦克风混成一条音轨
- `shot_日期_时间.png` — 截图（屏幕原始分辨率）

## 权限（第一次需要）

- **屏幕录制**：系统设置 → 隐私与安全性 → 屏幕录制 → 勾选你正在用的终端（如 Terminal）
- **麦克风**：系统设置 → 隐私与安全性 → 麦克风 → 勾选你正在用的终端
- 刚勾选屏幕录制后需要重启终端再运行
- 哪个终端启动 LiteRecorder，就给哪个终端授权

## 重新编译

```bash
cd ~/LiteRecorder && ./build.sh
```

## 实现说明

- `Sources/LiteRecorder/RecordingSession.swift` — SCStream 采集 + AVAssetWriter 写盘；画面静止时每秒补一帧，保证视频轨时长覆盖整段录制
- `Sources/LiteRecorder/MicRecorder.swift` — AVAudioEngine 麦克风采集，四态状态机；关闭/暂停时写等长静音，时间轴对齐
- `Sources/LiteRecorder/Merger.swift` — 结束时用 AVMutableComposition + AVAudioMix 混合音轨导出
- `Sources/LiteRecorder/Screenshot.swift` — CGDisplayCreateImage 截屏
- `Sources/LiteRecorder/HotkeyManager.swift` — Carbon 全局热键
- `Sources/LiteRecorder/main.swift` — 命令行入口、快捷键分发
