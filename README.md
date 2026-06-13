# Aurora

**システム音声に反応する、macOS のオーロラ・ビジュアライザー。**

何か音楽を鳴らすと、その曲の周波数がそのまま光の高さになる。低域が左、高域が右。
ガンガン音量を上げて、口ずさみながら眺めるためのもの。

<!-- ![screenshot](docs/screenshot.png) -->

---

## できること

- **音を見る** — システム全体の音声（Apple Music / Spotify / ブラウザ / 何でも）を Core Audio の
  process tap でキャプチャし、Goertzel で対数間隔 28 バンドのスペクトルに変換。Metal シェーダで
  オーロラ・カーテンとして描く。一律の音量加算ではなく、**周波数ごとに帯の高さが変わる**ので、
  横方向で形が動く。
- **画面のふちに滲ませる** — トグルひとつで、全スクリーンの縁からオーロラがにじむアンビエント
  モードに。再生で上端から広がり、音のエネルギーが大きいところで一気に膨らむ。クリックスルーなので
  作業の邪魔をしない。
- **パレット** — オーロラ / 夕暮れ / 深海 / ネオン / 白金。色は滑らかに補間して切り替わる。

## アーキテクチャ

「音 → 光」を 3 段で繋いでいる。

```
AudioTapBridge.m   システム音声の process tap（IOProc は純 C・lock-free リングバッファ）
      │   audio_tap_read()
      ▼
AudioCaptureService / AudioAnalyzer   60Hz で読み出し、Goertzel で 28 バンドの 0..1 スペクトルに
      │   spectrum: [Float]
      ▼
Aurora.metal（auroraWave / bleedEdge）   stitchable シェーダで描画。SwiftUI の .colorEffect で駆動
```

ポイント:

- **IOProc は Swift を一切呼ばない**。HAL の RT スレッド上で動く C のコールバックが、lock-free な
  リングバッファに書くだけ。解析は main の 60Hz タイマーから別途読み出す。
- **vDSP を使わない Goertzel**。必要な 28 バンドの中心周波数だけを直接拾うので、FFT 全体を回すより軽い。
- **自己修復ウォッチドッグ**。macOS でタップの IOProc が数分後に固まる既知の挙動を検知して、
  tap を冪等に作り直す（`AudioCaptureService.evaluateWatchdog`）。

## ビルドと実行

必要なもの: macOS 14+ / Xcode 16+。

```bash
git clone <this repo>
cd Aurora
open Aurora.xcodeproj   # そのまま Run
```

`Aurora.xcodeproj` はコミット済みなので、clone してすぐ開ける。
プロジェクト定義の source of truth は `project.yml`。変更したら再生成する:

```bash
brew install xcodegen   # 未導入なら
xcodegen generate
```

## 権限について

システム音声の読み出しには **システムオーディオ録音（`kTCCServiceAudioCapture`）** の許可が要る。
マイク権限とは別物。「システム音声をキャプチャ」を押すと OS がプロンプトを出す。一度拒否した場合は

> 設定 → プライバシーとセキュリティ → システムオーディオ録音

で Aurora にチェックを入れて、アプリを再起動してほしい。許可していないと tap はエラーを返さず
無音（ゼロ）を流すので、光が動かない。

## 構成

```
Aurora/
├── Audio/
│   ├── AudioTapBridge.{h,m}        process tap（純 C IOProc + リングバッファ）
│   ├── AudioCaptureService.swift   60Hz 読み出し + Goertzel 解析 + ウォッチドッグ
│   └── AudioCapturePermission.swift  kTCCServiceAudioCapture の TCC 権限
├── Visualizer/
│   ├── Aurora.metal               auroraWave / bleedEdge シェーダ
│   ├── WaveformView.swift         オーロラ・カーテン波形ビュー
│   └── BleedOverlay.swift         画面のふち滲ませオーバーレイ
├── Palettes.swift
├── ContentView.swift
├── AuroraApp.swift
└── Aurora-Bridging-Header.h
```

## ライセンス

MIT. `LICENSE` を参照。
