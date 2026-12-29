import Metal
import simd

let wind: Vector = [-0.9404, 0, -0.3401]

func moundHeight(at spot: Vector) -> Float {
    0.32 * pow(max(0, 1 - (spot.x * spot.x + spot.z * spot.z) / 3.24), 1.3)
}

struct LooseLeaf {
    var position: Vector
    var velocity: Vector
    var size: Float
    var number: Float
}

struct Sweep {
    var center: Vector
    var radius: Float
    var push: Vector
    var limit: Int
}

struct FallingLeaves {
    private struct Fall {
        var startSpawn: SIMD4<Float>
        var velocityAirTime: SIMD4<Float>
        var terminalRestTime: SIMD4<Float>
        var seed: Float
        var size: Float
        var spin: Float
        var number: Float
    }

    private struct Rest {
        var position: Vector
        var from: Float
        var until: Float
    }

    static let capacity = 4000
    private static let drag: Float = 2.4
    private static let restSeconds: Float = 60
    private static let never: Float = -1e9

    let buffer: MTLBuffer
    private var rests = Array(repeating: Rest(position: .zero, from: 0, until: never), count: capacity)
    private var next = 0
    private var falls: UnsafeMutablePointer<Fall> {
        buffer.contents().bindMemory(to: Fall.self, capacity: Self.capacity)
    }

    init?(device: MTLDevice) {
        guard let buffer = device.makeBuffer(length: Self.capacity * MemoryLayout<Fall>.stride) else {
            return nil
        }
        self.buffer = buffer
        clear()
    }

    mutating func clear() {
        for index in 0..<Self.capacity { end(index) }
    }

    private mutating func end(_ index: Int) {
        falls[index].startSpawn.w = Self.never
        rests[index].until = Self.never
    }

    mutating func launch(
        _ leaf: LooseLeaf, terminal: Vector, at now: Float, random: inout Random
    ) {
        let (start, velocity) = (leaf.position, leaf.velocity)
        func position(_ time: Float) -> Vector {
            let eased = (1 - exp(-Self.drag * time)) / Self.drag
            return start + velocity * eased + terminal * (time - eased)
        }
        var airTime = max(0.1, (start.y - moundHeight(at: start)) / -terminal.y + 0.4)
        for _ in 0..<6 {
            let reached = position(airTime)
            let decay = exp(-Self.drag * airTime)
            let fallRate = velocity.y * decay + terminal.y * (1 - decay)
            airTime = max(0, airTime - (reached.y - moundHeight(at: reached) - 0.02) / min(fallRate, -0.05))
        }
        falls[next] = Fall(
            startSpawn: SIMD4(start, now), velocityAirTime: SIMD4(velocity, airTime),
            terminalRestTime: SIMD4(terminal, Self.restSeconds),
            seed: random.next(), size: leaf.size, spin: random(1.2, 4), number: leaf.number)
        rests[next] = Rest(
            position: position(airTime), from: now + airTime + 0.15,
            until: now + airTime + Self.restSeconds - 2.5)
        next = (next + 1) % Self.capacity
    }

    mutating func sweep(
        _ sweep: Sweep, at now: Float, random: inout Random
    ) -> [LooseLeaf] {
        var lifted: [LooseLeaf] = []
        for index in rests.indices where lifted.count < sweep.limit {
            let rest = rests[index]
            guard now > rest.from, now < rest.until else { continue }
            let offset = Vector(rest.position.x - sweep.center.x, 0, rest.position.z - sweep.center.z)
            let distance = length(offset)
            guard distance <= sweep.radius else { continue }
            let closeness = 1 - distance / sweep.radius
            let away = distance > 0 ? offset / distance * 0.6 * closeness : .zero
            let lift = Vector(0, 0.9 + 1.4 * closeness + 0.6 * random.next(), 0)
            let start = Vector(
                rest.position.x, moundHeight(at: rest.position) + 0.05, rest.position.z)
            let fall = falls[index]
            lifted.append(
                LooseLeaf(
                    position: start, velocity: sweep.push * (0.6 + closeness) + away + lift,
                    size: fall.size, number: fall.number))
            end(index)
        }
        return lifted
    }
}
