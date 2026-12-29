import Metal
import simd

struct Camera {
    let position: Vector
    let right: Vector
    let up: Vector
    let back: Vector

    init(from position: Vector, to target: Vector) {
        self.position = position
        back = normalize(position - target)
        right = normalize(cross([0, 1, 0], back))
        up = cross(back, right)
    }

    var view: float4x4 {
        float4x4(rows: [
            SIMD4(right, -dot(right, position)), SIMD4(up, -dot(up, position)),
            SIMD4(back, -dot(back, position)), [0, 0, 0, 1],
        ])
    }
}

struct TreeBuffers {
    let leaves: MTLBuffer
    let fellAt: MTLBuffer
    let bark: MTLBuffer
    let barkIndices: MTLBuffer

    init?(for tree: Tree, fellAt time: Float, on device: MTLDevice) {
        func buffer<Element: BitwiseCopyable>(_ elements: [Element]) -> MTLBuffer? {
            device.makeBuffer(bytes: elements, length: elements.count * MemoryLayout<Element>.stride)
        }
        guard let leaves = buffer(tree.leaves),
            let fellAt = buffer(Array(repeating: time, count: tree.leaves.count)),
            let bark = buffer(tree.bark), let barkIndices = buffer(tree.barkIndices)
        else { return nil }
        self.leaves = leaves
        self.fellAt = fellAt
        self.bark = bark
        self.barkIndices = barkIndices
    }
}

private func smoothCube(_ share: Float) -> Float {
    share < 0.5 ? 4 * share * share * share : 1 - pow(2 - 2 * share, 3) / 2
}

/// The tree and everything that moves in it.
/// Ported from https://github.com/polo871209/opengarden/blob/main/packages/core/src/garden.ts
public final class Garden {
    static let halfFov = tan(Float.pi / 12)
    private static let growSeconds: Float = 1.7
    private static let blowSeconds: Float = 0.55
    private static let wipeSeconds: Float = 0.85
    private static let regrowSeconds: Float = 18
    private static let never: Float = -1e9

    private let device: MTLDevice
    private(set) var tree: Tree
    private(set) var buffers: TreeBuffers
    private(set) var falling: FallingLeaves

    private(set) var time: Float = 0
    private(set) var grow: Float = 0
    private(set) var blow: Float = 0
    private(set) var season = Season.spring
    private(set) var incoming: Season?
    private(set) var wipe: Float = 0
    var size: SIMD2<Float> = [1, 1]

    private var growth: Float = 0
    private var isBlowing = false
    private var spin: Float = 0
    private var spinVelocity: Float = 0
    private var tilt: Float = 11
    private var random = Random(state: 4242)
    private var lastKnock: (time: Float, position: Vector) = (-1, .zero)
    private var lastSweep: Float = -1

    init?(device: MTLDevice) {
        let tree = Tree(seed: 7)
        guard let buffers = TreeBuffers(for: tree, fellAt: Self.never, on: device), let falling = FallingLeaves(device: device)
        else { return nil }
        self.device = device
        self.tree = tree
        self.buffers = buffers
        self.falling = falling
    }

    private var isSettled: Bool { growth >= 1 && !isBlowing }
    private var windward: Vector { normalize([wind.x, 0.25, wind.z]) }

    var camera: Camera {
        let aspect = size.x / size.y
        let distance = max(
            (1.45 * tree.height + 0.6) / 2 / Self.halfFov,
            (1.5 * tree.width + 1) / 2 / Self.halfFov / aspect)
        let target: Vector = [0, 0.48 * tree.height, 0]
        let (turn, rise) = (spin * .pi / 180, tilt * .pi / 180)
        let direction = Vector(sin(turn) * cos(rise), sin(rise), cos(turn) * cos(rise))
        return Camera(from: target + direction * distance, to: target)
    }

    public func setSeason(_ next: Season) {
        guard next != incoming ?? season else { return }
        if let incoming { season = incoming }
        incoming = next
        wipe = 0
    }

    public func growNewTree() {
        guard !isBlowing else { return }
        isBlowing = true
        blow = 0
        sweep(Sweep(center: .zero, radius: 60, push: wind * 4.5, limit: FallingLeaves.capacity))
    }

    func advance(by seconds: Float) {
        time += seconds
        spin += spinVelocity * seconds * 60
        spinVelocity *= pow(0.9, seconds * 60)
        if isBlowing {
            blow = min(1, blow + seconds / Self.blowSeconds)
            grow = 1 - smoothCube(min(1, max(0, (blow - 0.3) / 0.62)))
            if blow >= 1 { replaceTree() }
        } else {
            growth = min(1, growth + seconds / Self.growSeconds)
            grow = 1 - pow(1 - growth, 1.8)
        }
        if let incoming {
            wipe += seconds / Self.wipeSeconds
            if wipe >= 1 {
                season = incoming
                self.incoming = nil
                wipe = 0
            }
        }
    }

    private func replaceTree() {
        let next = Tree(seed: UInt32.random(in: 1...999))
        guard let buffers = TreeBuffers(for: next, fellAt: Self.never, on: device) else { return }
        tree = next
        self.buffers = buffers
        falling.clear()
        isBlowing = false
        blow = 0
        growth = 0
        grow = 0
    }

    func drag(by delta: SIMD2<Float>) {
        spinVelocity = -0.3 * delta.x
        spin += spinVelocity
        tilt = min(40, max(1, tilt + 0.15 * delta.y))
    }

    func brush(at point: SIMD2<Float>, by delta: SIMD2<Float>, in seconds: Float) {
        guard isSettled, delta != .zero else { return }
        let camera = camera
        let ray = ray(through: point, from: camera)
        let speed = length(delta) / max(seconds, 1 / 240)
        let stroke = normalize(camera.right * delta.x - camera.up * delta.y)
        guard let hit = hitLeaf(from: camera.position, along: ray) else {
            guard speed > 40, time - lastSweep > 0.03,
                let spot = hitGround(from: camera.position, along: ray)
            else { return }
            let push = normalize(stroke + ray * 0.35)
            let flat = normalize(Vector(push.x, 0, push.z)) * min(2.6, speed / 600)
            if sweep(Sweep(center: spot, radius: 0.42, push: flat, limit: 14)) > 0 { lastSweep = time }
            return
        }
        if time - lastKnock.time < 0.05, distance(hit, lastKnock.position) < 0.35 { return }
        lastKnock = (time, hit)
        let count = 6 * min(3, max(0.7, speed / 500))
        knock(
            around: hit, radius: 0.75, count: Int(count + random.next()),
            push: normalize(stroke + ray * 0.35) * min(3, 0.4 + speed / 700))
    }

    func click(at point: SIMD2<Float>) {
        guard isSettled else { return }
        let camera = camera
        let ray = ray(through: point, from: camera)
        let hit = hitLeaf(from: camera.position, along: ray)
        if hit == nil, let spot = hitGround(from: camera.position, along: ray) {
            sweep(Sweep(center: spot, radius: 1.1, push: wind * 1.6, limit: 120))
        }
        let facing = hit == nil ? normalize(tree.crown - camera.position) : ray
        knock(
            around: hit ?? tree.crown, radius: 1.7, count: 90,
            push: normalize(windward * 0.6 + facing) * 2.4)
    }

    private func ray(through point: SIMD2<Float>, from camera: Camera) -> Vector {
        let across = (point.x / size.x * 2 - 1) * Self.halfFov * size.x / size.y
        let rise = (1 - point.y / size.y * 2) * Self.halfFov
        return normalize(camera.right * across + camera.up * rise - camera.back)
    }

    private var fallTimes: UnsafeMutablePointer<Float> {
        buffers.fellAt.contents().bindMemory(to: Float.self, capacity: tree.leaves.count)
    }

    private func hitLeaf(from origin: Vector, along ray: Vector) -> Vector? {
        let times = fallTimes
        var nearest = Float.infinity
        var hit: Vector?
        for index in 0..<tree.crownLeaves where time - times[index] >= Self.regrowSeconds {
            let offset = tree.leaves[index].position - origin
            let along = dot(offset, ray)
            if along > 0, along < nearest, length_squared(offset) - along * along < 0.0576 {
                nearest = along
                hit = tree.leaves[index].position
            }
        }
        return hit
    }

    private func hitGround(from origin: Vector, along ray: Vector) -> Vector? {
        guard ray.y < -0.01 else { return nil }
        var point = Vector()
        for _ in 0..<3 { point = origin + ray * ((moundHeight(at: point) - origin.y) / ray.y) }
        return point
    }

    private func drop(_ leaf: LooseLeaf) {
        let speed = ((incoming ?? season) == .winter ? 0.4 : 0.62) * random(0.75, 1.25)
        falling.launch(
            leaf, terminal: wind * 0.9 * random(0.45, 1.05) - [0, speed, 0], at: time, random: &random)
    }

    private func knock(around center: Vector, radius: Float, count: Int, push: Vector) {
        let times = fallTimes
        let near = (0..<tree.crownLeaves).filter {
            time - times[$0] >= Self.regrowSeconds
                && distance(tree.leaves[$0].position, center) < radius
        }
        for index in near.shuffled().prefix(count) {
            let leaf = tree.leaves[index]
            let scatter = Vector(random(-0.45, 0.45), random(0, 0.7), random(-0.45, 0.45))
            drop(
                LooseLeaf(
                    position: leaf.position, velocity: push * random(0.5, 1.3) + scatter,
                    size: leaf.positionSize.w, number: leaf.number))
            times[index] = time
        }
    }

    @discardableResult
    private func sweep(_ sweep: Sweep) -> Int {
        let lifted = falling.sweep(sweep, at: time, random: &random)
        lifted.forEach(drop)
        return lifted.count
    }
}
