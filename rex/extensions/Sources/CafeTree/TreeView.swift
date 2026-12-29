import AppKit
import QuartzCore
import simd

/// Draws the tree in a transparent Metal layer while it is in a window, and lets the pointer play with it.
///
/// It reads the pointer on each frame instead of from events,
/// because the lock screen takes the events of a screen saver.
open class TreeView: NSView {
    public let garden: Garden
    private let renderer: TreeRenderer
    private let metalLayer = CAMetalLayer()
    private var link: CADisplayLink?
    private var lastFrame: CFTimeInterval?
    private var pointer: SIMD2<Float>?
    private var press: (at: SIMD2<Float>, isDrag: Bool)?
    private var wasPressed = true

    open var followsPointer: Bool { true }

    public init?(renderer: TreeRenderer) {
        guard let garden = Garden(device: renderer.device) else { return nil }
        self.garden = garden
        self.renderer = renderer
        super.init(frame: .zero)
        metalLayer.device = renderer.device
        metalLayer.pixelFormat = TreeRenderer.pixelFormat
        metalLayer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        metalLayer.isOpaque = false
        wantsLayer = true
        autoresizingMask = [.width, .height]
    }

    public required init?(coder: NSCoder) { nil }

    open override func makeBackingLayer() -> CALayer { metalLayer }

    open override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        link?.invalidate()
        link = nil
        lastFrame = nil
        guard window != nil else { return }
        let link = displayLink(target: self, selector: #selector(draw(link:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    @objc open func draw(link: CADisplayLink) {
        let size = convertToBacking(bounds).size
        guard size.width >= 1, size.height >= 1 else { return }
        let seconds = Float(min(0.1, link.targetTimestamp - (lastFrame ?? link.targetTimestamp)))
        lastFrame = link.targetTimestamp
        garden.size = [Float(bounds.width), Float(bounds.height)]
        followPointer(for: seconds)
        garden.advance(by: seconds)

        if metalLayer.drawableSize != size { metalLayer.drawableSize = size }
        guard let drawable = metalLayer.nextDrawable() else { return }
        renderer.render(garden, into: drawable.texture) { $0.present(drawable) }
    }

    private func followPointer(for seconds: Float) {
        guard let window, followsPointer else {
            pointer = nil
            press = nil
            wasPressed = true
            return
        }
        let location = convert(window.convertPoint(fromScreen: NSEvent.mouseLocation), from: nil)
        let point = SIMD2(Float(location.x), Float(bounds.height - location.y))
        let delta = point - (pointer ?? point)
        let isPressed = NSEvent.pressedMouseButtons & 1 == 1
        defer {
            pointer = point
            wasPressed = isPressed
        }
        if isPressed, !wasPressed, bounds.contains(location) { press = (point, false) }
        if let press, isPressed, !press.isDrag, length(point - press.at) > 6 { self.press?.isDrag = true }
        if press?.isDrag == true, isPressed {
            garden.drag(by: delta)
        } else if bounds.contains(location) {
            garden.brush(at: point, by: delta, in: seconds)
        }
        guard !isPressed, let press else { return }
        if !press.isDrag { garden.click(at: press.at) }
        self.press = nil
    }
}
