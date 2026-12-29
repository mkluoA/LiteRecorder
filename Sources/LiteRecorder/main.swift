import Foundation
import AppKit
import AVFoundation
import Carbon

// 不受缓冲影响：后台运行时日志也能立即看到
setvbuf(stdout, nil, _IONBF, 0)

let defaultOutputDir = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent("Movies/LiteRecorder")

let hotkeyRecordingID: UInt32 = 1
let hotkeyMicID: UInt32 = 2
let hotkeyShotID: UInt32 = 3
let hotkeyRecordAltID: UInt32 = 4

final class AppController: NSObject {
    let outputDir: URL
    private(set) var session: RecordingSession?
    private var starting = false
    private let hotkeys = HotkeyManager()
    private var statusItem: NSStatusItem?
    private var statusTimer: Timer?

    init(outputDir: URL) {
        self.outputDir = outputDir
        super.init()
    }

    // MARK: - 菜单栏状态图标

    func setupStatusBar() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.title = "🎥"

        let menu = NSMenu()
        let recItem = NSMenuItem(title: "开始 / 停止录屏（Ctrl+Opt+R 或 Ctrl+Opt+空格）",
                                 action: #selector(menuToggleRecording), keyEquivalent: "")
        recItem.target = self
        menu.addItem(recItem)

        let micItem = NSMenuItem(title: "麦克风切换（Ctrl+Opt+M）",
                                 action: #selector(menuCycleMic), keyEquivalent: "")
        micItem.target = self
        menu.addItem(micItem)

        let shotItem = NSMenuItem(title: "截图（Ctrl+Opt+S）",
                                  action: #selector(menuScreenshot), keyEquivalent: "")
        shotItem.target = self
        menu.addItem(shotItem)

        menu.addItem(NSMenuItem.separator())

        let quitItem = NSMenuItem(title: "退出 LiteRecorder",
                                  action: #selector(menuQuit), keyEquivalent: "")
        quitItem.target = self
        menu.addItem(quitItem)

        item.menu = menu
        statusItem = item

        let t = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.updateStatusTitle()
        }
        RunLoop.main.add(t, forMode: .common)
        statusTimer = t
        updateStatusTitle()
        print("✅ 菜单栏图标已显示（菜单栏上的 🎥，可点击菜单操作）")
    }

    func updateStatusTitle() {
        guard let button = statusItem?.button else { return }
        if let s = session {
            let elapsed = max(0, Int(Date().timeIntervalSince(s.startedAt)))
            let mm = String(format: "%02d:%02d", elapsed / 60, elapsed % 60)
            let mic = s.mic.state.isActive ? " 🎙" : (s.mic.state == .paused ? " 🎙⏸" : "")
            button.title = "⏺ \(mm)\(mic)"
        } else if starting {
            button.title = "⏳"
        } else {
            button.title = "🎥"
        }
    }

    @objc private func menuToggleRecording() { toggleRecording() }
    @objc private func menuCycleMic() { cycleMic() }
    @objc private func menuScreenshot() { takeScreenshot() }
    @objc private func menuQuit() { gracefulShutdown() }

    func installHotkeys() {
        hotkeys.install { [weak self] id in
            self?.handleHotkey(id)
        }
        let mods = Int(controlKey) | Int(optionKey)
        let okR = hotkeys.add(id: hotkeyRecordingID, keyCode: kVK_ANSI_R, modifiers: mods)
        let okM = hotkeys.add(id: hotkeyMicID, keyCode: kVK_ANSI_M, modifiers: mods)
        let okS = hotkeys.add(id: hotkeyShotID, keyCode: kVK_ANSI_S, modifiers: mods)
        let okSpace = hotkeys.add(id: hotkeyRecordAltID, keyCode: kVK_Space, modifiers: mods)
        if okR && okM && okS && okSpace {
            print("✅ 全局快捷键注册成功：录屏 Ctrl+Option+R 或 Ctrl+Option+空格 / 麦克风 Ctrl+Option+M / 截图 Ctrl+Option+S")
        } else {
            print("⚠️ 部分快捷键注册失败（可能被其他软件占用）：R=\(okR) Space=\(okSpace) M=\(okM) S=\(okS)")
        }
    }

    func handleHotkey(_ id: UInt32) {
        switch id {
        case hotkeyRecordingID, hotkeyRecordAltID: toggleRecording()
        case hotkeyMicID: cycleMic()
        case hotkeyShotID: takeScreenshot()
        default: break
        }
    }

    func toggleRecording() {
        if let s = session {
            session = nil
            s.onUnexpectedStop = nil
            updateStatusTitle()
            print("⏹ 停止录制，正在保存...")
            Task { [weak self] in
                let url = await s.stop()
                NSSound(named: NSSound.Name("Pop"))?.play()
                let elapsed = Date().timeIntervalSince(s.startedAt)
                if let url = url {
                    print(String(format: "💾 已保存（%.0f 秒）：%@", elapsed, url.path))
                } else {
                    print("❌ 本次录制未保存")
                }
                _ = self
            }
        } else {
            guard !starting else { return }
            starting = true
            updateStatusTitle()
            NSSound(named: NSSound.Name("Tink"))?.play()
            print("准备开始录制...")
            Task { [weak self] in
                guard let self = self else { return }
                do {
                    let s = try RecordingSession(outputDir: self.outputDir)
                    s.onUnexpectedStop = { [weak self] in
                        guard let self = self, self.session === s else { return }
                        self.session = nil
                        Task {
                            if let url = await s.stop() {
                                print("💾 已保存：\(url.path)")
                            }
                        }
                    }
                    try await s.start()
                    self.session = s
                    self.updateStatusTitle()
                    print("⏺ 录制中 — 按 Ctrl+Option+R 停止；Ctrl+Option+M 切换麦克风")
                } catch {
                    print("❌ 开始录制失败：\(error.localizedDescription)")
                }
                self.starting = false
                self.updateStatusTitle()
            }
        }
    }

    func cycleMic() {
        guard let s = session else {
            print("未在录屏，麦克风快捷键只在录屏时有效")
            return
        }
        let st = s.mic.cycle()
        updateStatusTitle()
        print("🎙 \(st.label)")
    }

    func takeScreenshot() {
        do {
            let url = try Screenshot.capture(to: outputDir)
            print("📸 已保存截图：\(url.path)")
        } catch {
            print("❌ 截图失败：\(error.localizedDescription)")
        }
    }

    func gracefulShutdown() {
        if let s = session {
            session = nil
            s.onUnexpectedStop = nil
            Task {
                let url = await s.stop()
                if let url = url { print("💾 已保存：\(url.path)") }
                exit(0)
            }
        } else {
            exit(0)
        }
    }
}

func printHelp() {
    print("""
    LiteRecorder — 轻量录屏工具（专为 Intel Mac 优化）

    用法:
      LiteRecorder run      监听快捷键（默认）
      LiteRecorder record   启动后立即开始录屏
      LiteRecorder shot     立即截一张图后退出
      LiteRecorder help     显示帮助

    快捷键（全局）:
      Ctrl+Option+R   开始 / 停止录屏（备用：Ctrl+Option+空格）
      Ctrl+Option+M   麦克风四态：开始 → 暂停 → 继续 → 停止
      Ctrl+Option+S   截图
      Ctrl+C          结束录制并退出

    输出默认在 ~/Movies/LiteRecorder/ :
      rec_日期_时间.mov   录像（系统声音 + 麦克风混音）
      shot_日期_时间.png  截图

    可选参数:
      --out <目录>   指定输出目录
    """)
}

// MARK: - Parse args

var cmd = "run"
var outDir = defaultOutputDir
var args = CommandLine.arguments
var i = 1
while i < args.count {
    switch args[i] {
    case "run", "record", "shot":
        cmd = args[i]
    case "help", "--help", "-h":
        cmd = "help"
    case "--out":
        i += 1
        if i < args.count {
            outDir = URL(fileURLWithPath: (args[i] as NSString).expandingTildeInPath)
        }
    default:
        print("未知参数: \(args[i])")
        printHelp()
        exit(2)
    }
    i += 1
}

if cmd == "help" {
    printHelp()
    exit(0)
}

if cmd == "shot" {
    do {
        let url = try Screenshot.capture(to: outDir)
        print("📸 已保存截图：\(url.path)")
        exit(0)
    } catch {
        print("❌ 截图失败：\(error.localizedDescription)")
        exit(1)
    }
}

// MARK: - App setup

let app = NSApplication.shared
app.setActivationPolicy(.accessory)

let controller = AppController(outputDir: outDir)
controller.installHotkeys()
controller.setupStatusBar()

// 优雅退出信号
signal(SIGINT, SIG_IGN)
signal(SIGTERM, SIG_IGN)
let sigintSource = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
sigintSource.setEventHandler {
    print("\n收到退出信号，正在收尾...")
    controller.gracefulShutdown()
}
sigintSource.resume()
let sigtermSource = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
sigtermSource.setEventHandler {
    controller.gracefulShutdown()
}
sigtermSource.resume()

print("""
LiteRecorder 已启动
  快捷键：Ctrl+Option+R 录屏 / Ctrl+Option+M 麦克风 / Ctrl+Option+S 截图
  Ctrl+C 退出
  输出目录：\(outDir.path)
""")

if cmd == "record" {
    if CGPreflightScreenCaptureAccess() {
        controller.toggleRecording()
    } else {
        CGRequestScreenCaptureAccess()
        print("⚠️ 还没有「屏幕录制」权限。请到 系统设置 → 隐私与安全性 → 屏幕录制 勾选你的终端，然后重新运行。")
    }
}

app.run()
