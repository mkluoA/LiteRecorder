import Foundation
import AVFoundation

/// 把系统音频视频轨 + 麦克风音轨用 AVAudioMix 混成一条音轨，导出为 .mov。
enum Merger {

    static func merge(video: URL, mic: URL, output: URL) async throws {
        let comp = AVMutableComposition()
        let vAsset = AVURLAsset(url: video)
        let micAsset = AVURLAsset(url: mic)

        let total = try await vAsset.load(.duration)
        guard total > .zero else {
            throw NSError(domain: "LiteRecorder.Merger", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "视频时长为 0"])
        }
        guard let srcVideo = try await vAsset.loadTracks(withMediaType: .video).first else {
            throw NSError(domain: "LiteRecorder.Merger", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "视频里没有画面轨"])
        }
        guard let vTrack = comp.addMutableTrack(withMediaType: .video,
                                                preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw NSError(domain: "LiteRecorder.Merger", code: 3,
                          userInfo: [NSLocalizedDescriptionKey: "无法创建视频轨"])
        }
        let vRange = try await srcVideo.load(.timeRange)
        let videoDur = CMTimeMinimum(vRange.duration, total)
        try vTrack.insertTimeRange(CMTimeRange(start: .zero, duration: videoDur),
                                   of: srcVideo, at: .zero)

        // 视频轨比总时长短时：把最后 1/30 秒画面反复插入补足（冻结最后一帧）
        if videoDur < total {
            let slice = CMTime(value: 1, timescale: 30)
            if vRange.duration > slice {
                let sliceStart = CMTimeSubtract(CMTimeAdd(vRange.start, vRange.duration), slice)
                var at = videoDur
                var safety = 0
                while at < total && safety < 200000 {
                    let d = CMTimeMinimum(slice, CMTimeSubtract(total, at))
                    try vTrack.insertTimeRange(CMTimeRange(start: sliceStart, duration: d),
                                               of: srcVideo, at: at)
                    at = CMTimeAdd(at, d)
                    safety += 1
                }
            }
        }

        var params: [AVMutableAudioMixInputParameters] = []

        // 系统声音
        if let srcAudio = try await vAsset.loadTracks(withMediaType: .audio).first,
           let aTrack = comp.addMutableTrack(withMediaType: .audio,
                                             preferredTrackID: kCMPersistentTrackID_Invalid) {
            let aRange = try await srcAudio.load(.timeRange)
            let aDur = CMTimeMinimum(aRange.duration, total)
            try aTrack.insertTimeRange(CMTimeRange(start: .zero, duration: aDur),
                                       of: srcAudio, at: .zero)
            let p = AVMutableAudioMixInputParameters(track: aTrack)
            p.setVolume(1.0, at: .zero)
            params.append(p)
        }

        // 麦克风
        if let srcMic = try await micAsset.loadTracks(withMediaType: .audio).first {
            let micDuration = try await micAsset.load(.duration)
            let d = CMTimeMinimum(micDuration, total)
            if d > .zero,
               let mTrack = comp.addMutableTrack(withMediaType: .audio,
                                                 preferredTrackID: kCMPersistentTrackID_Invalid) {
                try mTrack.insertTimeRange(CMTimeRange(start: .zero, duration: d),
                                           of: srcMic, at: .zero)
                let p = AVMutableAudioMixInputParameters(track: mTrack)
                p.setVolume(1.0, at: .zero)
                params.append(p)
            }
        }

        let mix = AVMutableAudioMix()
        mix.inputParameters = params

        guard let export = AVAssetExportSession(asset: comp,
                                                presetName: AVAssetExportPresetHighestQuality) else {
            throw NSError(domain: "LiteRecorder.Merger", code: 4,
                          userInfo: [NSLocalizedDescriptionKey: "无法创建导出器"])
        }
        export.outputURL = output
        export.outputFileType = .mov
        export.audioMix = mix

        try? FileManager.default.removeItem(at: output)

        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            export.exportAsynchronously {
                if export.status == .completed {
                    cont.resume()
                } else {
                    let e = export.error ?? NSError(domain: "LiteRecorder.Merger", code: 5,
                        userInfo: [NSLocalizedDescriptionKey: "导出失败 (status \(export.status.rawValue))"])
                    cont.resume(throwing: e)
                }
            }
        }
    }
}
