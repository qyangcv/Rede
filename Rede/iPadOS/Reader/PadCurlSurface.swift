import CoreImage.CIFilterBuiltins
import Metal
import QuartzCore
import UIKit

@MainActor
final class PadCurlSurface: UIView {
    override class var layerClass: AnyClass { CAMetalLayer.self }

    private var surface: CAMetalLayer { layer as! CAMetalLayer }
    private let queue: MTLCommandQueue
    private let context: CIContext
    private let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    private let curl = CIFilter.pageCurlWithShadowTransition()
    private var direction = PageDirection.next
    private var warmed = false

    override init(frame: CGRect) {
        let device = MTLCreateSystemDefaultDevice()!
        let queue = device.makeCommandQueue()!
        self.queue = queue
        context = CIContext(mtlCommandQueue: queue, options: [.cacheIntermediates: false])
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isOpaque = true
        surface.device = device
        surface.framebufferOnly = false
        surface.colorspace = colorSpace
        surface.presentsWithTransaction = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError()
    }

    func prepare(from: UIImage, to: UIImage, direction: PageDirection) {
        let source = CIImage(cgImage: from.cgImage!)
        let target = CIImage(cgImage: to.cgImage!)
        let extent = source.extent
        surface.drawableSize = extent.size
        curl.inputImage = source
        curl.targetImage = target
        curl.backsideImage = target.oriented(.upMirrored)
        curl.extent = extent
        curl.shadowExtent = extent
        self.direction = direction
        curl.shadowSize = 0.5
    }

    func warm(with page: UIImage) {
        guard !warmed else { return }
        warmed = true
        prepare(from: page, to: page, direction: .next)
        defer { clear() }
        guard let source = curl.inputImage, let sheet = frame(at: 0.5) else { return }
        let bounds = source.extent
        Task.detached(priority: .userInitiated) { [context, device = queue.device] in
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm,
                                                                      width: Int(bounds.width),
                                                                      height: Int(bounds.height),
                                                                      mipmapped: false)
            descriptor.usage = [.shaderWrite, .renderTarget]
            descriptor.storageMode = .private
            guard let texture = device.makeTexture(descriptor: descriptor) else { return }
            let destination = CIRenderDestination(mtlTexture: texture, commandBuffer: nil)
            for image in [source, sheet] {
                try? context.prepareRender(image, from: bounds, to: destination, at: .zero)
            }
        }
    }

    private func frame(at progress: CGFloat, tilt: CGFloat? = nil) -> CIImage? {
        let width = curl.extent.width
        let travel = width * progress
        if travel < 0.5 { return curl.inputImage }
        if width - travel < 0.5 { return curl.targetImage }

        let lift = sin(.pi * progress)
        let radius = width * 0.065 * lift
        let angle = tilt ?? (.pi / 90) * lift * lift
        let across = cos(angle)
        let rise = curl.extent.height * abs(sin(angle))
        let fold = (travel * across + rise + .pi * radius) / 2
        curl.angle = Float(direction == .next ? .pi - angle : angle)
        curl.radius = Float(radius)
        curl.time = Float(fold / (width * across + rise + radius))
        curl.shadowAmount = Float(0.4 * lift * lift)
        return curl.outputImage
    }

    func draw(progress: CGFloat, tilt: CGFloat? = nil, onPresented: (@MainActor @Sendable () -> Void)? = nil) -> Bool {
        guard let image = frame(at: progress, tilt: tilt),
              let buffer = queue.makeCommandBuffer(), let drawable = surface.nextDrawable() else { return false }
        if let onPresented {
            #if targetEnvironment(simulator)
            buffer.addCompletedHandler { _ in
                Task { @MainActor in onPresented() }
            }
            #else
            drawable.addPresentedHandler { _ in
                Task { @MainActor in onPresented() }
            }
            #endif
        }
        context.render(image, to: drawable.texture, commandBuffer: buffer, bounds: curl.extent, colorSpace: colorSpace)
        buffer.commit()
        buffer.waitUntilScheduled()
        drawable.present()
        return true
    }

    func clear() {
        curl.inputImage = nil
        curl.targetImage = nil
        curl.backsideImage = nil
    }
}
