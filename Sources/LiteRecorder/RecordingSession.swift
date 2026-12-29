import Foundation
import ScreenCaptureKit
import AVFoundation
import CoreMedia
import CoreGraphics

/// 一次完整的录屏会话：SCStream 采集画面 + 系统音频 → AVAssetWriter 写盘。
/// 同时启动 MicRecorder，把麦克风录音对齐写入独立文件，结束时混音合并。
final class RecordingSession: NSObject, SCStreamOutput, SCStreamDelegate {

    static let videoWidth = 1920
    static let videoHeight = 1200
    static let fps: Int32 = 30

    let outputDir: URL
    let baseName: String
    let finalURL: URL
    let tempURL: URL
    let micURL: URL
    let mic = MicRecorder()
    let startedAt = Date()

    var isStopping = false
    var onUnexpectedStop: (() -> Void)?

    private let sampleQueue = DispatchQueue(label: "LiteRecorder.sampleQueue")
    private var stream: SCStream?
    private var writer: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var audioInput: AVAssetWriterInput?
    private var sessionStarted = false
    private var sessionStartPTS = CMTime.zero
    private var stopped = false
    private var appendFailed = false
    private var lastVideoSample: CMSampleBuffer?
    private var lastVideoPTS = CMTime.invalid
    private var lastAudioPTS = CMTime.invalid
    private var idleTimer: DispatchSourceTimer?

    init(outputDir: URL) throws {
        try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyy-MM-dd_HHmmss"
        let name = "rec_" + df.string(from: Date())
        self.outputDir = outputDir
        self.baseName = name
        self.finalURL = outputDir.appendingPathComponent(name + ".mov")
        self.tempURL = outputDir.appendingPathComponent(".\(name).tmp.mov")
        self.micURL = outputDir.appendingPathComponent(".\(name).mic.caf")
        super.init()
    }

    // MARK: - Start

    func start() async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == CGMainDisplayID() })
                ?? content.displays.first else {
            throw NSError(domain: "LiteRecorder", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "找不到可录制的显示器"])
        }

        let filter = SCContentFilter(display: display, excludingWindows: [])
        let config = SCStreamConfiguration()
        config.width = RecordingSession.videoWidth
        config.height = RecordingSession.videoHeight
        config.minimumFrameInterval = CMTime(value: 1, timescale: RecordingSession.fps)
        config.queueDepth = 5
        config.showsCursor = true
        config.capturesAudio = true
        config.sampleRate = 48000
        config.channelCount = 2
        config.excludesCurrentProcessAudio = true

        try setupWriter()

        // 麦克风：没有权限或没有设备时，录屏照常进行（只有系统声音）
        let micGranted: Bool = await withCheckedContinuation { cont in
            AVCaptureDevice.requestAccess(for: .audio) { cont.resume(returning: $0) }
        }
        if micGranted {
            do {
                try mic.start(url: micURL)
            } catch {
                print("⚠️ 麦克风启动失败：\(error.localizedDescription)（本次只有系统声音）")
            }
        } else {
            print("⚠️ 未获得麦克风权限（系统设置 → 隐私与安全性 → 麦克风）。本次只有系统声音。")
        }

        let newStream = SCStream(filter: filter, configuration: config, delegate: self)
        try newStream.addStreamOutput(self, type: .screen, sampleHandlerQueue: sampleQueue)
        try newStream.addStreamOutput(self, type: .audio, sampleHandlerQueue: sampleQueue)
        try await newStream.startCapture()
        self.stream = newStream

        // 画面静止时 SCK 不送帧：每秒补一帧上一画面，保证视频轨时长覆盖整段录制
        let timer = DispatchSource.makeTimerSource(queue: sampleQueue)
        timer.schedule(deadline: .now() + 1.0, repeating: 1.0)
        timer.setEventHandler { [weak self] in
            self?.appendIdleFrameIfNeeded()
        }
        timer.resume()
        idleTimer = timer
    }

    private func setupWriter() throws {
        let writer = try AVAssetWriter(outputURL: tempURL, fileType: .mov)

        let videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: RecordingSession.videoWidth,
            AVVideoHeightKey: RecordingSession.videoHeight,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: 6_000_000,
                AVVideoExpectedSourceFrameRateKey: Int(RecordingSession.fps),
                AVVideoMaxKeyFrameIntervalKey: Int(RecordingSession.fps) * 2,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
            ] as [String: Any],
        ]
        let vIn = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        vIn.expectsMediaDataInRealTime = true
        guard writer.canAdd(vIn) else {
            throw NSError(domain: "LiteRecorder", code: 3,
                          userInfo: [NSLocalizedDescriptionKey: "无法添加视频轨"])
        }
        writer.add(vIn)

        let audioSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 48000,
            AVNumberOfChannelsKey: 2,
            AVEncoderBitRateKey: 128_000,
        ]
        let aIn = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
        aIn.expectsMediaDataInRealTime = true
        guard writer.canAdd(aIn) else {
            throw NSError(domain: "LiteRecorder", code: 4,
                          userInfo: [NSLocalizedDescriptionKey: "无法添加音频轨"])
        }
        writer.add(aIn)

        guard writer.startWriting() else {
            throw writer.error ?? NSError(domain: "LiteRecorder", code: 5,
                                          userInfo: [NSLocalizedDescriptionKey: "启动写入失败"])
        }
        self.writer = writer
        self.videoInput = vIn
        self.audioInput = aIn
    }

    // MARK: - SCStreamOutput

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
                of type: SCStreamOutputType) {
        guard !stopped, sampleBuffer.isValid else { return }

        switch type {
        case .screen:
            guard isCompleteFrame(sampleBuffer) else { return }
            lastVideoSample = sampleBuffer
            append(sampleBuffer, to: videoInput)
        case .audio:
            let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
            if pts.isValid { lastAudioPTS = pts }
            append(sampleBuffer, to: audioInput)
        default:
            break
        }
    }

    private func isCompleteFrame(_ sb: CMSampleBuffer) -> Bool {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]],
              let first = attachments.first,
              let raw = first[.status] as? Int,
              let status = SCFrameStatus(rawValue: raw) else { return false }
        return status == .complete
    }

    private func append(_ sb: CMSampleBuffer, to input: AVAssetWriterInput?) {
        guard let input = input, let writer = writer else { return }
        let pts = CMSampleBufferGetPresentationTimeStamp(sb)
        if !sessionStarted {
            writer.startSession(atSourceTime: pts)
            sessionStarted = true
            sessionStartPTS = pts
        }
        if pts < sessionStartPTS { return }
        // 视频帧 PTS 必须严格递增，否则 AVAssetWriter 会失败
        if input === videoInput, lastVideoPTS.isValid, pts <= lastVideoPTS { return }
        guard input.isReadyForMoreMediaData else { return }
        if !input.append(sb) {
            if !appendFailed {
                appendFailed = true
                let e = writer.error as NSError?
                print("⚠️ 写入样本失败：\(e?.localizedDescription ?? "未知错误") (domain=\(e?.domain ?? "-"), code=\(e?.code ?? -1))")
            }
            return
        }
        if input === videoInput {
            lastVideoPTS = pts
        }
    }

    // MARK: - 静止画面补帧

    private func hostNow() -> CMTime {
        if lastAudioPTS.isValid { return lastAudioPTS }
        return CMClockGetTime(CMClockGetHostTimeClock())
    }

    private func appendIdleFrameIfNeeded() {
        guard !stopped, sessionStarted, lastVideoSample != nil else { return }
        let now = hostNow()
        if lastVideoPTS.isValid,
           now <= CMTimeAdd(lastVideoPTS, CMTime(seconds: 0.4, preferredTimescale: 600)) {
            return
        }
        appendDuplicateFrame(at: now)
    }

    private func appendDuplicateFrame(at time: CMTime) {
        guard sessionStarted, time.isValid, time >= sessionStartPTS else { return }
        guard let last = lastVideoSample, let input = videoInput else { return }
        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: CMTimeScale(RecordingSession.fps)),
            presentationTimeStamp: time,
            decodeTimeStamp: .invalid)
        var copy: CMSampleBuffer?
        let status = CMSampleBufferCreateCopyWithNewTiming(
            allocator: kCFAllocatorDefault,
            sampleBuffer: last,
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
            sampleBufferOut: &copy)
        if status == noErr, let dup = copy {
            append(dup, to: input)
        }
    }

    // MARK: - SCStreamDelegate

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        print("⚠️ 采集意外中断：\(error.localizedDescription)")
        DispatchQueue.main.async { [weak self] in
            self?.onUnexpectedStop?()
        }
    }

    // MARK: - Stop

    /// 停止录制、完成写盘、混音合并。返回最终文件路径。
    func stop() async -> URL? {
        isStopping = true

        if let stream = stream {
            try? await stream.stopCapture()
            self.stream = nil
        }

        let writerCompleted: Bool = await withCheckedContinuation { cont in
            sampleQueue.async {
                self.stopped = true
                self.idleTimer?.cancel()
                self.idleTimer = nil
                if self.sessionStarted {
                    self.appendDuplicateFrame(at: self.hostNow())
                }
                guard let writer = self.writer, writer.status == .writing else {
                    cont.resume(returning: self.writer?.status == .completed)
                    return
                }
                self.videoInput?.markAsFinished()
                self.audioInput?.markAsFinished()
                writer.finishWriting {
                    cont.resume(returning: writer.status == .completed)
                }
            }
        }

        let hadMic = mic.running
        mic.stop()

        guard writerCompleted else {
            let err = self.writer?.error as NSError?
            print("❌ 写入视频失败：\(err?.localizedDescription ?? "未知错误") (status=\(self.writer?.status.rawValue ?? -1), domain=\(err?.domain ?? "-"), code=\(err?.code ?? -1))")
            cleanupTemp()
            return nil
        }
        self.writer = nil

        do {
            if hadMic, FileManager.default.fileExists(atPath: micURL.path) {
                try await Merger.merge(video: tempURL, mic: micURL, output: finalURL)
                try? FileManager.default.removeItem(at: tempURL)
                try? FileManager.default.removeItem(at: micURL)
            } else {
                try? FileManager.default.removeItem(at: finalURL)
                try FileManager.default.moveItem(at: tempURL, to: finalURL)
            }
            return finalURL
        } catch {
            print("⚠️ 合并音频失败：\(error.localizedDescription)。保留原始视频（仅系统声音）。")
            if FileManager.default.fileExists(atPath: tempURL.path) {
                try? FileManager.default.removeItem(at: finalURL)
                try? FileManager.default.moveItem(at: tempURL, to: finalURL)
            }
            return FileManager.default.fileExists(atPath: finalURL.path) ? finalURL : nil
        }
    }

    private func cleanupTemp() {
        try? FileManager.default.removeItem(at: tempURL)
        try? FileManager.default.removeItem(at: micURL)
    }
}
