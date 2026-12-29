import Foundation
import AppKit
import CoreGraphics

enum Screenshot {

    /// 截主屏，存 PNG。返回文件路径。
    @discardableResult
    static func capture(to dir: URL) throws -> URL {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        guard let image = CGDisplayCreateImage(CGMainDisplayID()) else {
            throw NSError(domain: "LiteRecorder.Screenshot", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "截屏失败：请检查「屏幕录制」权限"])
        }
        let rep = NSBitmapImageRep(cgImage: image)
        guard let data = rep.representation(using: .png, properties: [:]) else {
            throw NSError(domain: "LiteRecorder.Screenshot", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "PNG 编码失败"])
        }

        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyy-MM-dd_HHmmss"
        let stamp = df.string(from: Date())
        var url = dir.appendingPathComponent("shot_\(stamp).png")
        var i = 1
        while FileManager.default.fileExists(atPath: url.path) {
            url = dir.appendingPathComponent("shot_\(stamp)_\(i).png")
            i += 1
        }
        try data.write(to: url)
        return url
    }
}
