import Foundation
import AppKit

/// システム音声録音(kTCCServiceAudioCapture)の TCC 権限。
/// マイク(kTCCServiceMicrophone)とは別サービス。未許可だと process tap は
/// エラーを返さず無音(ゼロバッファ)を流すため、tap 開始前に必ず通す。
/// （TCC.framework の private SPI を使う）
enum AudioCapturePermission {

    enum Status {
        case authorized
        case denied
        case undetermined
    }

    nonisolated(unsafe) private static let service = "kTCCServiceAudioCapture" as CFString

    nonisolated(unsafe) private static let tccHandle: UnsafeMutableRawPointer? = dlopen(
        "/System/Library/PrivateFrameworks/TCC.framework/Versions/A/TCC", RTLD_NOW)

    private typealias PreflightFn = @convention(c) (CFString, CFDictionary?) -> Int
    private typealias RequestFn = @convention(c) (CFString, CFDictionary?, @escaping @Sendable (Bool) -> Void) -> Void

    /// 現在の許可状態。
    static func status() -> Status {
        guard let h = tccHandle, let sym = dlsym(h, "TCCAccessPreflight") else {
            return .undetermined
        }
        let preflight = unsafeBitCast(sym, to: PreflightFn.self)
        switch preflight(service, nil) {
        case 0:  return .authorized
        case 1:  return .denied
        default: return .undetermined
        }
    }

    /// 権限をリクエスト（未確定時にダイアログを出す）。completion は main で呼ぶ。
    static func request(_ completion: @escaping @Sendable (Bool) -> Void) {
        guard let h = tccHandle, let sym = dlsym(h, "TCCAccessRequest") else {
            completion(false)
            return
        }
        let req = unsafeBitCast(sym, to: RequestFn.self)
        req(service, nil) { granted in
            DispatchQueue.main.async { completion(granted) }
        }
    }

    /// 拒否済みのときに設定画面を開く。
    static func openSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture") {
            NSWorkspace.shared.open(url)
        }
    }
}
