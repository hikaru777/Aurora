#import "AudioTapBridge.h"
#import <CoreAudio/CoreAudio.h>
#import <CoreAudio/AudioHardwareTapping.h>
#import <CoreAudio/CATapDescription.h>
#import <stdatomic.h>

#define RING_SIZE 16384

static float gRing[RING_SIZE];
static atomic_uint gWrite = 0;
static atomic_uint gCallbackSeq = 0;    // IOProc 呼び出し総数（liveness）
static atomic_uint gNonSilentSeq = 0;   // 最後に非無音だった呼び出し番号

static AudioObjectID gTap = kAudioObjectUnknown;
static AudioObjectID gAggregate = kAudioObjectUnknown;
static AudioDeviceIOProcID gProc = NULL;
static int gChannels = 2;
static double gSampleRate = 48000;      // tap のサンプルレート（start で実値に更新）
static dispatch_queue_t gQueue = NULL;

// MARK: - Lifecycle

void audio_tap_stop(void) {
    if (gProc != NULL && gAggregate != kAudioObjectUnknown) {
        AudioDeviceStop(gAggregate, gProc);
        AudioDeviceDestroyIOProcID(gAggregate, gProc);
        gProc = NULL;
    }
    if (gAggregate != kAudioObjectUnknown) {
        AudioHardwareDestroyAggregateDevice(gAggregate);
        gAggregate = kAudioObjectUnknown;
    }
    if (gTap != kAudioObjectUnknown) {
        AudioHardwareDestroyProcessTap(gTap);
        gTap = kAudioObjectUnknown;
    }
    gQueue = NULL;
}

void audio_tap_start(void) {
    if (gTap != kAudioObjectUnknown) return;

    // 1. グローバルタップ + isPrivate + isExclusive（全システム音声を拾う）。
    CATapDescription *desc = [[CATapDescription alloc] initStereoGlobalTapButExcludeProcesses:@[]];
    desc.UUID = [NSUUID UUID];
    desc.muteBehavior = CATapUnmuted;
    desc.name = @"Aurora System Tap";
    desc.privateTap = YES;       // isPrivate
    desc.exclusive = YES;        // isExclusive（これが無いと無音になる環境がある）

    OSStatus err = AudioHardwareCreateProcessTap(desc, &gTap);
    if (err != noErr || gTap == kAudioObjectUnknown) {
        gTap = kAudioObjectUnknown;
        return;
    }

    NSString *tapUID = desc.UUID.UUIDString;

    // 2. aggregate はタップのみ。TapAutoStart は NO。
    NSString *aggUID = [[NSUUID UUID] UUIDString];
    NSDictionary *aggDesc = @{
        @(kAudioAggregateDeviceNameKey): @"Aurora System Audio Aggregate Device",
        @(kAudioAggregateDeviceUIDKey): aggUID,
        @(kAudioAggregateDeviceTapListKey): @[@{
            @(kAudioSubTapUIDKey): tapUID,
            @(kAudioSubTapDriftCompensationKey): @YES,
        }],
        @(kAudioAggregateDeviceTapAutoStartKey): @NO,
        @(kAudioAggregateDeviceIsPrivateKey): @YES,
    };
    err = AudioHardwareCreateAggregateDevice((__bridge CFDictionaryRef)aggDesc, &gAggregate);
    if (err != noErr || gAggregate == kAudioObjectUnknown) {
        audio_tap_stop();
        return;
    }

    // 3. タップのチャンネル数（フォーマットは決め打ちせず tap から読む）。
    AudioStreamBasicDescription fmt;
    memset(&fmt, 0, sizeof(fmt));
    UInt32 size = sizeof(fmt);
    AudioObjectPropertyAddress addr = {
        kAudioTapPropertyFormat,
        kAudioObjectPropertyScopeGlobal,
        kAudioObjectPropertyElementMain
    };
    if (AudioObjectGetPropertyData(gTap, &addr, 0, NULL, &size, &fmt) == noErr && fmt.mChannelsPerFrame > 0) {
        gChannels = (int)fmt.mChannelsPerFrame;
        if (fmt.mSampleRate > 0) gSampleRate = fmt.mSampleRate;
    }

    // 4. IOProc。キューは NULL（HAL 管理の RT スレッドで回す）。
    //    自前 serial queue を渡すと overload で無音バッファになる疑いがあった。
    gQueue = NULL;

    AudioDeviceIOBlock ioBlock = ^(const AudioTimeStamp *inNow,
                                   const AudioBufferList *inInputData,
                                   const AudioTimeStamp *inInputTime,
                                   AudioBufferList *outOutputData,
                                   const AudioTimeStamp *inOutputTime) {
        if (inInputData == NULL || inInputData->mNumberBuffers == 0) return;
        const AudioBuffer *b = &inInputData->mBuffers[0];
        const float *data = (const float *)b->mData;
        if (data == NULL) return;
        int ch = gChannels > 0 ? gChannels : 1;
        int frames = (int)(b->mDataByteSize / sizeof(float)) / ch;
        float peak = 0;
        for (int i = 0; i < frames; i++) {
            // (L+R)/2 のモノラル・ミックスダウン。センター定位のボーカルが安定して乗る。
            float s = (ch >= 2) ? 0.5f * (data[i * ch] + data[i * ch + 1]) : data[i * ch];
            float a = fabsf(s); if (a > peak) peak = a;
            unsigned idx = atomic_fetch_add_explicit(&gWrite, 1u, memory_order_relaxed) % RING_SIZE;
            gRing[idx] = s;
        }
        // liveness + 非無音の記録（ウォッチドッグ用）
        unsigned seq = atomic_fetch_add_explicit(&gCallbackSeq, 1u, memory_order_relaxed) + 1;
        if (peak > 1e-5f) atomic_store_explicit(&gNonSilentSeq, seq, memory_order_relaxed);
    };

    err = AudioDeviceCreateIOProcIDWithBlock(&gProc, gAggregate, NULL, ioBlock);
    if (err != noErr || gProc == NULL) {
        audio_tap_stop();
        return;
    }
    AudioDeviceStart(gAggregate, gProc);
}

// MARK: - Read

int audio_tap_read(float *out, int count) {
    if (out == NULL || count <= 0) return 0;
    unsigned w = atomic_load_explicit(&gWrite, memory_order_relaxed);
    for (int i = 0; i < count; i++) {
        long idx = (long)w - (long)count + (long)i;
        idx %= RING_SIZE;
        if (idx < 0) idx += RING_SIZE;
        out[i] = gRing[idx];
    }
    return count;
}

// MARK: - Watchdog

unsigned audio_tap_callback_seq(void) {
    return atomic_load_explicit(&gCallbackSeq, memory_order_relaxed);
}

unsigned audio_tap_nonsilent_seq(void) {
    return atomic_load_explicit(&gNonSilentSeq, memory_order_relaxed);
}

void audio_tap_rebuild(void) {
    audio_tap_stop();   // 全グローバルを unknown/NULL にリセット
    audio_tap_start();  // gTap==unknown なので再生成される（冪等）
}
