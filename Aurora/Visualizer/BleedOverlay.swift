import AppKit
import SwiftUI
import simd

// ============================================================================
// Bleed — 再生中、画面の縁がパレット色のオーロラでにじむアンビエント体験。
//
//   ・画面ごとにフルスクリーンの透過・クリックスルー窓を出す。
//   ・縁グローは Aurora.metal の `bleedEdge` シェーダで描く。
//   ・キャプチャ開始でノッチ(上端)から下へ広がり(reveal 0→1)、サビ(音エネルギー大)で
//     一気に bloom 膨張。停止で上端へ沈んで消える(reveal→0)。
// ============================================================================

/// どの辺からオーロラを出すか。
struct BleedEdges: Equatable {
    var top = true
    var bottom = true
    var left = true
    var right = true

    static let all = BleedEdges(top: true, bottom: true, left: true, right: true)
    static let bottomOnly = BleedEdges(top: false, bottom: true, left: false, right: false)
}

/// 各スクリーンを覆う透過・クリックスルーのオーバーレイ窓。
final class BleedOverlayWindow: NSPanel {
    init(screenFrame: NSRect) {
        super.init(
            contentRect: screenFrame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        isFloatingPanel = true
        level = .statusBar                 // 通常ウィンドウより上＝縁がアプリの上から光る
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
        ignoresMouseEvents = true          // 完全クリックスルー
        hidesOnDeactivate = false
        isMovableByWindowBackground = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        setFrame(screenFrame, display: false)
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// 音エネルギー＋reveal のフレーム駆動エンベロープ（サビでドンと膨らみスッと引く / 上端から広がる）。
private final class BleedEnvelope {
    var value: Double = 0     // エネルギー(bloom)
    var reveal: Double = 0    // 上端→下端の広がり
    var lastT: Double = 0
}

/// 画面の縁にオーロラを描く SwiftUI ビュー。ライブのスペクトルで駆動する。
struct BleedOverlayView: View {
    var audio: AudioCaptureService
    var colors: [SIMD3<Float>]
    var edges: BleedEdges

    @State private var env = BleedEnvelope()
    private let start = Date()

    private static let defaultColors: [SIMD3<Float>] = WaveformView.defaultColors

    private static func resolve(_ cs: [SIMD3<Float>]) -> [SIMD3<Float>] {
        cs.count >= 3 ? cs : defaultColors
    }

    /// spectrum の平均から 0..1 の生エネルギーを出す。停止中は 0。
    private static func rawEnergy(_ spectrum: [Float], playing: Bool) -> Double {
        guard playing, !spectrum.isEmpty else { return 0 }
        let avg = spectrum.reduce(0, +) / Float(spectrum.count)
        return Double(min(1, max(0, avg * 2.4)))
    }

    /// エネルギーと reveal を 1 フレーム進めて返す。
    /// energy: アタック0.08s / リリース0.55s。reveal: 立上り0.5s / 沈み1.0s。
    private func step(now: Double, target: Double, playing: Bool) -> (energy: Double, reveal: Double) {
        let dt = env.lastT == 0 ? 0 : min(0.1, now - env.lastT)
        env.lastT = now
        if dt > 0 {
            let eTau = target > env.value ? 0.08 : 0.55
            env.value += (target - env.value) * (1 - exp(-dt / eTau))
            let rTarget: Double = playing ? 1 : 0
            let rTau = rTarget > env.reveal ? 0.5 : 1.0
            env.reveal += (rTarget - env.reveal) * (1 - exp(-dt / rTau))
        }
        return (env.value, env.reveal)
    }

    var body: some View {
        let pal = Self.resolve(colors)

        return TimelineView(.animation) { timeline in
            let now = timeline.date.timeIntervalSinceReferenceDate
            let spectrum = audio.spectrum
            // 「鳴っている」= キャプチャ中かつスペクトルにエネルギーがある。
            let playing = audio.isRunning && spectrum.contains { $0 > 0.02 }
            let target = Self.rawEnergy(spectrum, playing: playing)
            let (energy, reveal) = step(now: now, target: target, playing: playing)
            let t = Float(now - start.timeIntervalSinceReferenceDate)

            GeometryReader { geo in
                Rectangle()
                    .colorEffect(
                        ShaderLibrary.bleedEdge(
                            .float2(geo.size),
                            .float(t),
                            .float3(pal[0].x, pal[0].y, pal[0].z),
                            .float3(pal[1].x, pal[1].y, pal[1].z),
                            .float3(pal[2].x, pal[2].y, pal[2].z),
                            .float(Float(energy)),
                            .float(Float(reveal)),
                            .float(edges.top ? 1 : 0),
                            .float(edges.bottom ? 1 : 0),
                            .float(edges.left ? 1 : 0),
                            .float(edges.right ? 1 : 0),
                            .floatArray(spectrum.isEmpty ? [0] : spectrum)
                        )
                    )
            }
            .ignoresSafeArea()
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }
}

/// 全スクリーンに Bleed オーバーレイ窓を出し入れするコントローラ。
@MainActor
final class BleedOverlayController {
    private var windows: [BleedOverlayWindow] = []

    var isVisible: Bool { !windows.isEmpty }

    /// 現在の全スクリーンにオーバーレイを表示する（既存は一旦消して作り直す）。
    func show(audio: AudioCaptureService, colors: [SIMD3<Float>], edges: BleedEdges) {
        hide()
        for screen in NSScreen.screens {
            let window = BleedOverlayWindow(screenFrame: screen.frame)
            let host = NSHostingView(
                rootView: BleedOverlayView(audio: audio, colors: colors, edges: edges)
            )
            host.frame = NSRect(origin: .zero, size: screen.frame.size)
            host.autoresizingMask = [.width, .height]
            window.contentView = host
            window.orderFrontRegardless()
            windows.append(window)
        }
    }

    func hide() {
        for window in windows { window.orderOut(nil) }
        windows.removeAll()
    }
}
