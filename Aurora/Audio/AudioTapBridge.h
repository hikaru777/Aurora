#import <Foundation/Foundation.h>

/// システムオーディオのプロセスタップを C/Objective-C で扱うブリッジ。
/// IOProc（RT スレッド）は純 C で完結し、Swift を一切呼ばない（lock-free リングバッファ）。
/// Swift 側はタイマーから audio_tap_read で最新サンプルを読むだけ。

/// タップを開始する（既に開始済みなら何もしない）。
void audio_tap_start(void);

/// タップを停止して破棄する。
void audio_tap_stop(void);

/// 最新 count サンプル（モノラル float）を out にコピーする。コピーした数を返す。
int audio_tap_read(float *out, int count);

/// IOProc 呼び出し総数（liveness 監視用）。コールバックが止まると進まなくなる。
unsigned audio_tap_callback_seq(void);

/// 最後に非無音（peak > 閾値）だった IOProc 呼び出し番号。
unsigned audio_tap_nonsilent_seq(void);

/// tap + aggregate を破棄して再生成する（macOS 26 無音化からの復帰用）。
void audio_tap_rebuild(void);
