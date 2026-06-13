import SwiftUI
import simd

/// オーロラ・カーテン波形ビュー。Metal shader (Aurora.metal) を TimelineView で時間駆動する。
/// colors はパレットの 3 色（dark / mid / bright）。空ならデフォルトのオーロラ色。
struct WaveformView: View {
    var colors: [SIMD3<Float>] = []
    /// 揺れの強さ（再生中=1.0、停止中=0.4 など）
    var intensity: Double = 1.0
    /// 対数間隔バンドのスペクトル（左=低域→右=高域、各 0..1）
    var spectrum: [Float] = []

    private let start = Date()

    static let defaultColors: [SIMD3<Float>] = [
        SIMD3(0.15, 0.95, 0.75),  // teal
        SIMD3(0.30, 0.55, 1.00),  // blue
        SIMD3(0.75, 0.40, 1.00),  // violet
    ]

    /// 色の入れ替えを補間する時間（秒）。
    private static let colorFade: Double = 0.6

    // 色トランジション用の状態（lerp 元 / 先 / 開始時刻）
    @State private var fromPalette: [SIMD3<Float>] = WaveformView.defaultColors
    @State private var toPalette: [SIMD3<Float>] = WaveformView.defaultColors
    @State private var transStart: Date = .distantPast

    private static func resolve(_ cs: [SIMD3<Float>]) -> [SIMD3<Float>] {
        cs.count >= 3 ? cs : WaveformView.defaultColors
    }

    /// 指定時刻における補間済みパレット。
    private func palette(at now: Date) -> [SIMD3<Float>] {
        let e = now.timeIntervalSince(transStart)
        guard e < Self.colorFade else { return toPalette }
        let f = Float(max(0, e) / Self.colorFade)
        return zip(fromPalette, toPalette).map { a, b in a + (b - a) * f }
    }

    var body: some View {
        TimelineView(.animation) { timeline in
            let t = Float(timeline.date.timeIntervalSince(start))
            let pal = palette(at: timeline.date)
            GeometryReader { geo in
                Rectangle()
                    .colorEffect(
                        ShaderLibrary.auroraWave(
                            .float2(geo.size),
                            .float(t),
                            .float3(pal[0].x, pal[0].y, pal[0].z),
                            .float3(pal[1].x, pal[1].y, pal[1].z),
                            .float3(pal[2].x, pal[2].y, pal[2].z),
                            .float(Float(intensity)),
                            .floatArray(spectrum.isEmpty ? [0] : spectrum)
                        )
                    )
            }
        }
        .onAppear {
            toPalette = Self.resolve(colors)
            fromPalette = toPalette
        }
        .onChange(of: colors) { _, newColors in
            // 今表示している色を起点に、新しい色へ lerp 開始。
            fromPalette = palette(at: Date())
            toPalette = Self.resolve(newColors)
            transStart = Date()
        }
    }
}

#Preview("オーロラ波形") {
    VStack(spacing: 20) {
        // 音なし＝細い線
        WaveformView(intensity: 0.05)
            .frame(width: 340, height: 90)
        // 音あり＝縦に広がる
        WaveformView(intensity: 1.0)
            .frame(width: 340, height: 90)
        // 別カラー（暖色）で広がり
        WaveformView(colors: [
            SIMD3(0.9, 0.3, 0.4),
            SIMD3(1.0, 0.6, 0.2),
            SIMD3(1.0, 0.85, 0.4),
        ], intensity: 1.0)
        .frame(width: 340, height: 90)
    }
    .padding()
    .frame(width: 380, height: 360)
    .background(.black)
}
