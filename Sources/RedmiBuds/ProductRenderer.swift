import Foundation
import ImageIO
import Metal
#if canImport(BudsCore)
import BudsCore
#endif

/// Release apps only load resources from the signed bundle. The unpackaged
/// debug executable and the standalone render tool also run from a checkout.
enum ProductResource: String {
    case artwork = "Glacier.png"
    case shader = "Buds.metal"

    var url: URL? {
        if let file = Bundle.main.url(forResource: rawValue, withExtension: nil) { return file }
        #if DEBUG || !canImport(BudsCore)
        return URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Resources").appendingPathComponent(rawValue)
        #else
        return nil
        #endif
    }

    /// Smoke-test the real lookup path without requiring a GPU or a display.
    static func validate() -> Bool {
        guard let imageFile = artwork.url,
              let source = CGImageSourceCreateWithURL(imageFile as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              image.width == 600, image.height == 600,
              let shaderFile = shader.url,
              let code = try? String(contentsOf: shaderFile, encoding: .utf8) else { return false }
        return code.contains("screenTriangle") && code.contains("budsFragment")
    }
}

/// One pipeline is shared between the transparent view and export tests.
final class ProductRenderer {
    let device: MTLDevice
    let queue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState

    enum Failure: Error { case noDevice, missingShader }

    init() throws {
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue() else { throw Failure.noDevice }
        self.device = device
        self.queue = queue
        guard let file = ProductResource.shader.url else { throw Failure.missingShader }
        let source = try String(contentsOf: file, encoding: .utf8)
        let library = try device.makeLibrary(source: source, options: nil)
        let spec = MTLRenderPipelineDescriptor()
        spec.vertexFunction = library.makeFunction(name: "screenTriangle")
        spec.fragmentFunction = library.makeFunction(name: "budsFragment")
        spec.colorAttachments[0].pixelFormat = .bgra8Unorm
        guard spec.vertexFunction != nil, spec.fragmentFunction != nil else { throw Failure.missingShader }
        pipeline = try device.makeRenderPipelineState(descriptor: spec)
    }

    func encode(_ pose: BudsPose, to texture: MTLTexture, samples: Int) -> MTLCommandBuffer? {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0)
        pass.colorAttachments[0].storeAction = .store
        guard let commands = queue.makeCommandBuffer(),
              let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return nil }
        encoder.setRenderPipelineState(pipeline)
        let width = texture.width, height = texture.height
        let uniforms = pose.uniforms(width: width, height: height, samples: samples)
        // Skip ray marching the transparent margins. In Buds.metal the shadow
        // is centred 0.9 mm below the projected base. Its 8-bit alpha rounds
        // to zero beyond 42 × 6.3 mm. Leave room for all subpixel samples.
        let pixelsPerMM = Float(height) / pose.scale
        let base = (27.8 + pose.focus) * uniforms[1].z
        let side = max(0, Int(Float(width) / 2 - 43 * pixelsPerMM))
        let bottom = max(0, Int(Float(height) / 2 - (base + 7.8) * pixelsPerMM))
        encoder.setScissorRect(MTLScissorRect(x: side, y: 0, width: width - 2 * side, height: height - bottom))
        uniforms.withUnsafeBytes { bytes in
            encoder.setFragmentBytes(bytes.baseAddress!, length: bytes.count, index: 0)
        }
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        return commands
    }
}
