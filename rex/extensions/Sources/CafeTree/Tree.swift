import simd

typealias Vector = SIMD3<Float>

struct Leaf {
    var positionSize: SIMD4<Float>
    var normalAngle: SIMD4<Float>
    var number: Float
    var arrival: Float
    var exposure: Float
    var isMoss: Float

    var position: Vector { [positionSize.x, positionSize.y, positionSize.z] }
}

struct BarkVertex {
    var positionArrival: SIMD4<Float>
    var normal: SIMD4<Float>
    var center: SIMD4<Float>
    var uv: SIMD4<Float>
}

/// mulberry32: https://gist.github.com/tommyettinger/46a874533244883189143505d203312c
struct Random {
    var state: UInt32

    mutating func next() -> Float {
        state &+= 0x6d2b_79f5
        var bits = (state ^ (state >> 15)) &* (1 | state)
        bits = (bits &+ ((bits ^ (bits >> 7)) &* (61 | bits))) ^ bits
        return Float(Double(bits ^ (bits >> 14)) / 4_294_967_296)
    }

    mutating func callAsFunction(_ low: Float, _ high: Float) -> Float {
        low + (high - low) * next()
    }
}

struct Branch {
    struct Point {
        var position: Vector
        var radius: Float
        var arrival: Float
    }

    var points: [Point]
    var length: Float

    func direction(_ index: Int) -> Vector {
        normalize(points[index].position - points[index - 1].position)
    }

    func station(_ share: Float) -> (point: Point, direction: Vector) {
        let at = share * Float(points.count - 1)
        let index = max(1, Int(at.rounded(.up)))
        let (from, to, mix) = (points[index - 1], points[index], at - Float(index - 1))
        let point = Point(
            position: from.position + (to.position - from.position) * mix,
            radius: from.radius + (to.radius - from.radius) * mix,
            arrival: from.arrival + (to.arrival - from.arrival) * mix)
        return (point, direction(index))
    }
}

struct Limb {
    var direction: Vector
    var length: Float
    var radius: (from: Float, to: Float)
    var wander: Float
    var steps: Int?
    var taper: Float = 1
    var flare: Float = 0
    var droop: Float = 0
    var arches = false
}

private func perpendicular(_ vector: Vector) -> Vector {
    normalize(cross(abs(vector.y) < 0.9 ? [0, 1, 0] : [1, 0, 0], vector))
}

private func rotate(_ vector: Vector, around axis: Vector, by angle: Float) -> Vector {
    simd_quatf(angle: angle, axis: axis).act(vector)
}

private func tilt(_ vector: Vector, by angle: Float, toward azimuth: Float) -> Vector {
    normalize(
        rotate(vector, around: rotate(perpendicular(vector), around: vector, by: azimuth), by: angle))
}

/// The cherry tree of https://github.com/polo871209/opengarden, grown from the same random numbers.
struct Tree {
    private(set) var leaves: [Leaf] = []
    private(set) var bark: [BarkVertex] = []
    private(set) var barkIndices: [UInt32] = []
    private(set) var crownLeaves = 0
    private(set) var crown = Vector()
    private(set) var height: Float = 0
    private(set) var width: Float = 0
    private var branches: [Branch] = []
    private var random: Random

    init(seed: UInt32) {
        random = Random(state: 0x9e37_79b1 &* seed)
        grow()
        finishLeaves()
        for branch in branches { addBark(branch) }
        addMoss(seed: seed)
    }

    private mutating func branch(from origin: Vector, arrival: Float, _ limb: Limb) -> Branch {
        let steps = limb.steps ?? max(3, Int((limb.length / 0.16).rounded()))
        var heading = normalize(limb.direction)
        var side = perpendicular(heading)
        var points = [
            Branch.Point(position: origin, radius: limb.radius.from * (1 + limb.flare), arrival: arrival)
        ]
        for step in 1...steps {
            let share = Float(step) / Float(steps)
            if limb.arches {
                heading += normalize([heading.x, 0, heading.z]) * 0.06
                heading.y += share > 0.55 ? -0.07 : 0.02
                heading = normalize(heading)
            }
            side = normalize(rotate(side, around: heading, by: 0.9 * random(-1, 1)))
            heading = normalize(heading + side * limb.wander * random(-0.6, 1))
            heading.y -= limb.droop * share
            heading = normalize(heading)
            let radius = limb.radius.from + (limb.radius.to - limb.radius.from) * pow(share, limb.taper)
            points.append(
                Branch.Point(
                    position: points[step - 1].position + heading * limb.length / Float(steps),
                    radius: radius * (1 + limb.flare * exp(-9 * share)),
                    arrival: arrival + limb.length * share))
        }
        let grown = Branch(points: points, length: limb.length)
        branches.append(grown)
        return grown
    }

    private mutating func sprout(_ parent: Branch, at share: Float, _ limb: Limb) -> Branch {
        let start = parent.station(share).point
        var limb = limb
        limb.radius.from = min(limb.radius.from, start.radius * 0.92)
        return branch(from: start.position, arrival: start.arrival + 0.05, limb)
    }

    private mutating func cluster(
        at point: Branch.Point, raised: Float = 0, radii: Vector, density: Float = 54
    ) {
        let area = (radii.x * radii.y + radii.y * radii.z + radii.x * radii.z) / 3
        for _ in 0..<Int((2.4 * density * max(0.5, area / 0.3)).rounded()) {
            var direction = Vector()
            for axis in 0..<3 {
                direction[axis] = random.next() + random.next() + random.next() + random.next() - 2
            }
            direction = normalize(direction)
            let depth = cbrt(random.next())
            let position = point.position + [0, raised, 0] + direction * radii * depth
            let size = random(0.65, 1.4) * 0.16
            let angle = random(0, 2 * .pi)
            let number = random.next()
            leaves.append(
                Leaf(
                    positionSize: SIMD4(position, size),
                    normalAngle: SIMD4(normalize(direction / radii), angle),
                    number: number, arrival: point.arrival + random(0, 0.35), exposure: depth, isMoss: 0))
        }
    }

    private mutating func grow() {
        let trunk = branch(
            from: .zero, arrival: 0,
            Limb(
                direction: [random(-0.06, 0.06), 1, random(-0.06, 0.06)], length: 1.45,
                radius: (0.17, 0.12), wander: 0.05, steps: 7, flare: 0.5))
        let limbs = random.next() < 0.5 ? 5 : 4
        let phase = random(0, 2 * .pi)
        for index in 0..<limbs {
            let azimuth = phase + Float(index) / Float(limbs) * 2 * .pi + random(-0.3, 0.3)
            let direction = tilt(trunk.station(1).direction, by: random(0.45, 0.9), toward: azimuth)
            let length = random(2, 2.6)
            let limb = sprout(
                trunk, at: random(0.88, 1),
                Limb(
                    direction: direction, length: length, radius: (0.11, 0.035), wander: 0.09,
                    taper: 0.8, arches: true))
            let sides = 3 + Int(random(0, 2))
            for sideIndex in 0..<sides {
                let share = min(0.98, 0.38 + Float(sideIndex) / Float(sides) * 0.6 + random(-0.05, 0.05))
                growSide(of: limb, at: share)
            }
            cluster(at: limb.station(1).point, radii: [1.045, 0.76, 1.045])
            cluster(at: limb.station(0.72).point, raised: 0.35, radii: [0.855, 0.665, 0.855], density: 40)
        }
    }

    private mutating func growSide(of limb: Branch, at share: Float) {
        let side = sprout(
            limb, at: share,
            Limb(
                direction: tilt(
                    limb.station(share).direction, by: random(0.45, 0.9), toward: random(0, 6.28)),
                length: limb.length * random(0.38, 0.55), radius: (0.05, 0.015), wander: 0.14,
                droop: 0.04))
        for _ in 0..<(2 + Int(random(0, 2))) {
            let twig = sprout(
                side, at: random(0.45, 0.95),
                Limb(
                    direction: tilt(side.direction(1), by: random(0.5, 1), toward: random(0, 6.28)),
                    length: limb.length * random(0.18, 0.28), radius: (0.025, 0.009), wander: 0.2,
                    steps: 3))
            let radius = random(0.55, 0.78)
            cluster(
                at: twig.station(1).point, raised: random(-0.1, 0.35),
                radii: Vector(1.05, 0.82, 1.05) * radius)
        }
        cluster(at: side.station(1).point, radii: Vector(1.1, 0.85, 1.1) * random(0.62, 0.85))
    }

    private mutating func finishLeaves() {
        let positions = leaves.map(\.position)
        crownLeaves = leaves.count
        let low = positions.reduce(positions[0], simd_min)
        let high = positions.reduce(positions[0], simd_max)
        crown = positions.reduce(.zero, +) / Float(positions.count)
        let lastArrival = leaves.map(\.arrival).max() ?? 1
        height = high.y
        width = max(high.x - low.x, high.z - low.z)
        for index in leaves.indices {
            let outward = normalize((positions[index] - crown) / (high - low))
            let normal = leaves[index].normalAngle
            leaves[index].normalAngle = SIMD4(
                normalize(Vector(normal.x, normal.y, normal.z) * 0.78 + outward * 0.22), normal.w)
            leaves[index].arrival /= lastArrival
        }
        for index in branches.indices {
            for point in branches[index].points.indices {
                branches[index].points[point].arrival /= lastArrival
            }
        }
    }

    private mutating func addBark(_ branch: Branch) {
        let sides = 14
        let base = UInt32(bark.count)
        var side = perpendicular(branch.direction(1))
        for (index, point) in branch.points.enumerated() {
            let direction = branch.direction(max(1, index))
            side = normalize(side - direction * dot(side, direction))
            for corner in 0...sides {
                let turn = Float(corner) / Float(sides)
                let normal = rotate(side, around: direction, by: turn * 2 * .pi)
                let along = Float(index) / Float(branch.points.count - 1) * branch.length
                bark.append(
                    BarkVertex(
                        positionArrival: SIMD4(point.position + normal * point.radius, point.arrival),
                        normal: SIMD4(normal, 0), center: SIMD4(point.position, 0),
                        uv: [turn, along, 0, 0]))
            }
        }
        let ring = UInt32(sides + 1)
        for row in 0..<UInt32(branch.points.count - 1) {
            for corner in 0..<UInt32(sides) {
                let first = base + row * ring + corner
                barkIndices += [first, first + ring, first + 1, first + 1, first + ring, first + ring + 1]
            }
        }
    }

    private mutating func addMoss(seed: UInt32) {
        random = Random(state: 7919 &* seed &+ 13)
        for _ in 0..<2400 {
            let angle = random(0, 2 * .pi)
            let radius = 1.764 * random.next().squareRoot()
            var spot = Vector(cos(angle) * radius, 0, sin(angle) * radius)
            spot.y = 0.32 * pow(1 - radius * radius / 3.24, 1.3) + 0.02
            leaves.append(
                Leaf(
                    positionSize: SIMD4(spot, random(0.7, 1.3) * 0.15),
                    normalAngle: SIMD4(normalize([spot.x / 1.385, 1, spot.z / 1.385]), random(0, 2 * .pi)),
                    number: random.next(), arrival: 0, exposure: random(0.6, 1), isMoss: 1))
        }
    }
}
