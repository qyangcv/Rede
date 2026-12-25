import AppKit
import ImageIO
import Metal
import QuartzCore
import SwiftUI

struct PaperBackground: View {
    let background: BackgroundColor

    @Environment(\.colorScheme) private var colorScheme
    #if DEBUG
    private var tuner = PaletteTuner.shared
    #endif

    private var appearance: PaperAppearance {
        let hex: String
        #if DEBUG
        if tuner.background.wholeMatch(of: /#[0-9a-fA-F]{6}/) != nil {
            hex = tuner.background
        } else {
            hex = background.color(for: colorScheme)
        }
        #else
        hex = background.color(for: colorScheme)
        #endif
        return PaperAppearance(hex: hex, isDark: colorScheme == .dark)
    }

    var body: some View {
        PaperBackgroundRepresentable(appearance: appearance)
    }
}

private struct PaperAppearance: Equatable {
    let rgb: SIMD3<Float>
    let grainOpacity: Float
    let baseColor: SIMD3<Float>

    init(hex: String, isDark: Bool) {
        let value = UInt32(hex.dropFirst(), radix: 16) ?? 0
        let r = Float((value >> 16) & 0xFF) / 255
        let g = Float((value >> 8) & 0xFF) / 255
        let b = Float(value & 0xFF) / 255
        self.rgb = SIMD3<Float>(r, g, b)
        let alpha: Float = isDark ? 0.032 : 0.09
        self.grainOpacity = alpha
        let gray = Float(161) / 255 * alpha
        let inv = 1 - alpha
        self.baseColor = SIMD3<Float>(
            min(max((r - gray) / inv, 0), 1),
            min(max((g - gray) / inv, 0), 1),
            min(max((b - gray) / inv, 0), 1)
        )
    }

    var cgColor: CGColor {
        CGColor(
            colorSpace: PaperMetalRenderer.sRGB,
            components: [CGFloat(rgb.x), CGFloat(rgb.y), CGFloat(rgb.z), 1]
        ) ?? NSColor.windowBackgroundColor.cgColor
    }
}

private struct PaperBackgroundRepresentable: NSViewRepresentable {
    let appearance: PaperAppearance

    func makeNSView(context: Context) -> PaperBackgroundNSView {
        PaperBackgroundNSView(surface: appearance)
    }

    func updateNSView(_ nsView: PaperBackgroundNSView, context: Context) {
        nsView.surface = appearance
    }
}

private final class PaperBackgroundNSView: NSView {
    private let renderer = PaperMetalRenderer.shared
    private var lastRenderedSize: CGSize = .zero
    private var lastRenderedScale: CGFloat = 0
    private var lastRenderedSurface: PaperAppearance?

    var surface: PaperAppearance {
        didSet {
            guard surface != oldValue else { return }
            layer?.backgroundColor = surface.cgColor
            renderIfNeeded()
        }
    }

    init(surface: PaperAppearance) {
        self.surface = surface
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .duringViewResize
        layerContentsPlacement = .topLeft
        layer?.backgroundColor = surface.cgColor
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError()
    }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }
    override var wantsUpdateLayer: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func makeBackingLayer() -> CALayer {
        let layer = CAMetalLayer()
        layer.device = renderer?.device
        layer.pixelFormat = .bgra8Unorm
        layer.colorspace = PaperMetalRenderer.sRGB
        layer.isOpaque = true
        layer.presentsWithTransaction = true
        layer.displaySyncEnabled = false
        layer.contentsGravity = .topLeft
        layer.actions = [
            "bounds": NSNull(),
            "position": NSNull(),
            "frame": NSNull(),
            "contents": NSNull(),
            "contentsScale": NSNull(),
            "backgroundColor": NSNull(),
        ]
        return layer
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        renderIfNeeded()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        renderIfNeeded()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        renderIfNeeded()
    }

    override func layout() {
        super.layout()
        renderIfNeeded()
    }

    override func updateLayer() {
        renderIfNeeded()
    }

    private func renderIfNeeded() {
        guard let metalLayer = layer as? CAMetalLayer else { return }
        metalLayer.backgroundColor = surface.cgColor
        guard let renderer, bounds.width > 0, bounds.height > 0 else { return }
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        let drawableSize = CGSize(
            width: max(1, (bounds.width * scale).rounded()),
            height: max(1, (bounds.height * scale).rounded())
        )
        if drawableSize == lastRenderedSize,
           scale == lastRenderedScale,
           surface == lastRenderedSurface {
            return
        }
        if metalLayer.contentsScale != scale {
            metalLayer.contentsScale = scale
        }
        if metalLayer.drawableSize != drawableSize {
            metalLayer.drawableSize = drawableSize
        }
        guard renderer.draw(into: metalLayer, appearance: surface, scale: scale) else { return }
        lastRenderedSize = drawableSize
        lastRenderedScale = scale
        lastRenderedSurface = surface
    }
}

private final class PaperMetalRenderer {
    static let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
    static let shared = PaperMetalRenderer()

    private struct Uniforms {
        var baseColorAndOpacity: SIMD4<Float>
        var scaleParams: SIMD4<Float>
    }

    let device: MTLDevice
    private let queue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState
    private let sampler: MTLSamplerState
    private let fibers: MTLTexture
    private let pulp: MTLTexture

    private static let shaderSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct Uniforms {
        float4 baseColorAndOpacity;
        float4 scaleParams;
    };

    struct VertexOut {
        float4 position [[position]];
    };

    vertex VertexOut paperVertex(uint vid [[vertex_id]]) {
        float2 pos = float2((vid == 1) ? 3.0 : -1.0, (vid == 2) ? 3.0 : -1.0);
        VertexOut out;
        out.position = float4(pos, 0.0, 1.0);
        return out;
    }

    fragment float4 paperFragment(
        VertexOut in [[stage_in]],
        constant Uniforms &u [[buffer(0)]],
        texture2d<float> fibers [[texture(0)]],
        texture2d<float> pulp [[texture(1)]],
        sampler s [[sampler(0)]]
    ) {
        float alpha = u.baseColorAndOpacity.w;
        float3 base = u.baseColorAndOpacity.xyz;
        float2 pt = in.position.xy * u.scaleParams.x;
        float f = fibers.sample(s, pt / 768.0).r;
        float p = pulp.sample(s, pt / 541.0).r;
        float grain = mix(f, p, 0.34);
        return float4(mix(base, float3(grain), alpha), 1.0);
    }
    """

    private init?() {
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue(),
              let library = try? device.makeLibrary(source: Self.shaderSource, options: nil),
              let vertex = library.makeFunction(name: "paperVertex"),
              let fragment = library.makeFunction(name: "paperFragment") else {
            return nil
        }

        let pipelineDescriptor = MTLRenderPipelineDescriptor()
        pipelineDescriptor.vertexFunction = vertex
        pipelineDescriptor.fragmentFunction = fragment
        pipelineDescriptor.colorAttachments[0].pixelFormat = .bgra8Unorm

        let samplerDescriptor = MTLSamplerDescriptor()
        samplerDescriptor.sAddressMode = .repeat
        samplerDescriptor.tAddressMode = .repeat
        samplerDescriptor.minFilter = .linear
        samplerDescriptor.magFilter = .linear
        samplerDescriptor.mipFilter = .linear

        guard let pipeline = try? device.makeRenderPipelineState(descriptor: pipelineDescriptor),
              let sampler = device.makeSamplerState(descriptor: samplerDescriptor),
              let fibers = Self.loadTexture(named: "paper-fibers.png", device: device, queue: queue),
              let pulp = Self.loadTexture(named: "paper-pulp.png", device: device, queue: queue) else {
            return nil
        }

        self.device = device
        self.queue = queue
        self.pipeline = pipeline
        self.sampler = sampler
        self.fibers = fibers
        self.pulp = pulp
    }

    func draw(into layer: CAMetalLayer, appearance: PaperAppearance, scale: CGFloat) -> Bool {
        guard let drawable = layer.nextDrawable(),
              let commandBuffer = queue.makeCommandBuffer() else {
            return false
        }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = drawable.texture
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store

        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else {
            return false
        }
        var uniforms = Uniforms(
            baseColorAndOpacity: SIMD4<Float>(
                appearance.baseColor.x,
                appearance.baseColor.y,
                appearance.baseColor.z,
                appearance.grainOpacity
            ),
            scaleParams: SIMD4<Float>(Float(1 / scale), 0, 0, 0)
        )
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 0)
        encoder.setFragmentTexture(fibers, index: 0)
        encoder.setFragmentTexture(pulp, index: 1)
        encoder.setFragmentSamplerState(sampler, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()

        commandBuffer.commit()
        commandBuffer.waitUntilScheduled()
        drawable.present()
        return true
    }

    private static func loadTexture(named name: String, device: MTLDevice, queue: MTLCommandQueue) -> MTLTexture? {
        guard let url = Bundle.main.url(forResource: name, withExtension: nil),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            return nil
        }
        let width = image.width
        let height = image.height
        let rgbaBytesPerRow = width * 4
        var rgba = [UInt8](repeating: 255, count: height * rgbaBytesPerRow)
        guard let context = CGContext(
            data: &rgba,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: rgbaBytesPerRow,
            space: sRGB,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))

        let pixelCount = width * height
        var gray = [UInt8](repeating: 0, count: pixelCount)
        for index in 0..<pixelCount {
            gray[index] = rgba[index * 4]
        }

        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .r8Unorm,
            width: width,
            height: height,
            mipmapped: true
        )
        descriptor.usage = .shaderRead
        guard let texture = device.makeTexture(descriptor: descriptor) else {
            return nil
        }
        texture.replace(
            region: MTLRegionMake2D(0, 0, width, height),
            mipmapLevel: 0,
            withBytes: gray,
            bytesPerRow: width
        )
        if let commandBuffer = queue.makeCommandBuffer(),
           let blit = commandBuffer.makeBlitCommandEncoder() {
            blit.generateMipmaps(for: texture)
            blit.endEncoding()
            commandBuffer.commit()
            commandBuffer.waitUntilCompleted()
        }
        return texture
    }
}
