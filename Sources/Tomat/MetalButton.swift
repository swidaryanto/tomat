import AppKit
import Metal
import QuartzCore
import SwiftUI
import simd

// Liquid-metal add button.
//
// A port of Libraries.dev metal-fx v2 (MetalFxKit, MIT, (c) 2026 Jakub Antalik): the circle and
// button variants (surface fill, 2pt/1pt liquid-metal band, dark hairline, rim, inner-shadow
// hairline, wandering halo). The material is Paper Shaders' `liquidMetal` fragment stage
// (Apache-2.0, paper-design/shaders), as ported by MetalFxKit.
//
// SwiftUI `ShaderLibrary` needs a compiled .metallib, which SwiftPM cannot build without Xcode,
// so the shader is compiled from source at runtime (like the genie) and drawn into a
// CAMetalLayer. Rendering is one small quad per frame, at most 30 fps, paused when hidden or in
// Low Power Mode; Reduce Motion shows a still frame.

/// Settings > General > Button style.
enum AddButtonStyle: String, CaseIterable, Identifiable {
    case classic, chromatic, silver, gold
    var id: String { rawValue }
    var title: String {
        switch self {
        case .classic: return "Classic"
        case .chromatic: return "Chromatic metal"
        case .silver: return "Silver metal"
        case .gold: return "Gold metal"
        }
    }
    static func current(_ raw: String) -> AddButtonStyle { AddButtonStyle(rawValue: raw) ?? .classic }
}

// MARK: - Material (metal-fx presets)

struct LiquidMetalMaterial {
    var colorTint = SIMD4<Float>(1, 1, 1, 0)
    var speed: Float = 1
    var repetition: Float = 1.5
    var softness: Float = 0.05
    var shiftRed: Float = 0.3
    var shiftBlue: Float = 0.3
    var distortion: Float = 0.1
    var contour: Float = 0.4
    var angle: Float = 90
    var shaderOpacity: Float = 1

    /// metal-fx v2 `presets.ts`, dark and light tunings.
    static func preset(_ style: AddButtonStyle, dark: Bool) -> LiquidMetalMaterial {
        var m = LiquidMetalMaterial()
        switch (style, dark) {
        case (.silver, true): m.colorTint = rgba(0xffffff66); m.shaderOpacity = 0.88
        case (.silver, false): m.colorTint = rgba(0xffffff40)
        case (.gold, true): m.colorTint = rgba(0xffcc55cc); m.speed = 0.85; m.shaderOpacity = 0.92
        case (.gold, false): m.colorTint = rgba(0xf7d488aa)
        case (_, true): m.colorTint = rgba(0x88ccff2e); m.shiftRed = 0.75; m.shiftBlue = 0.75; m.repetition = 2; m.softness = 0.09
        case (_, false): m.colorTint = rgba(0x66b0ff99); m.shiftRed = 0.6; m.shiftBlue = 0.6
        }
        return m
    }

    private static func rgba(_ v: UInt32) -> SIMD4<Float> {
        SIMD4<Float>(Float((v >> 24) & 0xff), Float((v >> 16) & 0xff), Float((v >> 8) & 0xff), Float(v & 0xff)) / 255
    }
}

/// The web crops one 96x96 material sheet per instance, sized against a 140x40 pill / shaderScale.
struct SheetMapping {
    var origin: SIMD2<Float>
    var scale: SIMD2<Float>
    init(size: CGSize, shaderScale: Float) {
        let w = max(1, Float(size.width)), h = max(1, Float(size.height))
        let fx = min(1, w / (140 * shaderScale)), fy = min(1, h / (40 * shaderScale))
        scale = SIMD2<Float>(fx / w, fy / h)
        origin = SIMD2<Float>(0.5 - 0.5 * fx, 0.5 - 0.5 * fy)
    }
    func uv(_ p: CGPoint) -> SIMD2<Float> { origin + SIMD2<Float>(Float(p.x), Float(p.y)) * scale }
}

// MARK: - CPU luminance probe (same arithmetic as the shader), for the halo's hotspot hunt

private enum MetalProbe {
    @inline(__always) static func ss(_ e0: Float, _ e1: Float, _ x: Float) -> Float {
        let t = min(1, max(0, (x - e0) / (max(e1, e0 + 1e-6) - e0))); return t * t * (3 - 2 * t)
    }
    @inline(__always) static func mixf(_ a: Float, _ b: Float, _ t: Float) -> Float { a + (b - a) * t }
    @inline(__always) static func fr(_ x: Float) -> Float { x - floor(x) }
    @inline(__always) static func md(_ x: Float, _ y: Float) -> Float { x - y * floor(x / y) }

    static func snoise(_ v: SIMD2<Float>) -> Float {
        let cx: Float = 0.211324865405187, cy: Float = 0.366025403784439, cz: Float = -0.577350269189626, cw: Float = 0.024390243902439
        var i = SIMD2<Float>(floor(v.x + (v.x + v.y) * cy), floor(v.y + (v.x + v.y) * cy))
        let x0 = v - i + SIMD2<Float>(repeating: (i.x + i.y) * cx)
        let i1: SIMD2<Float> = x0.x > x0.y ? SIMD2(1, 0) : SIMD2(0, 1)
        let x1 = SIMD2<Float>(x0.x + cx - i1.x, x0.y + cx - i1.y), x2 = SIMD2<Float>(x0.x + cz, x0.y + cz)
        i = SIMD2(md(i.x, 289), md(i.y, 289))
        func perm(_ x: SIMD3<Float>) -> SIMD3<Float> { let y = ((x * 34) + 1) * x; return SIMD3(md(y.x, 289), md(y.y, 289), md(y.z, 289)) }
        let p = perm(perm(SIMD3(i.y, i.y + i1.y, i.y + 1)) + SIMD3(i.x, i.x + i1.x, i.x + 1))
        var m = SIMD3<Float>(max(0.5 - simd_dot(x0, x0), 0), max(0.5 - simd_dot(x1, x1), 0), max(0.5 - simd_dot(x2, x2), 0))
        m = m * m; m = m * m
        let pc = p * cw
        let x = 2 * SIMD3(fr(pc.x), fr(pc.y), fr(pc.z)) - 1
        let h = SIMD3<Float>(abs(x.x), abs(x.y), abs(x.z)) - 0.5
        let a0 = x - SIMD3(floor(x.x + 0.5), floor(x.y + 0.5), floor(x.z + 0.5))
        m *= 1.79284291400159 - 0.85373472095314 * (a0 * a0 + h * h)
        return 130 * (m.x * (a0.x * x0.x + h.x * x0.y) + m.y * (a0.y * x1.x + h.y * x1.y) + m.z * (a0.z * x2.x + h.z * x2.y))
    }

    /// Green-channel stripe value (the shader's luminance carrier) at a sheet uv.
    static func luminance(_ m: LiquidMetalMaterial, uv: SIMD2<Float>, time: Float) -> Float {
        let t: Float = 0.3 * (time * m.speed + 2.8)
        let cw = m.repetition * 2
        let noise = snoise(uv - SIMD2(repeating: t))
        let uvc = simd_clamp(uv, SIMD2(repeating: 0), SIMD2(repeating: 1))
        let mask = simd_min(uvc, 1 - uvc)
        var edge = min(1, max(0, 1 - pow(ss(0, 0.5, mask.x), 0.25) * pow(ss(0, 0.5, mask.y), 0.25)))
        edge = mixf(ss(0.896, 0.9, edge), edge, ss(0, 0.4, m.contour)) * 1.2
        let a = (-m.angle + 70) * .pi / 180
        let r = uv - 0.5
        let rot = SIMD2<Float>(r.x * cos(a) - r.y * sin(a), r.x * sin(a) + r.y * cos(a)) + 0.5
        let diagBL = rot.x - rot.y
        var g = uv - 0.5
        let dist = hypot(g.x, g.y + 0.2 * diagBL)
        let th = (0.25 - 0.2 * diagBL) * .pi
        g = SIMD2(cos(th) * g.x - sin(th) * g.y, sin(th) * g.x + cos(th) * g.y)
        var direction = g.x
        let uy = max(uvc.y, 0)
        var bump = (1 - pow(1.8 * dist, 1.2)) * pow(uy, 0.3)
        edge += (1 - edge) * m.distortion * noise
        direction += diagBL
        let sE = ss(0, 1, edge)
        direction -= 2 * noise * diagBL * (sE * (1 - sE))
        let c51 = ss(0.5, 1, m.contour)
        direction *= mixf(1, 1 - edge, c51)
        direction -= 1.7 * edge * c51
        direction += 0.2 * pow(m.contour, 4) * (1 - sE)
        bump *= min(1, max(0.3, pow(uy, 0.1)))
        direction *= (0.1 + (1.1 - edge) * bump)
        direction *= (0.4 + 0.6 * (1 - ss(0.5, 1, edge)))
        direction += 0.18 * (ss(0.1, 0.2, uv.y) * (1 - ss(0.2, 0.4, uv.y)))
        direction += 0.03 * (ss(0.1, 0.2, 1 - uv.y) * (1 - ss(0.2, 0.4, 1 - uv.y)))
        direction *= (0.5 + 0.5 * uv.y * uv.y)
        direction = direction * cw - t
        let p = fr(direction)
        let w0 = 0.12 * (1 - 0.4 * bump), w1 = 0.07 * (1 + 0.4 * bump)
        // Bright on the first thin stripe, dark on the second, then a long bright-to-dark ramp.
        if p < w0 { return 0.98 }
        if p < w0 + w1 { return 0.1 }
        return mixf(0.98, 0.1, ss(0, 1, (p - w0 - w1) / max(1e-4, 1 - w0 - w1)))
    }
}

// MARK: - Halo hotspot (metal-fx glow state machine, simplified)

/// The wandering halo sits on the brightest of 16 points around the ring, dwells at least 1.5s,
/// fades out (450ms) and back in (300ms) when another point gets clearly brighter, and wanders
/// up to 15pt along the edge in between.
final class MetalHaloState {
    private var index = 0, nextIndex = 0
    private var fade: Double = 0         // 0..1 envelope
    private var relocating = false
    private var relocStart = 0.0
    private var dwellSince = -10.0
    private var lastHunt = -1.0
    private var wander: Double = 0, wanderTarget: Double = 0, wanderAt = 0.0
    private var lum: Float = 0.5
    private var last = -1.0
    private var seed: UInt64 = 0x9E3779B97F4A7C15

    private func rand() -> Double {
        seed = seed &* 6364136223846793005 &+ 1442695040888963407
        return Double(seed >> 11) / Double(1 << 53)
    }

    struct Frame { var point: CGPoint; var tangent: CGFloat; var opacity: Float }

    func tick(time t: Double, size: CGSize, radius: CGFloat, material m: LiquidMetalMaterial, mapping: SheetMapping) -> Frame {
        let n = 16
        let per = MetalShape.perimeter(size, radius)
        if last < 0 { last = t; fade = 0 }
        let dt = max(0, min(0.1, t - last)); last = t
        if t - lastHunt >= 0.066 || lastHunt < 0 {
            lastHunt = t
            var best = 0, bestL: Float = -1, cur: Float = 0
            for i in 0..<n {
                let p = MetalShape.point(atArc: per * CGFloat(i) / CGFloat(n), size, radius, inset: 1.5).point
                let l = MetalProbe.luminance(m, uv: mapping.uv(p), time: Float(t))
                if l > bestL { bestL = l; best = i }
                if i == index { cur = l }
            }
            lum = lum + (cur - lum) * 0.25
            if !relocating, best != index, bestL - cur > 0.05, t - dwellSince > 1.5 {
                relocating = true; relocStart = t; nextIndex = best
            }
        }
        if relocating {
            let e = t - relocStart
            if e < 0.45 { fade = max(0, fade - dt / 0.45) }
            else { index = nextIndex; relocating = false; dwellSince = t; wander = 0; wanderTarget = 0 }
        } else {
            fade = min(1, fade + dt / 0.3)
        }
        if t - wanderAt > 8 { wanderAt = t; wanderTarget = (rand() * 2 - 1) * 15 }
        wander += (wanderTarget - wander) * min(1, dt * 0.45)
        let s = per * CGFloat(index) / CGFloat(n) + CGFloat(wander)
        let probe = MetalShape.point(atArc: s, size, radius, inset: 1.5)
        let k = Double(MetalProbe.ss(0.08, 0.32, lum))
        let op = Float((0.34 + (0.85 - 0.34) * k) * fade)
        return Frame(point: probe.point, tangent: probe.tangent, opacity: op)
    }
}

/// Rounded-rect perimeter walk (clockwise from the top-left of the top edge, y down).
enum MetalShape {
    static func perimeter(_ s: CGSize, _ r: CGFloat) -> CGFloat {
        2 * (s.width - 2 * r) + 2 * (s.height - 2 * r) + 2 * .pi * r
    }

    static func point(atArc arc: CGFloat, _ s: CGSize, _ r: CGFloat, inset: CGFloat) -> (point: CGPoint, tangent: CGFloat) {
        let w = s.width, h = s.height
        let top = w - 2 * r, side = h - 2 * r, q = .pi / 2 * r
        var a = arc.truncatingRemainder(dividingBy: perimeter(s, r)); if a < 0 { a += perimeter(s, r) }
        let ri = max(0, r - inset)
        func corner(_ cx: CGFloat, _ cy: CGFloat, _ start: CGFloat, _ u: CGFloat) -> (CGPoint, CGFloat) {
            let ang = start + (r > 0 ? u / r : 0)
            return (CGPoint(x: cx + cos(ang) * ri, y: cy + sin(ang) * ri), ang + .pi / 2)
        }
        if a < top { return (CGPoint(x: r + a, y: inset), 0) }; a -= top
        if a < q { return corner(w - r, r, -.pi / 2, a) }; a -= q
        if a < side { return (CGPoint(x: w - inset, y: r + a), .pi / 2) }; a -= side
        if a < q { return corner(w - r, h - r, 0, a) }; a -= q
        if a < top { return (CGPoint(x: w - r - a, y: h - inset), .pi) }; a -= top
        if a < q { return corner(r, h - r, .pi / 2, a) }; a -= q
        if a < side { return (CGPoint(x: inset, y: h - r - a), -.pi / 2) }; a -= side
        return corner(r, r, .pi, a)
    }
}

// MARK: - GPU renderer

struct MetalButtonParams {
    var style: AddButtonStyle
    var dark: Bool
    /// The button's own box, in points. The canvas adds `margin` on every side for the halo.
    var size: CGSize
    var margin: CGFloat
    var circle: Bool
    var surface: SIMD4<Float>
}

@MainActor
final class MetalButtonRenderer {
    static let shared = MetalButtonRenderer()
    let device: MTLDevice?
    private let queue: MTLCommandQueue?
    private let pipeline: MTLRenderPipelineState?

    private init() {
        let device = MTLCreateSystemDefaultDevice()
        self.device = device
        queue = device?.makeCommandQueue()
        var state: MTLRenderPipelineState?
        if let device, let lib = try? device.makeLibrary(source: Self.source, options: nil),
           let v = lib.makeFunction(name: "lmVertex"), let f = lib.makeFunction(name: "lmFragment") {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = v; d.fragmentFunction = f
            d.colorAttachments[0].pixelFormat = .bgra8Unorm
            state = try? device.makeRenderPipelineState(descriptor: d)
        }
        pipeline = state
    }

    var isAvailable: Bool { pipeline != nil }

    private func uniforms(_ p: MetalButtonParams, time: Double, scale: CGFloat, halo: MetalHaloState) -> [SIMD4<Float>] {
        let m = LiquidMetalMaterial.preset(p.style, dark: p.dark)
        let radius = min(p.size.width, p.size.height) / 2
        let ring: Float = p.circle ? 2 : 1
        let map = SheetMapping(size: p.size, shaderScale: p.circle ? 1.3 : 1.6)
        let h = halo.tick(time: time * Double(m.speed), size: p.size, radius: radius, material: m, mapping: map)
        let canvas = SIMD2<Float>(Float(p.size.width + 2 * p.margin), Float(p.size.height + 2 * p.margin))
        let rim: SIMD4<Float> = p.dark ? SIMD4(1, 1, 1, 0.1) : SIMD4(0, 0, 0, 0.06)
        // Halo length scales with the perimeter against the 140x40 pill the web tunes for.
        let ratio = Float(MetalShape.perimeter(p.size, radius) / MetalShape.perimeter(CGSize(width: 140, height: 40), 20))
        return [
            SIMD4(canvas.x, canvas.y, Float(p.margin), Float(p.margin)),
            SIMD4(Float(p.size.width), Float(p.size.height), Float(radius), ring),
            SIMD4(Float(scale), Float(time), m.shaderOpacity, Float(scale)),
            SIMD4(map.origin.x, map.origin.y, map.scale.x, map.scale.y),
            Self.glowColor(p.style, dark: p.dark),
            m.colorTint,
            SIMD4(m.repetition, m.softness, m.shiftRed, m.shiftBlue),
            SIMD4(m.distortion, m.contour, m.angle, p.dark ? 1 : 0),
            p.surface,
            rim,
            SIMD4(Float(h.point.x), Float(h.point.y), Float(h.tangent), h.opacity),
            SIMD4(Float(m.speed), 0, 0, max(1, 7.8 * ratio)),
            SIMD4(1, p.dark ? (p.circle ? 0.45 : 0.3) : 0.1, p.circle && p.size.width <= 44 ? 1 : 0, 0),
        ]
    }

    /// Halo colour per preset (metal-fx tints the halo with the material under the hotspot).
    private static func glowColor(_ style: AddButtonStyle, dark: Bool) -> SIMD4<Float> {
        switch (style, dark) {
        case (.silver, true): return SIMD4(0.96, 0.97, 1.0, 1)
        case (.gold, true): return SIMD4(1.0, 0.84, 0.52, 1)
        case (_, true): return SIMD4(0.70, 0.85, 1.0, 1)
        case (.silver, false): return SIMD4(0.36, 0.38, 0.44, 1)
        case (.gold, false): return SIMD4(0.62, 0.46, 0.16, 1)
        case (_, false): return SIMD4(0.22, 0.48, 0.92, 1)
        }
    }

    private func encode(_ buffer: MTLCommandBuffer, target: MTLTexture, uniforms u: [SIMD4<Float>]) {
        guard let pipeline else { return }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        guard let enc = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        enc.setRenderPipelineState(pipeline)
        var data = u
        enc.setFragmentBytes(&data, length: MemoryLayout<SIMD4<Float>>.stride * data.count, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        enc.endEncoding()
    }

    func draw(_ p: MetalButtonParams, time: Double, scale: CGFloat, halo: MetalHaloState, into layer: CAMetalLayer) {
        guard pipeline != nil, let queue, let drawable = layer.nextDrawable(),
              let buffer = queue.makeCommandBuffer() else { return }
        encode(buffer, target: drawable.texture, uniforms: uniforms(p, time: time, scale: scale, halo: halo))
        buffer.present(drawable)
        buffer.commit()
    }

    /// Offscreen frame for the render flags. Premultiplied BGRA.
    func image(_ p: MetalButtonParams, time: Double, scale: CGFloat, halo: MetalHaloState) -> CGImage? {
        guard pipeline != nil, let device, let queue, let buffer = queue.makeCommandBuffer() else { return nil }
        let w = Int(((p.size.width + 2 * p.margin) * scale).rounded()), h = Int(((p.size.height + 2 * p.margin) * scale).rounded())
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false)
        desc.usage = [.renderTarget, .shaderRead]
        desc.storageMode = .shared
        guard let tex = device.makeTexture(descriptor: desc) else { return nil }
        encode(buffer, target: tex, uniforms: uniforms(p, time: time, scale: scale, halo: halo))
        buffer.commit(); buffer.waitUntilCompleted()
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        tex.getBytes(&bytes, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: info, provider: provider,
                       decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    static let source = #"""
#include <metal_stdlib>
using namespace metal;

struct VOut { float4 position [[position]]; };

vertex VOut lmVertex(uint vid [[vertex_id]]) {
    float2 p = float2((vid << 1) & 2, vid & 2);
    VOut o; o.position = float4(p * 2.0 - 1.0, 0.0, 1.0); return o;
}

#define PI 3.14159265358979323846
#define TEXEL (1.0 / 192.0)
static inline float md(float x, float y) { return x - y * floor(x / y); }
static inline float2 md(float2 x, float y) { return x - y * floor(x / y); }
static inline float3 md(float3 x, float y) { return x - y * floor(x / y); }
static inline float2 rot(float2 uv, float th) { return float2x2(float2(cos(th), sin(th)), float2(-sin(th), cos(th))) * uv; }
static inline float3 permute(float3 x) { return md(((x * 34.0) + 1.0) * x, 289.0); }
static inline float ss(float e0, float e1, float x) { return smoothstep(e0, max(e1, e0 + 1e-6), x); }

static float snoise(float2 v) {
    const float4 C = float4(0.211324865405187, 0.366025403784439, -0.577350269189626, 0.024390243902439);
    float2 i = floor(v + dot(v, C.yy));
    float2 x0 = v - i + dot(i, C.xx);
    float2 i1 = (x0.x > x0.y) ? float2(1.0, 0.0) : float2(0.0, 1.0);
    float4 x12 = x0.xyxy + C.xxzz;
    x12.xy -= i1;
    i = md(i, 289.0);
    float3 p = permute(permute(i.y + float3(0.0, i1.y, 1.0)) + i.x + float3(0.0, i1.x, 1.0));
    float3 m = max(0.5 - float3(dot(x0, x0), dot(x12.xy, x12.xy), dot(x12.zw, x12.zw)), 0.0);
    m = m * m; m = m * m;
    float3 x = 2.0 * fract(p * C.www) - 1.0;
    float3 h = abs(x) - 0.5;
    float3 ox = floor(x + 0.5);
    float3 a0 = x - ox;
    m *= 1.79284291400159 - 0.85373472095314 * (a0 * a0 + h * h);
    float3 g;
    g.x = a0.x * x0.x + h.x * x0.y;
    g.yz = a0.yz * x12.xz + h.yz * x12.yw;
    return 130.0 * dot(m, g);
}

static float colorChanges(float c1, float c2, float sp, float3 w, float blur, float bump, float tint, float tintA) {
    blur = max(blur, 1e-5);
    float ch = mix(c2, c1, ss(0.0, 2.0 * blur, sp));
    float border = w[0];
    ch = mix(ch, c2, ss(border, border + 2.0 * blur, sp));
    border = w[0] + 0.4 * (1.0 - bump) * w[1];
    ch = mix(ch, c1, ss(border, border + 2.0 * blur, sp));
    border = w[0] + 0.5 * (1.0 - bump) * w[1];
    ch = mix(ch, c2, ss(border, border + 2.0 * blur, sp));
    border = w[0] + w[1];
    ch = mix(ch, c1, ss(border, border + 2.0 * blur, sp));
    float gt = (sp - w[0] - w[1]) / w[2];
    float gradient = mix(c1, c2, ss(0.0, 1.0, gt));
    ch = mix(ch, gradient, ss(border, border + 0.5 * blur, sp));
    ch = mix(ch, 1.0 - min(1.0, (1.0 - ch) / max(tint, 0.0001)), tintA);
    return ch;
}

struct Field { float direction; float bump; float edge; float diagBL; float diagTL; };

static Field field(float2 uv, float t, float noise, float cw, float contour, float distortion, float angle) {
    Field f;
    float2 uvc = clamp(uv, 0.0, 1.0);
    float2 mask = min(uvc, 1.0 - uvc);
    float edge = clamp(1.0 - pow(ss(0.0, 0.5, mask.x), 0.25) * pow(ss(0.0, 0.5, mask.y), 0.25), 0.0, 1.0);
    edge = mix(ss(0.896, 0.9, edge), edge, ss(0.0, 0.4, contour));
    edge = 1.2 * edge;
    float2 r = uv - 0.5;
    float a = (-angle + 70.0) * PI / 180.0;
    r = float2(r.x * cos(a) - r.y * sin(a), r.x * sin(a) + r.y * cos(a)) + 0.5;
    float diagBL = r.x - r.y, diagTL = r.x + r.y;
    float2 g = uv - 0.5;
    float dist = length(g + float2(0.0, 0.2 * diagBL));
    g = rot(g, (0.25 - 0.2 * diagBL) * PI);
    float direction = g.x;
    float uy = max(uvc.y, 0.0);
    float bump = (1.0 - pow(1.8 * dist, 1.2)) * pow(uy, 0.3);
    edge += (1.0 - edge) * distortion * noise;
    direction += diagBL;
    float sE = ss(0.0, 1.0, edge);
    direction -= 2.0 * noise * diagBL * (sE * (1.0 - sE));
    float c51 = ss(0.5, 1.0, contour);
    direction *= mix(1.0, 1.0 - edge, c51);
    direction -= 1.7 * edge * c51;
    direction += 0.2 * pow(contour, 4.0) * (1.0 - sE);
    bump *= clamp(pow(uy, 0.1), 0.3, 1.0);
    direction *= (0.1 + (1.1 - edge) * bump);
    direction *= (0.4 + 0.6 * (1.0 - ss(0.5, 1.0, edge)));
    direction += 0.18 * (ss(0.1, 0.2, uv.y) * (1.0 - ss(0.2, 0.4, uv.y)));
    direction += 0.03 * (ss(0.1, 0.2, 1.0 - uv.y) * (1.0 - ss(0.2, 0.4, 1.0 - uv.y)));
    direction *= (0.5 + 0.5 * uv.y * uv.y);
    direction *= cw;
    direction -= t;
    f.direction = direction; f.bump = bump; f.edge = edge; f.diagBL = diagBL; f.diagTL = diagTL;
    return f;
}

static float3 material(float2 uv, float time, float4 tint, float repetition, float softness,
                       float shiftRed, float shiftBlue, float distortion, float contour, float angle) {
    float t = 0.3 * (time + 2.8);
    float cw = repetition * 2.0;
    float noise = snoise(uv - t);
    Field f = field(uv, t, noise, cw, contour, distortion, angle);
    Field fx = field(uv + float2(TEXEL, 0.0), t, noise, cw, contour, distortion, angle);
    Field fy = field(uv + float2(0.0, TEXEL), t, noise, cw, contour, distortion, angle);
    float fw = abs(fx.direction - f.direction) + abs(fy.direction - f.direction);
    float edge = f.edge, bump = f.bump, direction = f.direction;
    float3 c1 = float3(0.98, 0.98, 1.0);
    float3 c2 = float3(0.1, 0.1, 0.1 + 0.1 * ss(0.7, 1.3, f.diagTL));
    float thin1 = 0.12 / cw * (1.0 - 0.4 * bump);
    float thin2 = 0.07 / cw * (1.0 + 0.4 * bump);
    float3 w = float3(cw * thin1, cw * thin2, 1.0 - thin1 - thin2);
    float disp = clamp(1.0 - bump, 0.0, 1.0);
    float dR = disp + 0.03 * bump * noise;
    dR += 5.0 * (ss(-0.1, 0.2, uv.y) * (1.0 - ss(0.1, 0.5, uv.y))) * (ss(0.4, 0.6, bump) * (1.0 - ss(0.4, 1.0, bump)));
    dR -= f.diagBL;
    float dB = disp * 1.3;
    dB += (ss(0.0, 0.4, uv.y) * (1.0 - ss(0.1, 0.8, uv.y))) * (ss(0.4, 0.6, bump) * (1.0 - ss(0.4, 0.8, bump)));
    dB -= 0.2 * edge;
    dR *= shiftRed / 20.0;
    dB *= shiftBlue / 20.0;
    float blur = softness / 15.0;
    w[1] -= 0.02 * ss(0.0, 1.0, edge + bump);
    float r = colorChanges(c1.r, c2.r, fract(direction + dR), w, blur + fw, bump, tint.r, tint.a);
    float g = colorChanges(c1.g, c2.g, fract(direction), w, blur + fw, bump, tint.g, tint.a);
    float b = colorChanges(c1.b, c2.b, fract(direction - dB), w, blur + fw, bump, tint.b, tint.a);
    return float3(r, g, b);
}

static inline float sdRound(float2 p, float2 halfSize, float r) {
    float2 q = abs(p) - halfSize + r;
    return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r;
}

static inline float4 over(float4 dst, float3 rgb, float a) { return float4(rgb * a, a) + dst * (1.0 - a); }

static inline float segDist(float2 p, float2 a, float2 b) {
    float2 pa = p - a, ba = b - a;
    float h = clamp(dot(pa, ba) / max(dot(ba, ba), 1e-5), 0.0, 1.0);
    return length(pa - ba * h);
}

// A stroke `w` wide, Gaussian-ish blur `s`.
static inline float blurStroke(float d, float w, float s) { return 1.0 - ss(w * 0.5 - 1.2 * s - 0.3, w * 0.5 + 1.2 * s + 0.3, d); }

fragment float4 lmFragment(VOut in [[stage_in]], constant float4 *u [[buffer(0)]]) {
    float scale = u[2].x;
    float2 p = in.position.xy / scale;           // canvas points, y down
    float2 q = p - u[0].zw;                      // box points
    float2 size = u[1].xy;
    float radius = u[1].z, ring = u[1].w;
    float aa = 1.0 / scale;
    float d = sdRound(q - size * 0.5, size * 0.5, radius);
    float inside = clamp(0.5 - d / aa, 0.0, 1.0);
    float innerCov = clamp(0.5 - (d + ring) / aa, 0.0, 1.0);
    float band = inside * (1.0 - innerCov);
    bool dark = u[7].w > 0.5;

    float4 col = float4(0.0);
    // Light themes: a soft contact shadow so the white face lifts off the panel.
    if (!dark) {
        float ds = sdRound(q - float2(0.0, 1.5) - size * 0.5, size * 0.5, radius);
        col = over(col, float3(0.0), 0.13 * (1.0 - ss(-1.0, 5.0, ds)) * (1.0 - inside));
    }
    // Surface under the content.
    col = over(col, u[8].rgb, u[8].a * inside);
    // Liquid-metal band.
    if (band > 0.0) {
        float2 uv = u[3].xy + q * u[3].zw;
        float3 m = material(uv, u[2].y * u[11].x, u[5], u[6].x, u[6].y, u[6].z, u[6].w, u[7].x, u[7].y, u[7].z);
        m += 1.0 / 256.0 * (fract(sin(dot(0.014 * in.position.xy, float2(12.9898, 78.233))) * 43758.5453123) - 0.5);
        col = over(col, m, band * u[2].z);
    }
    // Dark hairline just outside the circle.
    if (u[12].y > 0.0) {
        float hair = clamp(0.5 - (d - 1.0) / aa, 0.0, 1.0) * (1.0 - inside);
        col = over(col, float3(0.0), hair * u[12].y);
    }
    // Rim tint over the band.
    col = over(col, u[9].rgb, u[9].a * band);
    // Wandering halo: blurred strokes along a short piece of the edge at the hotspot.
    float hop = u[10].w;
    if (hop > 0.001) {
        float2 hp = u[10].xy;
        float2 tg = float2(cos(u[10].z), sin(u[10].z));
        float hl = u[11].w;
        float sd = segDist(q, hp - tg * hl, hp + tg * hl);
        float h = 0.0;
        h = h + (1.0 - h) * 0.385 * blurStroke(sd, 26.4, 8.4);
        h = h + (1.0 - h) * 0.595 * blurStroke(sd, 15.6, 4.8);
        h = h + (1.0 - h) * 0.70 * blurStroke(sd, 7.2, 2.1);
        h = h + (1.0 - h) * 0.70 * blurStroke(sd, 3.0, 0.9);
        // Catch-light right on the band.
        float xd = segDist(q, hp - tg * hl * 0.4, hp + tg * hl * 0.4);
        float x = 0.85 * blurStroke(xd, 1.33, 0.67);
        x = x + (1.0 - x) * blurStroke(xd, 0.67, 0.45);
        float maskK = 0.5 + 0.5 * band;          // halo shows at half strength off the band
        if (dark) {
            float3 tint = u[4].rgb;
            col = over(col, tint, clamp(h * hop * 0.7 * maskK, 0.0, 1.0));
            col = over(col, float3(1.0), clamp(x * hop * band, 0.0, 1.0));
        } else {
            float3 tint = u[4].rgb;
            col = over(col, tint, clamp(h * hop * 0.30 * maskK, 0.0, 1.0));
            col = over(col, float3(1.0), clamp(x * hop * band * 0.8, 0.0, 1.0));
        }
    }
    // Inner-shadow hairline: the band minus itself shifted 1pt down, white 90%.
    if (u[12].x > 0.0) {
        float d2 = sdRound(q - float2(0.0, 1.0) - size * 0.5, size * 0.5, radius);
        float in2 = clamp(0.5 - d2 / (aa + 0.5), 0.0, 1.0);
        float inn2 = clamp(0.5 - (d2 + ring) / (aa + 0.5), 0.0, 1.0);
        float band2 = in2 * (1.0 - inn2);
        float rimA = band * (1.0 - band2) * (dark ? 0.9 : 0.75);
        col = over(col, float3(1.0), rimA);
    }
    // bgra8Unorm target: swizzle happens in the attachment, return rgba.
    return col;
}
"""#
}

// MARK: - Live view

/// CAMetalLayer host. At most 30 fps, and only while it is on screen, motion is allowed,
/// and the Mac is not in Low Power Mode.
final class MetalButtonLayerView: NSView {
    var params: MetalButtonParams { didSet { needsFrame = true; refreshClock() } }
    private let metal = CAMetalLayer()
    private let halo = MetalHaloState()
    private var link: CADisplayLink?
    private var needsFrame = true
    private let start = CACurrentMediaTime()
    /// Material time where it froze (Reduce Motion / Low Power), so the frame does not jump on resume.
    private var frozenAt: Double?
    private var offset: Double = 0

    init(params: MetalButtonParams) {
        self.params = params
        super.init(frame: .zero)
        wantsLayer = true
        metal.device = MetalButtonRenderer.shared.device
        metal.pixelFormat = .bgra8Unorm
        metal.framebufferOnly = true
        metal.isOpaque = false
        metal.contentsGravity = .resize
        layer = metal
        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(environmentChanged), name: .NSProcessInfoPowerStateDidChange, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(environmentChanged),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit {
        NotificationCenter.default.removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self, name: NSWindow.didChangeOcclusionStateNotification, object: nil)
        if let window {
            NotificationCenter.default.addObserver(self, selector: #selector(environmentChanged),
                name: NSWindow.didChangeOcclusionStateNotification, object: window)
        }
        refreshClock()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsFrame = true
        layout()
    }

    override func layout() {
        super.layout()
        let s = window?.backingScaleFactor ?? 2
        metal.contentsScale = s
        metal.drawableSize = CGSize(width: bounds.width * s, height: bounds.height * s)
        needsFrame = true
        drawFrame()
    }

    @objc private func environmentChanged() { DispatchQueue.main.async { [weak self] in self?.refreshClock() } }

    private var animates: Bool {
        guard let window, window.isVisible, window.occlusionState.contains(.visible), !isHiddenOrHasHiddenAncestor else { return false }
        return !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion && !ProcessInfo.processInfo.isLowPowerModeEnabled
    }

    private func now() -> Double { CACurrentMediaTime() - start - offset }

    private func refreshClock() {
        if animates {
            if let f = frozenAt { offset = (CACurrentMediaTime() - start) - f; frozenAt = nil }
            if link == nil {
                let l = displayLink(target: self, selector: #selector(step))
                l.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 30, preferred: 30)
                l.add(to: .main, forMode: .common)
                link = l
            }
        } else {
            if frozenAt == nil { frozenAt = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 6.0 : now() }
            link?.invalidate(); link = nil
            needsFrame = true
            drawFrame()
        }
    }

    @objc private func step() { needsFrame = true; drawFrame() }

    private func drawFrame() {
        guard needsFrame, bounds.width > 1, bounds.height > 1, window != nil else { return }
        needsFrame = false
        MetalButtonRenderer.shared.draw(params, time: frozenAt ?? now(), scale: metal.contentsScale, halo: halo, into: metal)
    }
}

private struct MetalButtonLayer: NSViewRepresentable {
    var params: MetalButtonParams
    func makeNSView(context: Context) -> MetalButtonLayerView { MetalButtonLayerView(params: params) }
    func updateNSView(_ view: MetalButtonLayerView, context: Context) {
        let p = view.params
        if p.style != params.style || p.dark != params.dark || p.size != params.size || p.circle != params.circle
            || p.surface != params.surface || p.margin != params.margin { view.params = params }
    }
}

/// The metal face behind a button's label: surface, band, rim and halo. Overflows by `margin`.
struct MetalButtonFace: View {
    var style: AddButtonStyle
    var dark: Bool
    var circle: Bool
    /// Render flags pass a time; the app passes nil and animates.
    var snapshotTime: Double? = nil
    static let margin: CGFloat = 18

    static func surface(dark: Bool) -> SIMD4<Float> {
        dark ? SIMD4(0.153, 0.153, 0.153, 1) : SIMD4(1, 1, 1, 1)
    }

    var body: some View {
        GeometryReader { g in
            let p = MetalButtonParams(style: style, dark: dark, size: g.size, margin: Self.margin, circle: circle,
                                      surface: Self.surface(dark: dark))
            Group {
                if let t = snapshotTime {
                    if let img = MetalButtonFace.still(p, time: t) {
                        Image(decorative: img, scale: 4)
                    }
                } else {
                    MetalButtonLayer(params: p)
                }
            }
            .frame(width: g.size.width + 2 * Self.margin, height: g.size.height + 2 * Self.margin)
            .offset(x: -Self.margin, y: -Self.margin)
        }
        .allowsHitTesting(false)
    }

    /// Render flags step one halo per (style, theme, shape) through time, so the halo moves like it does live.
    @MainActor private static var halos: [String: MetalHaloState] = [:]
    /// Fresh halos for the next theme of a render run.
    @MainActor static func resetStills() { halos.removeAll() }
    @MainActor static func still(_ p: MetalButtonParams, time: Double) -> CGImage? {
        let key = "\(p.style.rawValue)-\(p.dark)-\(p.circle)-\(p.size.width)"
        let h = halos[key] ?? MetalHaloState()
        halos[key] = h
        return MetalButtonRenderer.shared.image(p, time: time, scale: 4, halo: h)
    }
}

// MARK: - The add button

/// The round "+" (or the docked "Add" pill) in the chosen Button style.
struct AddTaskButtonLabel: View {
    var style: AddButtonStyle
    var theme: Theme
    var pill: Bool
    var snapshotTime: Double? = nil

    private static let tomato = LinearGradient(colors: [Color(red: 0.96, green: 0.38, blue: 0.30), Color(red: 0.82, green: 0.22, blue: 0.17)],
                                               startPoint: .top, endPoint: .bottom)

    /// Metal falls back to Classic when the GPU pipeline could not be built.
    private var metal: Bool { style != .classic && MetalButtonRenderer.shared.isAvailable }
    private var glyph: Color {
        guard metal else { return .white }
        return theme.isDark ? Color(white: 0.96) : Color(white: 0.13)
    }

    var body: some View {
        if pill {
            HStack(spacing: 5) {
                Image(systemName: "plus").font(.system(size: 12, weight: .bold))
                Text("Add").font(.system(size: 13, weight: .semibold))
            }
            .foregroundStyle(glyph)
            .padding(.horizontal, 14)
            .frame(height: 28)
            .background {
                if metal {
                    MetalButtonFace(style: style, dark: theme.isDark, circle: false, snapshotTime: snapshotTime)
                } else {
                    Capsule().fill(Self.tomato)
                }
            }
            .contentShape(Capsule())
        } else {
            Image(systemName: "plus")
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(glyph)
                .frame(width: 44, height: 44)
                .background {
                    if metal {
                        MetalButtonFace(style: style, dark: theme.isDark, circle: true, snapshotTime: snapshotTime)
                    } else {
                        Circle().fill(Self.tomato)
                            .shadow(color: Color(red: 0.6, green: 0.1, blue: 0.05).opacity(0.45), radius: 5, y: 2)
                    }
                }
                .contentShape(Circle())
        }
    }
}
