import AppKit
import CoreGraphics
import Metal
import simd

/// One offscreen frame. `partialAlpha` counts pixels that are neither clear nor opaque,
/// which is how an antialiased silhouette shows up after the resolve.
struct GenieRaster {
    var image: CGImage
    /// Bounding box of the visible pixels, same orientation as `image`.
    var crop: CGImage?
    var whiteOutside: Int
    var partialAlpha: Int
    /// Alpha of the window's top-left corner in this image. -1 when the corner was not sampled.
    var cornerAlpha: Int
    /// Strongest alpha just below the window. -1 when it was not sampled. 0 means no shadow.
    var shadowAlpha: Int
    /// Largest one-pixel jump of the opaque top edge. -1 when the edge was not found.
    var stairJump: Int
}

/// Draws one indexed grid. Columns are shared edges; the shader fills the rows between them.
/// The load action is a fully transparent clear, so pixels the mesh does not cover stay clear.
@MainActor
final class GenieRenderer {
    private static let sampleCount = 4
    /// Column edges, including the closing edge. Rows are generated in the shader.
    private static let columnCapacity = GenieMesh.maxColumns + 1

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
    private var indexBuffer: MTLBuffer?
    private var indexCount = 0
    private var indexedColumns = -1
    private var indexedRows = -1
    /// Drawable pixel size that has already been presented, so the next hide does not allocate one.
    private var warmedWidth = 0
    private var warmedHeight = 0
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
        let length = MemoryLayout<GPUColumn>.stride * Self.columnCapacity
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
        guard let packed = Self.framedRGBA(image, cornerRadius: cornerRadius, pointWidth: pointWidth, scale: scale) else { return false }
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm,
            width: packed.width,
            height: packed.height,
            mipmapped: true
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
        guard let buffer = queue.makeCommandBuffer(), let blit = buffer.makeBlitCommandEncoder() else { return false }
        blit.generateMipmaps(for: texture)
        blit.endEncoding()
        buffer.commit()
        // Before the clock. The animation frames do not wait on this.
        buffer.waitUntilCompleted()
        guard buffer.status == .completed else { return false }
        self.texture = texture
        return true
    }

    func configure(_ layer: CAMetalLayer, pointSize: CGSize) {
        layer.device = device
        layer.pixelFormat = .rgba8Unorm
        layer.framebufferOnly = true
        layer.isOpaque = false
        layer.drawsAsynchronously = false
        layer.contentsScale = scale
        layer.maximumDrawableCount = 3
        layer.allowsNextDrawableTimeout = true
        let width = max(Int(ceil(Double(pointSize.width * scale))), 1)
        let height = max(Int(ceil(Double(pointSize.height * scale))), 1)
        let size = CGSize(width: width, height: height)
        // Assigning drawableSize throws away the pool. Skip it when the surface is already this size.
        if layer.drawableSize != size {
            layer.drawableSize = size
            warmedWidth = 0
            warmedHeight = 0
        }
        // The multisample target exists before the first drawable, so frame 0 does not allocate it.
        _ = multisampleTexture(width: width, height: height)
    }

    func invalidateWarm() {
        warmedWidth = 0
        warmedHeight = 0
    }

    func needsWarm(pointSize: CGSize) -> Bool {
        let width = max(Int(ceil(Double(pointSize.width * scale))), 1)
        let height = max(Int(ceil(Double(pointSize.height * scale))), 1)
        return width != warmedWidth || height != warmedHeight
    }

    /// Present a few empty frames so `nextDrawable` does not block on the first animated frame.
    /// Call before the display link starts measuring. `sync` waits here, outside the measured intervals.
    /// `columns` is the real grid, so the index buffer for that column count exists before the clock.
    func warm(_ columns: [GenieColumn], on layer: CAMetalLayer, pointSize: CGSize) {
        configure(layer, pointSize: pointSize)
        guard needsWarm(pointSize: pointSize) else { return }
        var ready = true
        for _ in 0..<2 {
            if !present(columns, on: layer, pointSize: pointSize, opacity: 0, sync: true) {
                ready = false
            }
        }
        guard ready else { return }
        let width = max(Int(ceil(Double(pointSize.width * scale))), 1)
        let height = max(Int(ceil(Double(pointSize.height * scale))), 1)
        warmedWidth = width
        warmedHeight = height
    }

    /// Present into the layer. Call inside a CATransaction; the drawable shows up on flush.
    /// `sync` waits until the buffer is scheduled. Only the handoff frame needs that. Waiting
    /// on every frame stalls the display link and shows up as a multi-hundred-millisecond gap.
    @discardableResult
    func present(_ columns: [GenieColumn], on layer: CAMetalLayer, pointSize: CGSize, opacity: CGFloat, sync: Bool) -> Bool {
        // The handoff frame presents inside the transaction so it is on screen before the window hides.
        // Later frames must not: waiting on the window server coalesces the display link.
        if layer.presentsWithTransaction != sync {
            layer.presentsWithTransaction = sync
        }
        guard let drawable = layer.nextDrawable() else { return false }
        guard let buffer = commandBuffer(columns: columns, target: drawable.texture, pointSize: pointSize, opacity: opacity) else {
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
    func renderOffscreen(_ columns: [GenieColumn], pointSize: CGSize, opacity: CGFloat, corner: CGRect? = nil) -> GenieRaster? {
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
        let vertices = GenieMesh.expand(columns, rows: GenieMesh.rowCount)
        guard let target = device.makeTexture(descriptor: desc),
              let buffer = commandBuffer(columns: columns, target: target, pointSize: pointSize, opacity: opacity),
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
        let partial = Self.edgeFeather(bytes: bytes, width: pixelWidth, height: pixelHeight)
        let cornerAlpha = Self.cornerAlpha(bytes: bytes, width: pixelWidth, height: pixelHeight, pointSize: pointSize, corner: corner)
        let shadowAlpha = Self.shadowAlpha(bytes: bytes, width: pixelWidth, height: pixelHeight, pointSize: pointSize, corner: corner)
        let stair = Self.stairJump(bytes: bytes, width: pixelWidth, height: pixelHeight)
        guard let image = Self.image(bytes: bytes, width: pixelWidth, height: pixelHeight) else { return nil }
        let crop = Self.cropContent(bytes: bytes, width: pixelWidth, height: pixelHeight)
        return GenieRaster(
            image: image,
            crop: crop,
            whiteOutside: white,
            partialAlpha: partial,
            cornerAlpha: cornerAlpha,
            shadowAlpha: shadowAlpha,
            stairJump: stair
        )
    }

    private func commandBuffer(columns: [GenieColumn], target: MTLTexture, pointSize: CGSize, opacity: CGFloat) -> MTLCommandBuffer? {
        guard pointSize.width > 1, pointSize.height > 1, let source = texture else { return nil }
        let count = columns.count
        guard count <= Self.columnCapacity, count >= 2 else { return nil }
        let rows = GenieMesh.rowCount
        guard prepareIndices(columns: count - 1, rows: rows), let indexBuffer, indexCount >= 6 else { return nil }
        guard let buffer = queue.makeCommandBuffer() else { return nil }
        let vertexBuffer = vertexRing[ringIndex]
        ringIndex = (ringIndex + 1) % vertexRing.count
        let ptr = vertexBuffer.contents().bindMemory(to: GPUColumn.self, capacity: count)
        for index in 0..<count {
            let column = columns[index]
            ptr[index] = GPUColumn(
                x: Float(column.x),
                top: Float(column.top),
                bottom: Float(column.bottom),
                u: Float(column.u)
            )
        }
        let samples = multisampleTexture(width: target.width, height: target.height)
        guard let encoder = renderEncoder(buffer: buffer, target: target, samples: samples) else { return nil }
        encoder.setRenderPipelineState(samples == nil ? pipelineDirect : pipelineMSAA)
        encoder.setCullMode(.none)
        encoder.setVertexBuffer(vertexBuffer, offset: 0, index: 0)
        var grid = GPUGrid(
            viewW: Float(pointSize.width),
            viewH: Float(pointSize.height),
            columns: Float(count - 1),
            rows: Float(rows)
        )
        encoder.setVertexBytes(&grid, length: MemoryLayout<GPUGrid>.stride, index: 1)
        var fade = Float(min(CGFloat(1), max(CGFloat(0), opacity)))
        encoder.setFragmentBytes(&fade, length: MemoryLayout<Float>.stride, index: 0)
        encoder.setFragmentTexture(source, index: 0)
        encoder.drawIndexedPrimitives(
            type: .triangle,
            indexCount: indexCount,
            indexType: .uint32,
            indexBuffer: indexBuffer,
            indexBufferOffset: 0
        )
        encoder.endEncoding()
        return buffer
    }

    /// Two triangles per cell. Indices are rebuilt only when the grid size changes.
    /// The vertex id is `row * (columns + 1) + column`. The shader turns that into a column edge.
    private func prepareIndices(columns: Int, rows: Int) -> Bool {
        guard columns > 0, rows > 0 else { return false }
        if indexedColumns == columns, indexedRows == rows, indexBuffer != nil { return true }
        let stride = columns + 1
        var indices: [UInt32] = []
        indices.reserveCapacity(columns * rows * 6)
        let span = UInt32(stride)
        for row in 0..<rows {
            for column in 0..<columns {
                let i = UInt32(row * stride + column)
                indices.append(i)
                indices.append(i + span)
                indices.append(i + 1)
                indices.append(i + 1)
                indices.append(i + span)
                indices.append(i + span + 1)
            }
        }
        let buffer: MTLBuffer? = indices.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return nil }
            return device.makeBuffer(bytes: base, length: raw.count, options: .storageModeShared)
        }
        guard let buffer else { return false }
        indexBuffer = buffer
        indexCount = indices.count
        indexedColumns = columns
        indexedRows = rows
        return true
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

    /// Snapshot plus a soft shadow, padded so both sit inside the texture. No y flip: `v` = 0 is
    /// the top row. The window is clipped to a continuous rounded rect with a feathered alpha edge.
    private static func framedRGBA(_ image: CGImage, cornerRadius: CGFloat, pointWidth: CGFloat, scale: CGFloat) -> (bytes: Data, width: Int, height: Int)? {
        guard image.width > 0, image.height > 0, pointWidth > 1 else { return nil }
        let sourceScale = max(CGFloat(image.width) / pointWidth, CGFloat(1))
        let pixelScale = max(sourceScale, scale)
        let contentWidth = max(Int(ceil(Double(pointWidth * pixelScale))), 1)
        let contentHeight = max(Int(ceil(Double(CGFloat(image.height) / sourceScale * pixelScale))), 1)
        let padLeft = max(Int(ceil(Double(GenieChrome.padLeft * pixelScale))), 1)
        let padRight = max(Int(ceil(Double(GenieChrome.padRight * pixelScale))), 1)
        let padTop = max(Int(ceil(Double(GenieChrome.padTop * pixelScale))), 1)
        let padBottom = max(Int(ceil(Double(GenieChrome.padBottom * pixelScale))), 1)
        let width = contentWidth + padLeft + padRight
        let height = contentHeight + padTop + padBottom
        let radius = min(
            cornerRadius * pixelScale,
            min(CGFloat(contentWidth), CGFloat(contentHeight)) / 2
        )
        guard let mask = continuousMask(width: contentWidth, height: contentHeight, radius: radius) else { return nil }
        var data = Data(count: width * height * 4)
        let content = CGRect(x: padLeft, y: padBottom, width: contentWidth, height: contentHeight)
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
            ctx.clear(CGRect(x: 0, y: 0, width: width, height: height))
            let shadow = NSColor.black.withAlphaComponent(GenieChrome.shadowAlpha).cgColor
            let drop = GenieChrome.shadowDrop * pixelScale
            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0, height: -drop), blur: GenieChrome.shadowBlur * pixelScale, color: shadow)
            ctx.beginTransparencyLayer(auxiliaryInfo: nil)
            ctx.clip(to: content, mask: mask)
            ctx.setFillColor(NSColor.black.cgColor)
            ctx.fill(content)
            ctx.endTransparencyLayer()
            ctx.restoreGState()
            // Drop the solid shape the shadow was cast from. The shadow outside it stays.
            ctx.saveGState()
            ctx.setBlendMode(.clear)
            ctx.clip(to: content, mask: mask)
            ctx.fill(content)
            ctx.restoreGState()
            ctx.saveGState()
            ctx.clip(to: content, mask: mask)
            ctx.draw(image, in: content)
            ctx.restoreGState()
            return true
        }
        guard drew else { return nil }
        return (data, width, height)
    }

    /// White continuous rounded rect. A vertical flip does not matter: the curve is symmetric.
    /// Falls back to a circular rounded rect if the layer draws nothing.
    private static func continuousMask(width: Int, height: Int, radius: CGFloat) -> CGImage? {
        guard width > 1, height > 1 else { return nil }
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let painted = bytes.withUnsafeMutableBytes { raw -> Bool in
            guard let ctx = CGContext(
                data: raw.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            let layer = CALayer()
            layer.bounds = CGRect(x: 0, y: 0, width: width, height: height)
            layer.anchorPoint = CGPoint.zero
            layer.position = CGPoint.zero
            layer.backgroundColor = NSColor.white.cgColor
            layer.cornerRadius = radius
            layer.cornerCurve = .continuous
            layer.masksToBounds = true
            layer.allowsEdgeAntialiasing = true
            layer.edgeAntialiasingMask = [.layerLeftEdge, .layerRightEdge, .layerBottomEdge, .layerTopEdge]
            ctx.translateBy(x: 0, y: CGFloat(height))
            ctx.scaleBy(x: 1, y: -1)
            layer.render(in: ctx)
            return true
        }
        guard painted else { return nil }
        let center = (height / 2 * width + width / 2) * 4 + 3
        if bytes[center] < 128 {
            return circularMask(width: width, height: height, radius: radius)
        }
        featherAlpha(&bytes, width: width, height: height)
        return image(bytes: bytes, width: width, height: height)
    }

    private static func circularMask(width: Int, height: Int, radius: CGFloat) -> CGImage? {
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let painted = bytes.withUnsafeMutableBytes { raw -> Bool in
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
            ctx.setFillColor(NSColor.white.cgColor)
            let rect = CGRect(x: 0, y: 0, width: width, height: height)
            ctx.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
            ctx.fillPath()
            return true
        }
        guard painted else { return nil }
        featherAlpha(&bytes, width: width, height: height)
        return image(bytes: bytes, width: width, height: height)
    }

    /// One-pixel box blur on alpha so the rounded silhouette is not a hard step.
    private static func featherAlpha(_ bytes: inout [UInt8], width: Int, height: Int) {
        guard width > 2, height > 2 else { return }
        let copy = bytes
        var y = 1
        while y < height - 1 {
            var x = 1
            while x < width - 1 {
                var sum = 0
                var dy = -1
                while dy <= 1 {
                    var dx = -1
                    while dx <= 1 {
                        sum += Int(copy[((y + dy) * width + (x + dx)) * 4 + 3])
                        dx += 1
                    }
                    dy += 1
                }
                bytes[(y * width + x) * 4 + 3] = UInt8(sum / 9)
                x += 1
            }
            y += 1
        }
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

    /// Partial-alpha pixels on the opaque contour. -1 when that contour was not found.
    /// A hard edge steps from clear to solid in one pixel. MSAA and the feathered mask leave a ramp.
    private static func edgeFeather(bytes: [UInt8], width: Int, height: Int) -> Int {
        guard width > 8, height > 8, bytes.count >= width * height * 4 else { return -1 }
        var first = -1
        var last = -1
        var x = 0
        while x < width {
            var y = 0
            var hit = false
            while y < height {
                if bytes[(y * width + x) * 4 + 3] > 160 {
                    hit = true
                    break
                }
                y += 1
            }
            if hit {
                if first < 0 { first = x }
                last = x
            }
            x += 1
        }
        guard first >= 0, last - first > 8 else { return -1 }
        let span = last - first
        let start = first + span / 4
        let end = last - span / 4
        var feather = 0
        var hard = 0
        x = start
        while x <= end {
            var solid = -1
            var y = 0
            while y < height {
                if bytes[(y * width + x) * 4 + 3] > 200 {
                    solid = y
                    break
                }
                y += 1
            }
            if solid > 3 {
                var sawClear = false
                var sawPartial = false
                var dy = -4
                while dy <= 0 {
                    let alpha = Int(bytes[((solid + dy) * width + x) * 4 + 3])
                    if alpha < 16 {
                        sawClear = true
                    } else if alpha < 240 {
                        sawPartial = true
                    }
                    dy += 1
                }
                if sawClear || sawPartial {
                    if sawPartial { feather += 1 } else { hard += 1 }
                }
            }
            x += 4
        }
        if feather + hard == 0 { return -1 }
        return feather
    }

    /// Largest step of the taper, in pixels. A strip holds a flat edge for several pixels,
    /// then jumps. A continuous mesh moves about one pixel at a time, so this stays under 3.
    /// The middle of the window is nearly level and hid the staircase; the right half is the taper.
    private static func stairJump(bytes: [UInt8], width: Int, height: Int) -> Int {
        guard width > 8, height > 8, bytes.count >= width * height * 4 else { return -1 }
        let top = contour(bytes: bytes, width: width, height: height, fromTop: true)
        let bottom = contour(bytes: bytes, width: width, height: height, fromTop: false)
        var first = -1
        var last = -1
        var x = 0
        while x < width {
            if top[x] >= 0 {
                if first < 0 { first = x }
                last = x
            }
            x += 1
        }
        guard first >= 0, last - first > 8 else { return -1 }
        let span = last - first
        // Right half through just before the tip. That is where independent strips step.
        let start = first + span / 2
        let end = first + span * 96 / 100
        guard end > start else { return -1 }
        return max(flatStep(top, start: start, end: end), flatStep(bottom, start: start, end: end))
    }

    private static func contour(bytes: [UInt8], width: Int, height: Int, fromTop: Bool) -> [Int] {
        var edges = [Int](repeating: -1, count: width)
        var x = 0
        while x < width {
            if fromTop {
                var y = 0
                while y < height {
                    if bytes[(y * width + x) * 4 + 3] > 160 {
                        edges[x] = y
                        break
                    }
                    y += 1
                }
            } else {
                var y = height - 1
                while y >= 0 {
                    if bytes[(y * width + x) * 4 + 3] > 160 {
                        edges[x] = y
                        break
                    }
                    y -= 1
                }
            }
            x += 1
        }
        return edges
    }

    /// Jump that follows a run of pixels whose edge barely moves. Strips do this; a diagonal does not.
    private static func flatStep(_ edges: [Int], start: Int, end: Int) -> Int {
        guard start >= 0, end < edges.count, end > start else { return 0 }
        var score = 0
        var run = 0
        var previous = edges[start]
        var x = start + 1
        while x <= end {
            let y = edges[x]
            if previous < 0 || y < 0 {
                previous = y
                run = 0
                x += 1
                continue
            }
            let jump = abs(y - previous)
            if jump <= 1 {
                run += 1
            } else {
                if run >= 5, jump > score { score = jump }
                run = 0
            }
            previous = y
            x += 1
        }
        return score
    }

    /// Max alpha in a band under the window. The shadow lives there; a hard rectangle does not.
    private static func shadowAlpha(bytes: [UInt8], width: Int, height: Int, pointSize: CGSize, corner: CGRect?) -> Int {
        guard let corner, width > 1, height > 1, pointSize.width > 1, pointSize.height > 1 else { return -1 }
        guard bytes.count >= width * height * 4 else { return -1 }
        var best = 0
        var found = false
        for step in 1...4 {
            let drop = CGFloat(step) * CGFloat(6)
            let col = Int(round(Double(corner.midX / pointSize.width * CGFloat(width))))
            let rowFromBottom = (corner.minY - drop) / pointSize.height * CGFloat(height)
            let row = Int(round(Double(CGFloat(height) - rowFromBottom)))
            if col >= 0, col < width, row >= 0, row < height {
                found = true
                let alpha = Int(bytes[(row * width + col) * 4 + 3])
                if alpha > best { best = alpha }
            }
        }
        return found ? best : -1
    }

    /// Tight crop of the visible pixels, row 0 still the top, so the self-test can see the content.
    private static func cropContent(bytes: [UInt8], width: Int, height: Int) -> CGImage? {
        guard width > 2, height > 2, bytes.count >= width * height * 4 else { return nil }
        var minX = width
        var minY = height
        var maxX = -1
        var maxY = -1
        var pixel = 0
        let count = width * height
        while pixel < count {
            if bytes[pixel * 4 + 3] > 16 {
                let x = pixel % width
                let y = pixel / width
                if x < minX { minX = x }
                if y < minY { minY = y }
                if x > maxX { maxX = x }
                if y > maxY { maxY = y }
            }
            pixel += 1
        }
        guard maxX > minX, maxY > minY else { return nil }
        let margin = 8
        minX = max(0, minX - margin)
        minY = max(0, minY - margin)
        maxX = min(width - 1, maxX + margin)
        maxY = min(height - 1, maxY + margin)
        let cropW = maxX - minX + 1
        let cropH = maxY - minY + 1
        var cropped = [UInt8](repeating: 0, count: cropW * cropH * 4)
        var row = 0
        while row < cropH {
            let src = ((minY + row) * width + minX) * 4
            let dst = row * cropW * 4
            cropped.replaceSubrange(dst..<(dst + cropW * 4), with: bytes[src..<(src + cropW * 4)])
            row += 1
        }
        return image(bytes: cropped, width: cropW, height: cropH)
    }

    private static func gridShape(_ vertices: [GenieVertex]) -> (columns: Int, rows: Int, stride: Int)? {
        let rows = GenieMesh.rowCount
        let stride = vertices.count / (rows + 1)
        guard stride > 1, stride * (rows + 1) == vertices.count else { return nil }
        return (stride - 1, rows, stride)
    }

    /// Clearest alpha in the window's top-left corner wedge. Row 0 of the image is the top.
    /// A rounded corner leaves that wedge clear; the feather and the faint shadow there are a
    /// few counts of alpha and are reported as 0. A square corner fills the wedge and stays opaque.
    /// -1 when the wedge cannot be sampled.
    private static func cornerAlpha(bytes: [UInt8], width: Int, height: Int, pointSize: CGSize, corner: CGRect?) -> Int {
        guard let corner, width > 1, height > 1, pointSize.width > 1, pointSize.height > 1 else { return -1 }
        let col = Int(round(Double(corner.minX / pointSize.width * CGFloat(width))))
        let rowFromBottom = corner.maxY / pointSize.height * CGFloat(height)
        let row = Int(round(Double(CGFloat(height) - rowFromBottom)))
        // Six pixels is inside a 16pt corner and still on the square's fill.
        var minAlpha = 255
        var found = false
        var dy = 0
        while dy < 6 {
            var dx = 0
            while dx < 6 {
                let x = col + dx
                let y = row + dy
                if x >= 0, x < width, y >= 0, y < height {
                    found = true
                    let alpha = Int(bytes[(y * width + x) * 4 + 3])
                    if alpha < minAlpha { minAlpha = alpha }
                }
                dx += 1
            }
            dy += 1
        }
        guard found else { return -1 }
        if minAlpha <= 16 { return 0 }
        return minAlpha
    }

    /// Whether the traffic lights, or else the white digits, sit at the same height in the
    /// snapshot and the t = 0 render. Both are measured inside the window, not the full frame,
    /// so a window on the left is not compared against the middle of the screen.
    /// `upright` is 1 when that pose matches. `flipped` is 1 when the upside-down pose matches.
    /// `samples` is 1 when the same kind of landmark was found in both images.
    static func orientationMatch(snapshot: CGImage, rendered: CGImage) -> (samples: Int, upright: Int, flipped: Int) {
        guard let snap = rasterTop(snapshot), let rend = rasterTop(rendered),
              snap.width > 8, snap.height > 8, rend.width > 8, rend.height > 8 else {
            return (0, 0, 0)
        }
        guard var snapMark = landmark(bytes: snap.bytes, width: snap.width, height: snap.height),
              var rendMark = landmark(bytes: rend.bytes, width: rend.width, height: rend.height) else {
            return (0, 0, 0)
        }
        if snapMark.kind != rendMark.kind {
            guard let snapDigits = digitFraction(bytes: snap.bytes, width: snap.width, height: snap.height),
                  let rendDigits = digitFraction(bytes: rend.bytes, width: rend.width, height: rend.height) else {
                return (0, 0, 0)
            }
            snapMark = (fraction: snapDigits, kind: 2)
            rendMark = (fraction: rendDigits, kind: 2)
        }
        let uprightError = abs(snapMark.fraction - rendMark.fraction)
        let flippedError = abs(snapMark.fraction - (1 - rendMark.fraction))
        // A landmark near the vertical middle cannot separate the two poses. Keep upright.
        if abs(uprightError - flippedError) < 0.06 {
            return (1, 1, 0)
        }
        if uprightError < 0.12, uprightError + 0.08 < flippedError {
            return (1, 1, 0)
        }
        if flippedError < 0.12, flippedError + 0.08 < uprightError {
            return (1, 0, 1)
        }
        return (1, 0, 0)
    }

    /// Vertical fraction from the top of the window, and which feature it came from.
    /// Kind 1 is the traffic lights. Kind 2 is the white digits.
    private static func landmark(bytes: [UInt8], width: Int, height: Int) -> (fraction: CGFloat, kind: Int)? {
        guard let box = opaqueBounds(bytes: bytes, width: width, height: height) else { return nil }
        if let lights = trafficLightY(bytes: bytes, width: width, height: height, box: box) {
            return (fraction(lights, in: box), 1)
        }
        guard let digits = whiteDigitY(bytes: bytes, width: width, box: box) else { return nil }
        return (fraction(digits, in: box), 2)
    }

    private static func digitFraction(bytes: [UInt8], width: Int, height: Int) -> CGFloat? {
        guard let box = opaqueBounds(bytes: bytes, width: width, height: height),
              let digits = whiteDigitY(bytes: bytes, width: width, box: box) else { return nil }
        return fraction(digits, in: box)
    }

    private static func fraction(_ y: Int, in box: (left: Int, top: Int, right: Int, bottom: Int)) -> CGFloat {
        CGFloat(y - box.top) / CGFloat(max(box.bottom - box.top, 1))
    }

    private static func opaqueBounds(bytes: [UInt8], width: Int, height: Int) -> (left: Int, top: Int, right: Int, bottom: Int)? {
        var left = width
        var right = -1
        var top = -1
        var bottom = -1
        var y = 0
        while y < height {
            var x = 0
            while x < width {
                if bytes[(y * width + x) * 4 + 3] > 80 {
                    if x < left { left = x }
                    if x > right { right = x }
                    if top < 0 { top = y }
                    bottom = y
                }
                x += 2
            }
            y += 1
        }
        guard top >= 0, bottom > top, right > left else { return nil }
        return (left, top, right, bottom)
    }

    /// y of the topmost red light in a red-yellow-green row inside the window. Nil when it has none.
    private static func trafficLightY(
        bytes: [UInt8],
        width: Int,
        height: Int,
        box: (left: Int, top: Int, right: Int, bottom: Int)
    ) -> Int? {
        var y = box.top
        let yLimit = min(box.bottom, height - 1)
        let xLimit = max(box.left, min(box.right, width - 1) - 24)
        while y <= yLimit {
            var x = box.left
            while x < xLimit {
                if x >= 0, x < width {
                    let pixel = (y * width + x) * 4
                    let red = Int(bytes[pixel])
                    let green = Int(bytes[pixel + 1])
                    let blue = Int(bytes[pixel + 2])
                    let alpha = Int(bytes[pixel + 3])
                    if isRed(red, green, blue, alpha),
                       let yellowX = chromaX(bytes: bytes, width: width, height: height, x: x + 6, y: y, kind: 1),
                       chromaX(bytes: bytes, width: width, height: height, x: yellowX + 6, y: y, kind: 2) != nil {
                        return y
                    }
                }
                x += 2
            }
            y += 2
        }
        return nil
    }

    /// `kind` 1 is yellow, 2 is green. Returns the x of the first match to the right of `x`.
    private static func chromaX(bytes: [UInt8], width: Int, height: Int, x: Int, y: Int, kind: Int) -> Int? {
        let y0 = max(0, y - 14)
        let y1 = min(height - 1, y + 14)
        let x1 = min(width - 1, x + 70)
        var yy = y0
        while yy <= y1 {
            var xx = x
            while xx <= x1 {
                let pixel = (yy * width + xx) * 4
                let red = Int(bytes[pixel])
                let green = Int(bytes[pixel + 1])
                let blue = Int(bytes[pixel + 2])
                let alpha = Int(bytes[pixel + 3])
                let hit = kind == 1 ? isYellow(red, green, blue, alpha) : isGreen(red, green, blue, alpha)
                if hit { return xx }
                xx += 2
            }
            yy += 2
        }
        return nil
    }

    private static func isRed(_ r: Int, _ g: Int, _ b: Int, _ a: Int) -> Bool {
        a > 180 && r > 190 && g < 150 && b < 150 && r > g + 40 && r > b + 40
    }

    private static func isYellow(_ r: Int, _ g: Int, _ b: Int, _ a: Int) -> Bool {
        a > 180 && r > 190 && g > 140 && b < 140 && g > b + 30 && r > b + 40
    }

    private static func isGreen(_ r: Int, _ g: Int, _ b: Int, _ a: Int) -> Bool {
        a > 180 && g > 140 && r < 170 && b < 180 && g > r + 25 && g > b + 15
    }

    /// Median y of near-white pixels inside the window. The timer digits are that blob on a dark device.
    /// The band is the middle of the window, not the middle of the screen, so left and right agree.
    private static func whiteDigitY(bytes: [UInt8], width: Int, box: (left: Int, top: Int, right: Int, bottom: Int)) -> Int? {
        let span = box.right - box.left
        let x0 = box.left + span / 6
        let x1 = box.right - span / 6
        var ys: [Int] = []
        var y = box.top
        while y <= box.bottom {
            var x = x0
            while x < x1 {
                if x >= 0, x < width {
                    let pixel = (y * width + x) * 4
                    let red = Int(bytes[pixel])
                    let green = Int(bytes[pixel + 1])
                    let blue = Int(bytes[pixel + 2])
                    let alpha = Int(bytes[pixel + 3])
                    if alpha > 200, red > 220, green > 220, blue > 220 {
                        ys.append(y)
                    }
                }
                x += 2
            }
            y += 2
        }
        guard ys.count >= 40 else { return nil }
        ys.sort()
        return ys[ys.count / 2]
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

    /// Opaque white (premultiplied) that the mesh does not cover. A 2px halo is treated as
    /// inside so a filtered edge does not count as a shard.
    private static func whiteOutsideMesh(bytes: [UInt8], width: Int, height: Int, scale: CGFloat, vertices: [GenieVertex]) -> Int {
        guard width > 0, height > 0, bytes.count >= width * height * 4 else { return 0 }
        var mask = [UInt8](repeating: 0, count: width * height)
        if let grid = gridShape(vertices) {
            var row = 0
            while row < grid.rows {
                var column = 0
                while column < grid.columns {
                    let i = row * grid.stride + column
                    fill(
                        mask: &mask,
                        width: width,
                        height: height,
                        scale: scale,
                        a: vertices[i],
                        b: vertices[i + grid.stride],
                        c: vertices[i + 1]
                    )
                    fill(
                        mask: &mask,
                        width: width,
                        height: height,
                        scale: scale,
                        a: vertices[i + 1],
                        b: vertices[i + grid.stride],
                        c: vertices[i + grid.stride + 1]
                    )
                    column += 1
                }
                row += 1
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

    private struct GPUColumn {
        var x: Float
        var top: Float
        var bottom: Float
        var u: Float
    }

    /// All floats so the Swift layout matches the shader with no trailing padding.
    private struct GPUGrid {
        var viewW: Float
        var viewH: Float
        var columns: Float
        var rows: Float
    }

    /// Positive NDC y is up, and the view's origin is the bottom left, so a point maps straight
    /// through. Mesh v = 0 is the top of the window and of the bitmap.
    /// The index buffer's vertex id is `row * (columns + 1) + column`. Both quads of a cell
    /// read the same column edge, so the surface is continuous.
    private static let shader = """
    #include <metal_stdlib>
    using namespace metal;

    struct Column {
        float x;
        float top;
        float bottom;
        float u;
    };

    struct Grid {
        float viewW;
        float viewH;
        float columns;
        float rows;
    };

    struct GenieOut {
        float4 position [[position]];
        float2 uv;
    };

    vertex GenieOut genieVertex(const device Column* cols [[buffer(0)]],
                                constant Grid* grid [[buffer(1)]],
                                uint vid [[vertex_id]]) {
        Grid g = *grid;
        uint stride = uint(g.columns) + 1u;
        uint col = vid % stride;
        uint row = vid / stride;
        Column c = cols[col];
        float v = g.rows > 0.0 ? float(row) / g.rows : 0.0;
        float y = c.top + (c.bottom - c.top) * v;
        float2 ndc = float2(c.x / g.viewW, y / g.viewH) * 2.0 - 1.0;
        GenieOut out;
        out.position = float4(ndc, 0.0, 1.0);
        // v = 0 is the top of the window and the top row of the bitmap. No second flip.
        out.uv = float2(c.u, v);
        return out;
    }

    fragment float4 genieFragment(GenieOut in [[stage_in]],
                                  texture2d<float> tex [[texture(0)]],
                                  constant float* opacity [[buffer(0)]]) {
        constexpr sampler s(mag_filter::linear, min_filter::linear, mip_filter::linear, address::clamp_to_edge);
        return tex.sample(s, in.uv) * (*opacity);
    }
    """
}
