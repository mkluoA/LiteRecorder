import Foundation
import AVFoundation

/// 麦克风四态循环：停止 → 录音 → 暂停 → 继续 → 停止 ...
enum MicState: Int {
    case stopped = 0
    case recording = 1
    case paused = 2
    case resumed = 3

    var isActive: Bool { self == .recording || self == .resumed }

    var label: String {
        switch self {
        case .stopped: return "麦克风：已停止"
        case .recording: return "麦克风：开始录音"
        case .paused: return "麦克风：已暂停"
        case .resumed: return "麦克风：继续录音"
        }
    }

    var next: MicState {
        switch self {
        case .stopped: return .recording
        case .recording: return .paused
        case .paused: return .resumed
        case .resumed: return .stopped
        }
    }
}

/// 录屏期间常驻的麦克风采集器。
/// 麦克风关闭/暂停时向文件写入等长静音，保证时间轴与视频对齐。
final class MicRecorder {
    private let engine = AVAudioEngine()
    private let stateLock = NSLock()
    private let fileLock = NSLock()
    private var _state: MicState = .stopped
    private var file: AVAudioFile?
    private(set) var running = false

    var state: MicState {
        stateLock.lock(); defer { stateLock.unlock() }
        return _state
    }

    @discardableResult
    func cycle() -> MicState {
        stateLock.lock()
        _state = _state.next
        let s = _state
        stateLock.unlock()
        return s
    }

    func reset() {
        stateLock.lock(); _state = .stopped; stateLock.unlock()
    }

    func start(url: URL) throws {
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw NSError(domain: "LiteRecorder.Mic", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "没有可用的麦克风输入"])
        }

        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: format.sampleRate,
            AVNumberOfChannelsKey: format.channelCount,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        let af = try AVAudioFile(forWriting: url, settings: settings,
                                 commonFormat: .pcmFormatFloat32, interleaved: false)

        fileLock.lock()
        file = af
        fileLock.unlock()

        input.installTap(onBus: 0, bufferSize: 4096, format: format) { [weak self] buffer, _ in
            guard let self = self else { return }
            let active = self.state.isActive
            self.fileLock.lock()
            defer { self.fileLock.unlock() }
            guard let file = self.file else { return }
            if active {
                try? file.write(from: buffer)
            } else {
                guard let zero = AVAudioPCMBuffer(pcmFormat: file.processingFormat,
                                                  frameCapacity: buffer.frameLength) else { return }
                zero.frameLength = buffer.frameLength
                if let chans = zero.floatChannelData {
                    for c in 0..<Int(zero.format.channelCount) {
                        memset(chans[c], 0, Int(zero.frameLength) * MemoryLayout<Float>.size)
                    }
                }
                try? file.write(from: zero)
            }
        }

        engine.prepare()
        try engine.start()
        running = true
    }

    func stop() {
        if running {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
            running = false
        }
        fileLock.lock()
        file = nil
        fileLock.unlock()
    }
}
