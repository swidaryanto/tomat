import AppKit
import CoreGraphics
import Metal
import simd

/// One offscreen frame. `partialAlpha` counts pixels that are neither clear nor opaque,
/// which is how an antialiased silhouette shows up after the resolve.
struct GenieRaster {
    var image: CGImage
    var whiteOutside: Int
    var partialAlpha: Int
    /// Alpha of the window's top-left corner in this image. -1 when the corner was not sampled.
    var cornerAlpha: Int
}

/// Draws the genie mesh with a single triangle strip. The load action is a fully transparent
/// clear, so pixels the mesh does not cover stay clear instead of white.
@MainActor
final class GenieRenderer {
    private static let sampleCount = 4
    /// 128 columns plus the closing edge, bottom and top.
    private static let vertexCapacity = (128 + 1) * 2

    private let device: MTLDevice
    private let queue: MTLCommandQueue
    private let pipelineMSAA: MTLRenderPipelineState
    private let pipelineDirect: MTLRenderPipelineState
    private var texture: MTLTexture?
    /// Three copies so a frame can be in flight while the next one is filled.
    private let vertexRing: [MTLBuffer]
    private var ringIndex = 0
    private var sampleTexture: MTLTexture?
    private var sampleWidth = 0
    private var sampleHeight = 0
    /// The last buffer submitted. Offscreen readback waits for it so the two passes do not share the MSAA texture.
    private var inflight: MTLCommandBuffer?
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
        guard let msaa = Self.makePipeline(device: device, samples: Self.sampleCount),
              let direct = Self.makePipeline(device: device, samples: 1) else {
            if Self.lastBootError.isEmpty { Self.lastBootError = "pipeline" }
            return nil
        }
        self.pipelineMSAA = msaa
        self.pipelineDirect = direct
        var ring: [MTLBuffer] = []
        let length = MemoryLayout<GPUVertex>.stride * Self.vertexCapacity
        for _ in 0..<3 {
            guard let buffer = device.makeBuffer(length: length, options: .storageModeShared) else {
                Self.lastBootError = "buffer"
                return nil
            }
            ring.append(buffer)
        }
        self.vertexRing = ring
        warm()
    }

    /// `cornerRadius` is in points. The bitmap keeps that curve as transparent alpha.
    @discardableResult
    func upload(_ image: CGImage, cornerRadius: CGFloat, pointWidth: CGFloat) -> Bool {
        guard let packed = Self.straightRGBA(image, cornerRadius: cornerRadius, pointWidth: pointWidth) else { return false }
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
        // The multisample target exists before the first drawable, so frame 0 does not allocate it.
        _ = multisampleTexture(width: width, height: height)
    }

    /// Present into the layer. Call inside a CATransaction; the drawable shows up on flush.
    /// `sync` waits until the buffer is scheduled. Only the handoff frame needs that. Waiting
    /// on every frame stalls the display link and shows up as a multi-hundred-millisecond gap.
    @discardableResult
    func present(_ vertices: [GenieVertex], on layer: CAMetalLayer, pointSize: CGSize, opacity: CGFloat, sync: Bool) -> Bool {
        guard let drawable = layer.nextDrawable() else { return false }
        guard let buffer = commandBuffer(vertices: vertices, target: drawable.texture, pointSize: pointSize, opacity: opacity) else {
            return false
        }
        inflight = buffer
        buffer.commit()
        if sync {
            buffer.waitUntilScheduled()
        }
        drawable.present()
        return true
    }

    /// Same pipeline, into a texture this process can read back. `whiteOutside` counts opaque
    /// white pixels the mesh does not cover. `corner` is the window rect in the same point space
    /// as the vertices; its top-left pixel is sampled for the rounded-corner check.
    func renderOffscreen(_ vertices: [GenieVertex], pointSize: CGSize, opacity: CGFloat, corner: CGRect? = nil) -> GenieRaster? {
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
        // The on-screen pass may still be using the multisample texture.
        inflight?.waitUntilCompleted()
        inflight = nil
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
        let partial = Self.edgeFeather(
            bytes: bytes,
            width: pixelWidth,
            height: pixelHeight,
            scale: scale,
            vertices: vertices
        )
        let cornerAlpha = Self.cornerAlpha(bytes: bytes, width: pixelWidth, height: pixelHeight, pointSize: pointSize, corner: corner)
        guard let image = Self.image(bytes: bytes, width: pixelWidth, height: pixelHeight) else { return nil }
        return GenieRaster(image: image, whiteOutside: white, partialAlpha: partial, cornerAlpha: cornerAlpha)
    }

    private func commandBuffer(vertices: [GenieVertex], target: MTLTexture, pointSize: CGSize, opacity: CGFloat) -> MTLCommandBuffer? {
        guard pointSize.width > 1, pointSize.height > 1, !vertices.isEmpty, let source = texture else { return nil }
        let count = min(vertices.count, Self.vertexCapacity)
        guard count >= 3, let buffer = queue.makeCommandBuffer() else { return nil }
        let vertexBuffer = vertexRing[ringIndex]
        ringIndex = (ringIndex + 1) % vertexRing.count
        let ptr = vertexBuffer.contents().bindMemory(to: GPUVertex.self, capacity: count)
        for index in 0..<count {
            let vertex = vertices[index]
            ptr[index] = GPUVertex(
                x: Float(vertex.x),
                y: Float(vertex.y),
                u: Float(vertex.u),
                v: Float(vertex.v)
            )
        }
        let samples = multisampleTexture(width: target.width, height: target.height)
        guard let encoder = renderEncoder(buffer: buffer, target: target, samples: samples) else { return nil }
        encoder.setRenderPipelineState(samples == nil ? pipelineDirect : pipelineMSAA)
        encoder.setCullMode(.none)
        encoder.setVertexBuffer(vertexBuffer, offset: 0, index: 0)
        var view = SIMD2<Float>(Float(pointSize.width), Float(pointSize.height))
        encoder.setVertexBytes(&view, length: MemoryLayout<SIMD2<Float>>.stride, index: 1)
        var fade = Float(min(CGFloat(1), max(CGFloat(0), opacity)))
        encoder.setFragmentBytes(&fade, length: MemoryLayout<Float>.stride, index: 0)
        encoder.setFragmentTexture(source, index: 0)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: count)
        encoder.endEncoding()
        return buffer
    }

    /// 4x target for this drawable size, created before the first frame and reused.
    private func multisampleTexture(width: Int, height: Int) -> MTLTexture? {
        guard width > 0, height > 0 else { return nil }
        if let sampleTexture, sampleWidth == width, sampleHeight == height { return sampleTexture }
        let desc = MTLTextureDescriptor()
        desc.textureType = .type2DMultisample
        desc.pixelFormat = .rgba8Unorm
        desc.width = width
        desc.height = height
        desc.sampleCount = Self.sampleCount
        desc.usage = [.renderTarget]
        desc.storageMode = .private
        guard let texture = device.makeTexture(descriptor: desc) else { return nil }
        sampleTexture = texture
        sampleWidth = width
        sampleHeight = height
        return texture
    }

    private func renderEncoder(buffer: MTLCommandBuffer, target: MTLTexture, samples: MTLTexture?) -> MTLRenderCommandEncoder? {
        let pass = MTLRenderPassDescriptor()
        if let samples {
            pass.colorAttachments[0].texture = samples
            pass.colorAttachments[0].resolveTexture = target
            pass.colorAttachments[0].storeAction = .multisampleResolve
        } else {
            pass.colorAttachments[0].texture = target
            pass.colorAttachments[0].storeAction = .store
        }
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        return buffer.makeRenderCommandEncoder(descriptor: pass)
    }

    /// Compile both pipelines and clear a tiny target so the first animation frame does not pay for it.
    private func warm() {
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 4, height: 4, mipmapped: false)
        desc.usage = [.renderTarget]
        desc.storageMode = .private
        guard let samples = multisampleTexture(width: 4, height: 4),
              let target = device.makeTexture(descriptor: desc),
              let buffer = queue.makeCommandBuffer(),
              let encoder = renderEncoder(buffer: buffer, target: target, samples: samples) else { return }
        encoder.setRenderPipelineState(pipelineMSAA)
        encoder.endEncoding()
        buffer.commit()
        buffer.waitUntilCompleted()
        // The animation's drawable is a different size. Drop the 4px target so frame 0 allocates the real one.
        sampleTexture = nil
        sampleWidth = 0
        sampleHeight = 0
    }

    private static func makePipeline(device: MTLDevice, samples: Int) -> MTLRenderPipelineState? {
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
        desc.sampleCount = samples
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

    /// Packs the snapshot into RGBA8 without a y flip. The previous translate/scale turned the
    /// Mac digits upside down. `v` = 0 stays the top row. A rounded rect then clears the corners
    /// and antialiases that curve, so the window shape is in the alpha, not a hard rectangle.
    private static func straightRGBA(_ image: CGImage, cornerRadius: CGFloat, pointWidth: CGFloat) -> (bytes: Data, width: Int, height: Int)? {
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
            ctx.setShouldAntialias(true)
            ctx.setAllowsAntialiasing(true)
            ctx.interpolationQuality = .high
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height)))
            if cornerRadius > CGFloat(0.5), pointWidth > CGFloat(1) {
                let radius = min(cornerRadius * CGFloat(width) / pointWidth, min(CGFloat(width), CGFloat(height)) / 2)
                ctx.setBlendMode(.destinationIn)
                let rect = CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height))
                ctx.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
                ctx.fillPath()
            }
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

    /// Feathered crossings of the top silhouette. -1 when the edge was not on the image.
    /// An aliased edge steps from clear to solid in one pixel; MSAA leaves a partial pixel between.
    private static func edgeFeather(bytes: [UInt8], width: Int, height: Int, scale: CGFloat, vertices: [GenieVertex]) -> Int {
        guard width > 2, height > 2, vertices.count >= 4, bytes.count >= width * height * 4 else { return -1 }
        let safe = max(scale, CGFloat(1))
        var feather = 0
        var hard = 0
        var index = 1
        while index + 2 < vertices.count {
            let from = vertices[index]
            let to = vertices[index + 2]
            for step in 0..<4 {
                let u = CGFloat(step) / CGFloat(4)
                let x = from.x + (to.x - from.x) * u
                let y = from.y + (to.y - from.y) * u
                let col = Int(round(Double(x * safe)))
                let row = height - Int(round(Double(y * safe)))
                if col <= 0 || col >= width - 1 || row <= 3 || row >= height - 4 { continue }
                var sawClear = false
                var sawSolid = false
                var sawPartial = false
                var dy = -3
                while dy <= 3 {
                    let alpha = Int(bytes[((row + dy) * width + col) * 4 + 3])
                    if alpha < 16 {
                        sawClear = true
                    } else if alpha > 240 {
                        sawSolid = true
                    } else {
                        sawPartial = true
                    }
                    dy += 1
                }
                if sawClear, sawSolid {
                    if sawPartial { feather += 1 } else { hard += 1 }
                }
            }
            index += 2
        }
        if feather + hard == 0 { return -1 }
        return feather
    }

    /// Top-left pixel of `corner` in an image whose row 0 is the top. -1 when it cannot be sampled.
    private static func cornerAlpha(bytes: [UInt8], width: Int, height: Int, pointSize: CGSize, corner: CGRect?) -> Int {
        guard let corner, width > 1, height > 1, pointSize.width > 1, pointSize.height > 1 else { return -1 }
        let col = Int(round(Double(corner.minX / pointSize.width * CGFloat(width))))
        let rowFromBottom = corner.maxY / pointSize.height * CGFloat(height)
        let row = Int(round(Double(CGFloat(height) - rowFromBottom)))
        guard col >= 0, col < width, row >= 0, row < height else { return -1 }
        return Int(bytes[(row * width + col) * 4 + 3])
    }

    /// How many interior snapshot pixels disagree with the t = 0 render, upright and flipped.
    /// Both images are read as row 0 = top, which is how a CGImage displays.
    static func interiorMismatch(snapshot: CGImage, rendered: CGImage, window: CGRect, overlay: CGSize) -> (samples: Int, upright: Int, flipped: Int) {
        guard let snap = rasterTop(snapshot), let rend = rasterTop(rendered),
              overlay.width > 1, overlay.height > 1, snap.width > 8, snap.height > 8 else {
            return (0, 0, 0)
        }
        let left = Int(round(Double(window.minX / overlay.width * CGFloat(rend.width))))
        let top = Int(round(Double((overlay.height - window.maxY) / overlay.height * CGFloat(rend.height))))
        let scaleX = (window.width / overlay.width * CGFloat(rend.width)) / CGFloat(snap.width)
        let scaleY = (window.height / overlay.height * CGFloat(rend.height)) / CGFloat(snap.height)
        let inset = 4
        var samples = 0
        var upright = 0
        var flipped = 0
        var sy = inset
        while sy < snap.height - inset {
            var sx = inset
            while sx < snap.width - inset {
                let rx = left + Int(round(Double(CGFloat(sx) * scaleX)))
                let ry = top + Int(round(Double(CGFloat(sy) * scaleY)))
                let ryFlip = top + Int(round(Double(CGFloat(snap.height - 1 - sy) * scaleY)))
                if rx >= 0, rx < rend.width, ry >= 0, ry < rend.height, ryFlip >= 0, ryFlip < rend.height {
                    samples += 1
                    if !samePixel(snap.bytes, snap.width, sx, sy, rend.bytes, rend.width, rx, ry) { upright += 1 }
                    if !samePixel(snap.bytes, snap.width, sx, sy, rend.bytes, rend.width, rx, ryFlip) { flipped += 1 }
                }
                sx += 1
            }
            sy += 1
        }
        return (samples, upright, flipped)
    }

    private static func rasterTop(_ image: CGImage) -> (bytes: [UInt8], width: Int, height: Int)? {
        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else { return nil }
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let ok = bytes.withUnsafeMutableBytes { raw -> Bool in
            guard let ctx = CGContext(
                data: raw.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            // This copy is for the compare only. Flip so row 0 is the top of what the image displays.
            ctx.translateBy(x: 0, y: CGFloat(height))
            ctx.scaleBy(x: 1, y: -1)
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard ok else { return nil }
        return (bytes, width, height)
    }

    private static func samePixel(_ a: [UInt8], _ aw: Int, _ ax: Int, _ ay: Int, _ b: [UInt8], _ bw: Int, _ bx: Int, _ by: Int) -> Bool {
        let ai = (ay * aw + ax) * 4
        let bi = (by * bw + bx) * 4
        if a[ai + 3] < 10, b[bi + 3] < 10 { return true }
        for channel in 0..<4 {
            if abs(Int(a[ai + channel]) - Int(b[bi + channel])) > 28 { return false }
        }
        return true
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
    /// through. Mesh v = 0 is the top of the window and of the bitmap.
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
        // v = 0 is the top of the window and the top row of the bitmap. No second flip.
        out.uv = float2(in.u, in.v);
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
