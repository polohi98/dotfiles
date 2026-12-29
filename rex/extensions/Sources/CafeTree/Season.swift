import simd

public enum Season: Int {
    case spring, summer, autumn, winter
}

enum LeafShape: Float {
    case blossom, dab, leaf
}

struct Look {
    var crown: InlineArray<4, SIMD4<Float>>
    var moss: InlineArray<4, SIMD4<Float>>
    var bark: SIMD4<Float>
    var barkShade: SIMD4<Float>
    var sun: SIMD4<Float>
    var crownShape: Float
    var crownDabShare: Float
    var mossShape: Float
    var mossDabShare: Float
    var snow: SIMD4<Float>
}

private func color(_ hex: UInt32) -> SIMD4<Float> {
    SIMD4(Float(hex >> 16 & 255), Float(hex >> 8 & 255), Float(hex & 255), 255) / 255
}

extension Look {
    private init(
        crown: [UInt32], shape: LeafShape, dabShare: Float, moss: [UInt32], bark: UInt32,
        barkShade: UInt32, sun: UInt32, mossShape: LeafShape = .dab, mossDabShare: Float = 1,
        snow: Float = 0
    ) {
        self.crown = InlineArray { color(crown[$0]) }
        self.moss = InlineArray { color(moss[$0]) }
        self.bark = color(bark)
        self.barkShade = color(barkShade)
        self.sun = color(sun)
        crownShape = shape.rawValue
        crownDabShare = dabShare
        self.mossShape = mossShape.rawValue
        self.mossDabShare = mossDabShare
        self.snow = SIMD4(repeating: snow)
    }

    init(_ season: Season) {
        switch season {
        case .spring:
            self.init(
                crown: [0xad78bc, 0xd986aa, 0xf0a0b0, 0xf9c3c6], shape: .blossom, dabShare: 0.35,
                moss: [0x6aa7a6, 0x8cc8ac, 0xa8d8b4, 0xc2e4cb], bark: 0xb8a8c4, barkShade: 0x7f86aa,
                sun: 0xfff6f2)
        case .summer:
            self.init(
                crown: [0x1f7a72, 0x2f9278, 0x56b383, 0xa6e0a8], shape: .leaf, dabShare: 0.4,
                moss: [0x3a9a9a, 0x59c3b4, 0x7fd3a8, 0xa5e0c2], bark: 0x7a6a64, barkShade: 0x4f5a6e,
                sun: 0xfffbe8)
        case .autumn:
            let crown: [UInt32] = [0xd2502a, 0xee7a2c, 0xf4a43c, 0xf6d466]
            self.init(
                crown: crown, shape: .leaf, dabShare: 0.4, moss: crown, bark: 0x885135,
                barkShade: 0x5a3a3c, sun: 0xfff4dc, mossShape: .leaf, mossDabShare: 0.45)
        case .winter:
            self.init(
                crown: [0x6f9cd0, 0xa8c6e4, 0xe4f0f6, 0xffffff], shape: .dab, dabShare: 1,
                moss: [0x9cbcd8, 0xe4eef4, 0xf4f8fb, 0xf7fafc], bark: 0x5d6f86, barkShade: 0x3a4c68,
                sun: 0xffffff, snow: 1)
        }
    }
}
