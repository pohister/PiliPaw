import CoreImage
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

actor FrameCapture {
    private let context = CIContext(options: [.cacheIntermediates: false])
    func collect(engine: VideoEngine, animated: Bool) async throws -> Data {
        let frames = animated ? 30 : 1
        let result = NSMutableData()
        let type = animated ? UTType.gif : UTType.png
        guard let file = CGImageDestinationCreateWithData(result, type.identifier as CFString, frames, nil) else {
            throw ClientError("无法创建图像")
        }
        if animated {
            CGImageDestinationSetProperties(
                file, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        }
        let start = ContinuousClock.now
        for index in 0..<frames {
            if index > 0 {
                try await Task.sleep(until: start.advanced(by: .milliseconds(100 * index)), clock: .continuous)
            }
            try autoreleasepool {
                guard var image = engine.currentImage() else { throw ClientError("画面已关闭或尚未解码") }
                if animated {
                    let scale = min(1, 720 / max(image.extent.width, image.extent.height))
                    image = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
                }
                guard let bitmap = context.createCGImage(image, from: image.extent.integral) else {
                    throw ClientError("无法读取视频画面")
                }
                let properties = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.1]] as CFDictionary
                CGImageDestinationAddImage(file, bitmap, animated ? properties : nil)
            }
        }
        guard CGImageDestinationFinalize(file) else { throw ClientError("图像编码失败") }
        return result as Data
    }
}
