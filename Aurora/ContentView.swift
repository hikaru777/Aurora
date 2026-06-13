import SwiftUI
import simd

struct ContentView: View {
    @State private var audio = AudioCaptureService()
    @State private var bleed = BleedOverlayController()

    @State private var paletteIndex = 0
    @State private var intensity: Double = 1.0
    @State private var bleedOn = false
    @State private var permission: AudioCapturePermission.Status = .undetermined

    private var palette: [SIMD3<Float>] { Palettes.all[paletteIndex].colors }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            VStack(spacing: 22) {
                WaveformView(
                    colors: palette,
                    intensity: audio.isRunning ? intensity : 0.18,
                    spectrum: audio.spectrum
                )
                .frame(maxWidth: .infinity)
                .frame(height: 240)
                .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .stroke(.white.opacity(0.06), lineWidth: 1)
                )

                controls
            }
            .padding(28)
        }
        .frame(minWidth: 620, minHeight: 460)
        .task { permission = AudioCapturePermission.status() }
    }

    // MARK: - Controls

    private var controls: some View {
        VStack(spacing: 18) {
            HStack(spacing: 14) {
                captureButton
                if permission == .denied {
                    Button("システム録音を許可") { AudioCapturePermission.openSettings() }
                        .buttonStyle(.bordered)
                }
                Spacer()
            }

            palettePicker

            HStack(spacing: 12) {
                Image(systemName: "wind")
                    .foregroundStyle(.white.opacity(0.5))
                Slider(value: $intensity, in: 0.2...1.5)
                Text("揺らぎ")
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.5))
            }

            Toggle(isOn: $bleedOn) {
                Text("画面のふちにオーロラを滲ませる")
                    .foregroundStyle(.white.opacity(0.85))
            }
            .toggleStyle(.switch)
            .onChange(of: bleedOn) { _, on in syncBleed(on) }
            .onChange(of: paletteIndex) { _, _ in if bleedOn { syncBleed(true) } }

            hint
        }
    }

    private var captureButton: some View {
        Button {
            Task {
                if audio.isRunning {
                    audio.stop()
                } else {
                    await audio.start()
                    permission = AudioCapturePermission.status()
                }
            }
        } label: {
            Label(
                audio.isRunning ? "停止" : "システム音声をキャプチャ",
                systemImage: audio.isRunning ? "stop.fill" : "waveform"
            )
            .frame(minWidth: 200)
            .padding(.vertical, 4)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .tint(audio.isRunning ? .red : .accentColor)
    }

    private var palettePicker: some View {
        HStack(spacing: 10) {
            ForEach(Array(Palettes.all.enumerated()), id: \.element.id) { index, p in
                Button {
                    withAnimation(.easeInOut(duration: 0.25)) { paletteIndex = index }
                } label: {
                    swatch(p.colors, selected: index == paletteIndex)
                }
                .buttonStyle(.plain)
                .help(p.name)
            }
            Spacer()
        }
    }

    private func swatch(_ colors: [SIMD3<Float>], selected: Bool) -> some View {
        let stops = colors.map { Color(red: Double($0.x), green: Double($0.y), blue: Double($0.z)) }
        return RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(LinearGradient(colors: stops, startPoint: .leading, endPoint: .trailing))
            .frame(width: 54, height: 26)
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(.white.opacity(selected ? 0.9 : 0.12), lineWidth: selected ? 2 : 1)
            )
            .scaleEffect(selected ? 1.06 : 1.0)
    }

    private var hint: some View {
        Text(hintText)
            .font(.system(size: 11))
            .foregroundStyle(.white.opacity(0.4))
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var hintText: String {
        switch permission {
        case .denied:
            return "システム録音が拒否されています。設定 → プライバシーとセキュリティ → システムオーディオ録音 で許可してください。"
        case .undetermined:
            return "キャプチャを押すと、システム音声の録音許可を求められます。何か音楽を鳴らしてみて。"
        case .authorized:
            return audio.isRunning
                ? "音を鳴らすと、その周波数がそのまま光の高さになる。ガンガン上げてみて。"
                : "準備OK。キャプチャを押して、音楽を流そう。"
        }
    }

    // MARK: - Bleed

    private func syncBleed(_ on: Bool) {
        if on {
            bleed.show(audio: audio, colors: palette, edges: .all)
        } else {
            bleed.hide()
        }
    }
}

#Preview {
    ContentView()
}
