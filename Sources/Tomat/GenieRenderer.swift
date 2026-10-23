import AppKit
import CoreGraphics
import Metal
import simd

/// Draws the genie mesh with a single triangle strip. The load action is a fully transparent
/// clear, so pixels the mesh does not cover stay clear instead of white.
@MainActor
final class GenieRenderer {
    private let device: MTLDevice
    private let queue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState
    private var texture: MTLTexture?
    /// The command buffer keeps using this after `present` returns. Replaced on the next draw.
    private var retainedVertices: MTLBuffer?
    let scale: CGFloat
    /// `no-device`, `no-queue`, `shader`, or `pipeline` when `init` returns nil.
    static var lastBootError = ""
    static var lastBootDetail = ""

    init?(scale: CGFloat) {
        Self.lastBootError = ""
        Self.lastBootDetail = ""
        guard let device = MTLCreateSystemDefaultDevice() else {
            Self.lastBootError = "no-device"
            return nil
        }
        guard let queue = device.makeCommandQueue() else {
            Self.lastBootError = "no-queue"
            return nil
        }
        self.device = device
        self.queue = queue
        self.scale = max(scale, CGFloat(1))
        guard let pipeline = Self.makePipeline(device: device) else {
            if Self.lastBootError.isEmpty { Self.lastBootError = "pipeline" }
            return nil
        }
        self.pipeline = pipeline
    }

    @discardableResult
    func upload(_ image: CGImage) -> Bool {
        guard let packed = Self.topDownRGBA(image) else { return false }
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm,
            width: packed.width,
            height: packed.height,
            mipmapped: false
        )
        desc.usage = [.shaderRead]
        desc.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: desc) else { return false }
        let wrote = packed.bytes.withUnsafeBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return false }
            texture.replace(
                region: MTLRegionMake2D(0, 0, packed.width, packed.height),
                mipmapLevel: 0,
                withBytes: base,
                bytesPerRow: packed.width * 4
            )
            return true
        }
        guard wrote else { return false }
        self.texture = texture
        return true
    }

    func configure(_ layer: CAMetalLayer, pointSize: CGSize) {
        layer.device = device
        layer.pixelFormat = .rgba8Unorm
        layer.framebufferOnly = false
        layer.isOpaque = false
        layer.drawsAsynchronously = false
        layer.contentsScale = scale
        layer.presentsWithTransaction = true
        let width = max(Int(ceil(Double(pointSize.width * scale))), 1)
        let height = max(Int(ceil(Double(pointSize.height * scale))), 1)
        layer.drawableSize = CGSize(width: width, height: height)
    }

    /// Present into the layer. Call inside a CATransaction; the drawable shows up on flush.
    @discardableResult
    func present(_ vertices: [GenieVertex], on layer: CAMetalLayer, pointSize: CGSize, opacity: CGFloat) -> Bool {
        guard let drawable = layer.nextDrawable() else { return false }
        guard let buffer = commandBuffer(vertices: vertices, target: drawable.texture, pointSize: pointSize, opacity: opacity) else {
            return false
        }
        buffer.commit()
        buffer.waitUntilScheduled()
        drawable.present()
        return true
    }

    /// Same pipeline, into a texture this process can read back. `whiteOutside` counts opaque
    /// white pixels the mesh does not cover.
    func renderOffscreen(_ vertices: [GenieVertex], pointSize: CGSize, opacity: CGFloat) -> (image: CGImage, whiteOutside: Int)? {
        let pixelWidth = max(Int(ceil(Double(pointSize.width * scale))), 1)
        let pixelHeight = max(Int(ceil(Double(pointSize.height * scale))), 1)
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm,
            width: pixelWidth,
            height: pixelHeight,
            mipmapped: false
        )
        desc.usage = [.renderTarget]
        desc.storageMode = .private
        let bytesPerRow = (pixelWidth * 4 + 255) / 256 * 256
        guard let target = device.makeTexture(descriptor: desc),
              let buffer = commandBuffer(vertices: vertices, target: target, pointSize: pointSize, opacity: opacity),
              let readback = device.makeBuffer(length: bytesPerRow * pixelHeight, options: .storageModeShared),
              let blit = buffer.makeBlitCommandEncoder() else {
            return nil
        }
        blit.copy(
            from: target,
            sourceSlice: 0,
            sourceLevel: 0,
            sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
            sourceSize: MTLSize(width: pixelWidth, height: pixelHeight, depth: 1),
            to: readback,
            destinationOffset: 0,
            destinationBytesPerRow: bytesPerRow,
            destinationBytesPerImage: bytesPerRow * pixelHeight
        )
        blit.endEncoding()
        buffer.commit()
        buffer.waitUntilCompleted()
        if buffer.status != .completed { return nil }
        var bytes = [UInt8](repeating: 0, count: pixelWidth * pixelHeight * 4)
        let source = readback.contents()
        bytes.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress else { return }
            for row in 0..<pixelHeight {
                base.advanced(by: row * pixelWidth * 4).copyMemory(
                    from: source.advanced(by: row * bytesPerRow),
                    byteCount: pixelWidth * 4
                )
            }
        }
        let white = Self.whiteOutsideMesh(
            bytes: bytes,
            width: pixelWidth,
            height: pixelHeight,
            scale: scale,
            vertices: vertices
        )
        guard let image = Self.image(bytes: bytes, width: pixelWidth, height: pixelHeight) else { return nil }
        return (image, white)
    }

    private func commandBuffer(vertices: [GenieVertex], target: MTLTexture, pointSize: CGSize, opacity: CGFloat) -> MTLCommandBuffer? {
        guard pointSize.width > 1, pointSize.height > 1, !vertices.isEmpty, let source = texture else { return nil }
        guard let buffer = queue.makeCommandBuffer(), let encoder = renderEncoder(buffer: buffer, target: target) else { return nil }
        var gpu: [GPUVertex] = []
        gpu.reserveCapacity(vertices.count)
        for vertex in vertices {
            gpu.append(GPUVertex(
                x: Float(vertex.x),
                y: Float(vertex.y),
                u: Float(vertex.u),
                v: Float(vertex.v)
            ))
        }
        guard let vertexBuffer = device.makeBuffer(
            bytes: gpu,
            length: MemoryLayout<GPUVertex>.stride * gpu.count,
            options: .storageModeShared
        ) else {
            encoder.endEncoding()
            return nil
        }
        retainedVertices = vertexBuffer
        encoder.setRenderPipelineState(pipeline)
        encoder.setCullMode(.none)
        encoder.setVertexBuffer(vertexBuffer, offset: 0, index: 0)
        var view = SIMD2<Float>(Float(pointSize.width), Float(pointSize.height))
        encoder.setVertexBytes(&view, length: MemoryLayout<SIMD2<Float>>.stride, index: 1)
        var fade = Float(min(CGFloat(1), max(CGFloat(0), opacity)))
        encoder.setFragmentBytes(&fade, length: MemoryLayout<Float>.stride, index: 0)
        encoder.setFragmentTexture(source, index: 0)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: gpu.count)
        encoder.endEncoding()
        return buffer
    }

    private func renderEncoder(buffer: MTLCommandBuffer, target: MTLTexture) -> MTLRenderCommandEncoder? {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        return buffer.makeRenderCommandEncoder(descriptor: pass)
    }

    private static func makePipeline(device: MTLDevice) -> MTLRenderPipelineState? {
        let library: MTLLibrary
        do {
            library = try device.makeLibrary(source: shader, options: nil)
        } catch {
            lastBootError = "shader"
            let text = error.localizedDescription.replacingOccurrences(of: "\n", with: " ")
            lastBootDetail = String(text.prefix(200))
            return nil
        }
        guard let vertex = library.makeFunction(name: "genieVertex"),
              let fragment = library.makeFunction(name: "genieFragment") else {
            lastBootError = "shader"
            return nil
        }
        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = vertex
        desc.fragmentFunction = fragment
        desc.colorAttachments[0].pixelFormat = .rgba8Unorm
        desc.colorAttachments[0].isBlendingEnabled = true
        desc.colorAttachments[0].sourceRGBBlendFactor = .one
        desc.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
        desc.colorAttachments[0].sourceAlphaBlendFactor = .one
        desc.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha
        do {
            return try device.makeRenderPipelineState(descriptor: desc)
        } catch {
            lastBootError = "pipeline"
            let text = error.localizedDescription.replacingOccurrences(of: "\n", with: " ")
            lastBootDetail = String(text.prefix(200))
            return nil
        }
    }

    /// Packs the snapshot into RGBA8. The translate below flips the context, but the Mac frames
    /// still drew the Cocoa bottom row at the top of the mesh. The shader samples `1 - v`.
    private static func topDownRGBA(_ image: CGImage) -> (bytes: Data, width: Int, height: Int)? {
        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else { return nil }
        var data = Data(count: width * height * 4)
        let drew = data.withUnsafeMutableBytes { raw -> Bool in
            guard let ctx = CGContext(
                data: raw.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            ctx.translateBy(x: 0, y: CGFloat(height))
            ctx.scaleBy(x: 1, y: -1)
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drew else { return nil }
        return (data, width, height)
    }

    private static func image(bytes: [UInt8], width: Int, height: Int) -> CGImage? {
        let data = Data(bytes)
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        )
    }

    /// Opaque white (premultiplied) that the strip does not cover. A 2px halo is treated as
    /// inside so a filtered edge does not count as a shard.
    private static func whiteOutsideMesh(bytes: [UInt8], width: Int, height: Int, scale: CGFloat, vertices: [GenieVertex]) -> Int {
        guard width > 0, height > 0, bytes.count >= width * height * 4 else { return 0 }
        var mask = [UInt8](repeating: 0, count: width * height)
        if vertices.count >= 3 {
            var index = 0
            while index + 2 < vertices.count {
                fill(
                    mask: &mask,
                    width: width,
                    height: height,
                    scale: scale,
                    a: vertices[index],
                    b: vertices[index + 1],
                    c: vertices[index + 2]
                )
                index += 1
            }
        }
        dilate(&mask, width: width, height: height, radius: 2)
        var white = 0
        var pixel = 0
        while pixel < width * height {
            if mask[pixel] == 0 {
                let base = pixel * 4
                let r = bytes[base]
                let g = bytes[base + 1]
                let b = bytes[base + 2]
                let a = bytes[base + 3]
                if r > 250, g > 250, b > 250, a > 250 { white += 1 }
            }
            pixel += 1
        }
        return white
    }

    private static func fill(mask: inout [UInt8], width: Int, height: Int, scale: CGFloat, a: GenieVertex, b: GenieVertex, c: GenieVertex) {
        let safe = max(scale, CGFloat(1))
        func px(_ x: CGFloat) -> Int { Int(floor(Double(x * safe))) }
        func py(_ y: CGFloat) -> Int { Int(floor(Double((CGFloat(height) / safe - y) * safe))) }
        let minX = max(min(px(a.x), px(b.x), px(c.x)) - 1, 0)
        let maxX = min(max(px(a.x), px(b.x), px(c.x)) + 1, width - 1)
        let minY = max(min(py(a.y), py(b.y), py(c.y)) - 1, 0)
        let maxY = min(max(py(a.y), py(b.y), py(c.y)) + 1, height - 1)
        if minX > maxX || minY > maxY { return }
        let pointHeight = CGFloat(height) / safe
        var row = minY
        while row <= maxY {
            let y = pointHeight - (CGFloat(row) + CGFloat(0.5)) / safe
            var col = minX
            while col <= maxX {
                let x = (CGFloat(col) + CGFloat(0.5)) / safe
                if contains(x: x, y: y, a: a, b: b, c: c) {
                    mask[row * width + col] = 1
                }
                col += 1
            }
            row += 1
        }
    }

    private static func contains(x: CGFloat, y: CGFloat, a: GenieVertex, b: GenieVertex, c: GenieVertex) -> Bool {
        let v0x = c.x - a.x
        let v0y = c.y - a.y
        let v1x = b.x - a.x
        let v1y = b.y - a.y
        let v2x = x - a.x
        let v2y = y - a.y
        let dot00 = v0x * v0x + v0y * v0y
        let dot01 = v0x * v1x + v0y * v1y
        let dot02 = v0x * v2x + v0y * v2y
        let dot11 = v1x * v1x + v1y * v1y
        let dot12 = v1x * v2x + v1y * v2y
        let denom = dot00 * dot11 - dot01 * dot01
        if denom.magnitude < CGFloat(0.0000001) { return false }
        let inv = 1 / denom
        let bu = (dot11 * dot02 - dot01 * dot12) * inv
        let bv = (dot00 * dot12 - dot01 * dot02) * inv
        return bu >= CGFloat(-0.02) && bv >= CGFloat(-0.02) && bu + bv <= CGFloat(1.02)
    }

    private static func dilate(_ mask: inout [UInt8], width: Int, height: Int, radius: Int) {
        let source = mask
        var row = 0
        while row < height {
            var col = 0
            while col < width {
                if source[row * width + col] == 1 {
                    var dy = -radius
                    while dy <= radius {
                        let yy = row + dy
                        if yy >= 0, yy < height {
                            var dx = -radius
                            while dx <= radius {
                                let xx = col + dx
                                if xx >= 0, xx < width { mask[yy * width + xx] = 1 }
                                dx += 1
                            }
                        }
                        dy += 1
                    }
                }
                col += 1
            }
            row += 1
        }
    }

    private struct GPUVertex {
        var x: Float
        var y: Float
        var u: Float
        var v: Float
    }

    /// Positive NDC y is up, and the view's origin is the bottom left, so a point maps straight
    /// through. Mesh v = 0 is the top of the window; the shader flips it for the bitmap.
    private static let shader = """
    #include <metal_stdlib>
    using namespace metal;

    struct GenieIn {
        float x;
        float y;
        float u;
        float v;
    };

    struct GenieOut {
        float4 position [[position]];
        float2 uv;
    };

    vertex GenieOut genieVertex(const device GenieIn* verts [[buffer(0)]],
                                constant float2* view [[buffer(1)]],
                                uint id [[vertex_id]]) {
        GenieIn in = verts[id];
        float2 size = *view;
        float2 ndc = float2(in.x / size.x, in.y / size.y) * 2.0 - 1.0;
        GenieOut out;
        out.position = float4(ndc, 0.0, 1.0);
        // Mesh v=0 is the top of the window. The uploaded bitmap's first row is the Cocoa
        // bottom, so sample the other end or the digits draw upside down.
        out.uv = float2(in.u, 1.0 - in.v);
        return out;
    }

    fragment float4 genieFragment(GenieOut in [[stage_in]],
                                  texture2d<float> tex [[texture(0)]],
                                  constant float* opacity [[buffer(0)]]) {
        constexpr sampler s(mag_filter::linear, min_filter::linear, address::clamp_to_edge);
        return tex.sample(s, in.uv) * (*opacity);
    }
    """
}
