import Foundation
import Observation
import simd

/// システムオーディオ出力を Core Audio process tap (AudioTapBridge) でキャプチャし、
/// 対数間隔の多バンド スペクトル(各 0..1)に変換して公開する。
///
/// ★ サンプルの読み出しには kTCCServiceAudioCapture(システム音声録音)権限が要る。
///   マイク権限とは別物。未許可だと tap は無音(ゼロ)を流す。Info.plist の
///   NSAudioCaptureUsageDescription があれば tap 読み出し時に OS がプロンプトを出す。
///
/// IOProc は C 側(NULL queue = HAL の RT スレッド)で lock-free リングバッファに書く。
/// Swift 側は main の 60Hz タイマーで最新サンプルを読んで解析する。
@MainActor
@Observable
final class AudioCaptureService {

    /// 対数間隔のバンドごとの振幅(各 0..1)。左=低域 → 右=高域。スムージング済み。
    private(set) var spectrum: [Float] = .init(repeating: 0, count: AudioAnalyzer.binCount)

    /// tap が稼働中か。
    private(set) var isRunning = false

    private let analyzer = AudioAnalyzer()
    private var timer: DispatchSourceTimer?

    // ウォッチドッグ状態（macOS のタップが数分後に固まる既知バグの監視・自動復帰）
    private var lastCallbackSeq: UInt32 = 0
    private var frozenSince: Date?
    private var lastRebuildAt = Date.distantPast
    private var tickCounter = 0
    private let freezeThreshold: TimeInterval = 3.0    // コールバック停止をバグとみなす秒数
    private let rebuildCooldown: TimeInterval = 20.0   // 再生成のクールダウン

    /// 入力スペクトルをアタック速め・リリースやや速めで平滑化して脈動を強調する。
    private func apply(_ raw: [Float]) {
        guard raw.count == spectrum.count else { return }
        var next = spectrum
        for i in spectrum.indices {
            let p = spectrum[i], r = raw[i]
            next[i] = r > p ? (p * 0.25 + r * 0.75) : (p * 0.78 + r * 0.22)
        }
        spectrum = next
    }

    func start() async {
        guard !isRunning else { return }

        // システム音声録音(kTCCServiceAudioCapture)。明示拒否時のみ設定へ誘導。
        if case .denied = AudioCapturePermission.status() {
            AudioCapturePermission.openSettings()
        }

        isRunning = true
        audio_tap_start()

        let localAnalyzer = self.analyzer
        let t = DispatchSource.makeTimerSource(queue: .main)
        t.schedule(deadline: .now() + 0.1, repeating: 1.0 / 60.0)
        t.setEventHandler { [weak self] in
            guard let self else { return }
            var buf = [Float](repeating: 0, count: 2048)
            buf.withUnsafeMutableBufferPointer { ptr in
                _ = audio_tap_read(ptr.baseAddress, Int32(ptr.count))
            }
            let sp = localAnalyzer.spectrum(buf)
            self.apply(sp)
            self.tickCounter += 1
            if self.tickCounter % 30 == 0 { self.evaluateWatchdog() }   // 約0.5sごと
        }
        t.resume()
        timer = t
    }

    /// macOS でタップが数分後に全ゼロ化／IOProc が固まる既知バグの監視・自動復帰。
    /// コールバックが進んでいる間は正常（純粋な無音は触らない）。停止したときだけ作り直す。
    private func evaluateWatchdog() {
        if case .denied = AudioCapturePermission.status() { frozenSince = nil; return }

        let seq = audio_tap_callback_seq()
        let advancing = (seq != lastCallbackSeq)
        lastCallbackSeq = seq

        if advancing { frozenSince = nil; return }   // IOProc 生存 → 無音でも正常

        if frozenSince == nil { frozenSince = Date() }
        guard let since = frozenSince, Date().timeIntervalSince(since) >= freezeThreshold else { return }
        guard Date().timeIntervalSince(lastRebuildAt) >= rebuildCooldown else { return }

        audio_tap_rebuild()
        lastRebuildAt = Date()
        frozenSince = nil
        lastCallbackSeq = audio_tap_callback_seq()
    }

    func stop() {
        guard isRunning else { return }
        timer?.cancel()
        timer = nil
        audio_tap_stop()
        isRunning = false
        spectrum = .init(repeating: 0, count: AudioAnalyzer.binCount)
        lastCallbackSeq = 0
        frozenSince = nil
    }
}

// MARK: - 解析（Goertzel による対数間隔バンドのスペクトル。vDSP なし）

final class AudioAnalyzer: @unchecked Sendable {

    static let binCount = 28
    private static let sampleRate: Float = 48000

    /// 各バンドの中心周波数（55Hz〜14kHz の対数間隔）と知覚補正ゲイン。
    private let freqs: [Float]
    private let gains: [Float]

    init() {
        let lo: Float = 55, hi: Float = 14000
        let n = AudioAnalyzer.binCount
        var fs = [Float](repeating: 0, count: n)
        var gs = [Float](repeating: 0, count: n)
        for i in 0..<n {
            let t = Float(i) / Float(n - 1)
            fs[i] = lo * powf(hi / lo, t)
            // 高域ほど音圧が小さいので持ち上げる。全体を大きめに膨らませる。
            gs[i] = 30.0 + t * 72.0
        }
        freqs = fs
        gains = gs
    }

    /// PCM サンプル(モノ) → バンドごとの正規化マグニチュード(各 0..1)。
    func spectrum(_ samples: [Float]) -> [Float] {
        let n = samples.count
        var out = [Float](repeating: 0, count: AudioAnalyzer.binCount)
        guard n > 1 else { return out }
        let half = Float(n) * 0.5

        for i in 0..<AudioAnalyzer.binCount {
            let w = 2 * Float.pi * freqs[i] / AudioAnalyzer.sampleRate
            let coeff = 2 * cosf(w)
            var s1: Float = 0, s2: Float = 0
            for x in samples {
                let s0 = x + coeff * s1 - s2
                s2 = s1
                s1 = s0
            }
            let power = s1 * s1 + s2 * s2 - coeff * s1 * s2
            let mag = (power > 0 ? sqrtf(power) : 0) / half
            out[i] = simd_clamp(mag * gains[i], 0, 1)
        }
        return out
    }
}
