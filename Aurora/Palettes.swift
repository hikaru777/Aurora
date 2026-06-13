import Foundation
import simd

/// オーロラの 3 色パレット（dark / mid / bright）。
struct Palette: Identifiable, Equatable {
    let id = UUID()
    let name: String
    let colors: [SIMD3<Float>]
}

enum Palettes {
    static let all: [Palette] = [
        Palette(name: "オーロラ", colors: [
            SIMD3(0.15, 0.95, 0.75),   // teal
            SIMD3(0.30, 0.55, 1.00),   // blue
            SIMD3(0.75, 0.40, 1.00),   // violet
        ]),
        Palette(name: "夕暮れ", colors: [
            SIMD3(0.90, 0.30, 0.40),   // coral
            SIMD3(1.00, 0.60, 0.20),   // amber
            SIMD3(1.00, 0.85, 0.40),   // gold
        ]),
        Palette(name: "深海", colors: [
            SIMD3(0.10, 0.30, 0.55),   // deep blue
            SIMD3(0.10, 0.70, 0.80),   // cyan
            SIMD3(0.55, 0.90, 0.95),   // ice
        ]),
        Palette(name: "ネオン", colors: [
            SIMD3(0.95, 0.20, 0.65),   // magenta
            SIMD3(0.55, 0.25, 1.00),   // purple
            SIMD3(0.20, 0.90, 1.00),   // electric cyan
        ]),
        Palette(name: "白金", colors: [
            SIMD3(0.16, 0.28, 0.82),   // 藍
            SIMD3(1.00, 0.46, 0.40),   // 珊瑚
            SIMD3(0.86, 0.86, 0.98),   // 白金
        ]),
    ]
}
