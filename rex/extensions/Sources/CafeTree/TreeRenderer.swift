import Metal
import simd

private struct Frame {
    var looks: InlineArray<2, Look>
    var eye: float4x4
    var sun: float4x4
    var right: SIMD4<Float>
    var up: SIMD4<Float>
    var sunRight: SIMD4<Float>
    var sunUp: SIMD4<Float>
    var size: SIMD2<Float>
    var wipeOrigin: SIMD2<Float>
    var time: Float
    var grow: Float
    var blow: Float
    var treeHeight: Float
    var wipe: Float
    var crownLeaves: UInt32
}

public final class TreeRenderer {
    static let pixelFormat = MTLPixelFormat.bgra8Unorm
    private static let samples = 4
    private static let shadowSize = 2048
    static let petalCount = 150
    private static let snowflakeCount = 150

    public let device: MTLDevice
    private let queue: MTLCommandQueue
    private let shadowMap: MTLTexture
    private let depthState: MTLDepthStencilState
    private let leafShadowPipeline: MTLRenderPipelineState
    private let barkShadowPipeline: MTLRenderPipelineState
    private let leafPipeline: MTLRenderPipelineState
    private let ambientPipeline: MTLRenderPipelineState
    private let fallPipeline: MTLRenderPipelineState
    private let barkPipeline: MTLRenderPipelineState
    private let moundPipeline: MTLRenderPipelineState
    private var color: MTLTexture?
    private var depth: MTLTexture?

    public init?() throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue()
        else { return nil }
        let shadowDescriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .depth32Float, width: Self.shadowSize, height: Self.shadowSize, mipmapped: false)
        shadowDescriptor.usage = [.renderTarget, .shaderRead]
        shadowDescriptor.storageMode = .private
        let depthDescriptor = MTLDepthStencilDescriptor()
        depthDescriptor.depthCompareFunction = .less
        depthDescriptor.isDepthWriteEnabled = true
        guard let shadowMap = device.makeTexture(descriptor: shadowDescriptor),
            let depthState = device.makeDepthStencilState(descriptor: depthDescriptor)
        else { return nil }
        self.device = device
        self.queue = queue
        self.shadowMap = shadowMap
        self.depthState = depthState

        let library = try device.makeLibrary(source: shaders, options: nil)
        func pipeline(_ vertex: String, _ fragment: String?, isShadow: Bool = false) throws
            -> MTLRenderPipelineState
        {
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = library.makeFunction(name: vertex)
            descriptor.fragmentFunction = fragment.flatMap(library.makeFunction)
            descriptor.depthAttachmentPixelFormat = .depth32Float
            if !isShadow {
                descriptor.colorAttachments[0].pixelFormat = Self.pixelFormat
                descriptor.rasterSampleCount = Self.samples
                descriptor.isAlphaToCoverageEnabled = true
                descriptor.isAlphaToOneEnabled = true
            }
            return try device.makeRenderPipelineState(descriptor: descriptor)
        }
        leafShadowPipeline = try pipeline("leafShadowVertex", "leafShadowFragment", isShadow: true)
        barkShadowPipeline = try pipeline("barkShadowVertex", nil, isShadow: true)
        leafPipeline = try pipeline("leafVertex", "leafFragment")
        ambientPipeline = try pipeline("ambientVertex", "leafFragment")
        fallPipeline = try pipeline("fallVertex", "leafFragment")
        barkPipeline = try pipeline("barkVertex", "barkFragment")
        moundPipeline = try pipeline("moundVertex", "moundFragment")
    }

    func render(_ garden: Garden, into target: MTLTexture, present: (MTLCommandBuffer) -> Void) {
        resize(to: target)
        guard let commands = queue.makeCommandBuffer() else { return }
        var frame = frame(of: garden, size: [Float(target.width), Float(target.height)])

        let shadowPass = MTLRenderPassDescriptor()
        shadowPass.depthAttachment.texture = shadowMap
        shadowPass.depthAttachment.loadAction = .clear
        shadowPass.depthAttachment.storeAction = .store
        draw(commands, shadowPass, &frame) { encoder in
            drawTree(garden, encoder, leafShadowPipeline)
            drawBark(garden, encoder, barkShadowPipeline)
        }

        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = color
        pass.colorAttachments[0].resolveTexture = target
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        pass.colorAttachments[0].storeAction = .multisampleResolve
        pass.depthAttachment.texture = depth
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.storeAction = .dontCare
        draw(commands, pass, &frame) { encoder in
            encoder.setFragmentTexture(shadowMap, index: 0)
            drawBark(garden, encoder, barkPipeline)
            encoder.setRenderPipelineState(moundPipeline)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 24 * 72 * 6)
            drawTree(garden, encoder, leafPipeline)
            drawLeaves(garden.buffers.leaves, encoder, ambientPipeline, count: Self.petalCount + Self.snowflakeCount)
            drawLeaves(garden.falling.buffer, encoder, fallPipeline, count: FallingLeaves.capacity)
        }
        present(commands)
        commands.commit()
    }

    private func draw(
        _ commands: MTLCommandBuffer, _ pass: MTLRenderPassDescriptor, _ frame: inout Frame,
        _ body: (MTLRenderCommandEncoder) -> Void
    ) {
        guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return }
        encoder.setDepthStencilState(depthState)
        encoder.setVertexBytes(&frame, length: MemoryLayout<Frame>.stride, index: 0)
        encoder.setFragmentBytes(&frame, length: MemoryLayout<Frame>.stride, index: 0)
        body(encoder)
        encoder.endEncoding()
    }

    private func drawTree(
        _ garden: Garden, _ encoder: MTLRenderCommandEncoder, _ pipeline: MTLRenderPipelineState
    ) {
        encoder.setVertexBuffer(garden.buffers.fellAt, offset: 0, index: 2)
        drawLeaves(garden.buffers.leaves, encoder, pipeline, count: garden.tree.leaves.count)
    }

    private func drawLeaves(
        _ leaves: MTLBuffer, _ encoder: MTLRenderCommandEncoder, _ pipeline: MTLRenderPipelineState,
        count: Int
    ) {
        encoder.setRenderPipelineState(pipeline)
        encoder.setVertexBuffer(leaves, offset: 0, index: 1)
        encoder.drawPrimitives(
            type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: count)
    }

    private func drawBark(
        _ garden: Garden, _ encoder: MTLRenderCommandEncoder, _ pipeline: MTLRenderPipelineState
    ) {
        encoder.setRenderPipelineState(pipeline)
        encoder.setVertexBuffer(garden.buffers.bark, offset: 0, index: 1)
        encoder.drawIndexedPrimitives(
            type: .triangle, indexCount: garden.tree.barkIndices.count, indexType: .uint32,
            indexBuffer: garden.buffers.barkIndices, indexBufferOffset: 0)
    }

    private func resize(to target: MTLTexture) {
        guard color?.width != target.width || color?.height != target.height else { return }
        func attachment(_ format: MTLPixelFormat) -> MTLTexture? {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: format, width: target.width, height: target.height, mipmapped: false)
            descriptor.textureType = .type2DMultisample
            descriptor.sampleCount = Self.samples
            descriptor.usage = .renderTarget
            descriptor.storageMode = .memoryless
            return device.makeTexture(descriptor: descriptor)
        }
        color = attachment(Self.pixelFormat)
        depth = attachment(.depth32Float)
    }

    private func frame(of garden: Garden, size: SIMD2<Float>) -> Frame {
        let camera = garden.camera
        let halfFov = Garden.halfFov
        let distance = length(camera.position)
        let (near, far) = (max(0.5, distance - 14), distance + 20)
        let projection = float4x4(rows: [
            [1 / halfFov * size.y / size.x, 0, 0, 0], [0, 1 / halfFov, 0, 0],
            [0, 0, far / (near - far), near * far / (near - far)], [0, 0, -1, 0],
        ])
        let focus: Vector = [0, 2.5, 0]
        let sun = Camera(from: focus + Vector(0.8349, 0.3256, 0.4439) * 25, to: focus)
        let sunProjection = float4x4(diagonal: [1 / 8.5, 1 / 8.5, -1 / 60, 1])
        let eye = projection * camera.view
        let root = eye.columns.3
        let wipe = garden.wipe
        return Frame(
            looks: [Look(garden.season), Look(garden.incoming ?? garden.season)], eye: eye,
            sun: sunProjection * sun.view, right: SIMD4(camera.right, 0), up: SIMD4(camera.up, 0),
            sunRight: SIMD4(sun.right, 0), sunUp: SIMD4(sun.up, 0), size: size,
            wipeOrigin: [root.x, root.y] / root.w * 0.5 + 0.5, time: garden.time, grow: garden.grow,
            blow: garden.blow, treeHeight: garden.tree.height, wipe: wipe * wipe * (3 - 2 * wipe),
            crownLeaves: UInt32(garden.tree.crownLeaves))
    }
}
