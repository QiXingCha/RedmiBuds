import Foundation
import CoreGraphics
import ImageIO
import Metal

/// Standalone geometry and performance check. No Bluetooth or windows.
@main struct TurntableCheck {
    static func main() {
        do { try render() } catch { print(error); exit(1) }
    }

    static func render() throws {
        let args = Array(CommandLine.arguments.dropFirst())
        let artwork = args.first == "--artwork"
        let timeline = args.dropFirst(2).compactMap(Double.init).filter { $0.isFinite && $0 >= 0 }
        guard args.count >= 2, artwork ? args.count == 2 : timeline.count == args.count - 2,
              let n = artwork ? 4 : Int(args[1]), [1, 2, 4].contains(n) else {
            print("请运行 render.sh --artwork 或 render.sh 输出目录 采样数(1/2/4) [时间点（秒）…]")
            exit(64)
        }
        let folder = URL(fileURLWithPath: args[artwork ? 1 : 0], isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let renderer = try ProductRenderer()
        let w = artwork ? 600 : 536, h = artwork ? 600 : 408
        let spec = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false)
        spec.storageMode = .shared
        spec.usage = [.renderTarget]
        guard let texture = renderer.device.makeTexture(descriptor: spec) else {
            throw ProductRenderer.Failure.noDevice
        }
        var tour = Choreography()
        // Use the neutral light for a still shared by all connection states.
        tour.show(artwork ? .waiting : .preview, at: 0, new: true)
        let times = artwork ? [1.20] : (timeline.isEmpty ? (0..<120).map { Double($0)/36 } : timeline)
        var costs = [Double]()
        for (i,t) in times.enumerated() {
            try autoreleasepool {
                guard let buffer = renderer.encode(tour.pose(at: t), to: texture, samples: n) else {
                    throw ProductRenderer.Failure.noDevice
                }
                buffer.commit()
                buffer.waitUntilCompleted()
                if let error = buffer.error { throw error }
                costs.append(1000 * (buffer.gpuEndTime - buffer.gpuStartTime))
                guard artwork || !timeline.isEmpty else { return }
                let color = CGColorSpace(name: CGColorSpace.sRGB)!
                let info: UInt32 = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
                guard let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 4*w,
                                              space: color, bitmapInfo: info), let pixels = context.data else {
                    throw CocoaError(.fileWriteUnknown)
                }
                texture.getBytes(pixels, bytesPerRow: 4*w, from: MTLRegionMake2D(0,0,w,h), mipmapLevel: 0)
                let data = NSMutableData()
                guard let image = context.makeImage(),
                      let output = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil)
                else { throw CocoaError(.fileWriteUnknown) }
                CGImageDestinationAddImage(output, image, nil)
                guard CGImageDestinationFinalize(output) else { throw CocoaError(.fileWriteUnknown) }
                let name = artwork ? ProductResource.artwork.rawValue : String(format: "frame%03d.png", i)
                try data.write(to: folder.appendingPathComponent(name), options: .atomic)
            }
        }
        let sorted = costs.sorted()
        print("采样数", n, "测试帧数", times.count, "中位 GPU 耗时", sorted[sorted.count/2],
              "P95", sorted[sorted.count*95/100], "最长", sorted.last!)
    }
}
