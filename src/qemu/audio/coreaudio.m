/*
 * QEMU OS X CoreAudio audio driver
 *
 * Copyright (c) 2005 Mike Kronenberg
 *
 * Permission is hereby granted, free of charge, to any person obtaining a copy
 * of this software and associated documentation files (the "Software"), to deal
 * in the Software without restriction, including without limitation the rights
 * to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
 * copies of the Software, and to permit persons to whom the Software is
 * furnished to do so, subject to the following conditions:
 *
 * The above copyright notice and this permission notice shall be included in
 * all copies or substantial portions of the Software.
 *
 * THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
 * IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
 * FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL
 * THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
 * LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
 * OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
 * THE SOFTWARE.
 */

#include "qemu/osdep.h"
#include <CoreAudio/CoreAudio.h>
#include <AudioToolbox/AudioConverter.h>
#include <math.h>
#include <pthread.h>            /* pthread_X */

#include "qemu/main-loop.h"
#include "qemu/module.h"
#include "qemu/error-report.h"
#include "qemu/audio.h"
#include "qom/object.h"
#include "audio_int.h"

/*
 * Threshold (~-76.5 dBFS, ~5 LSB at 16-bit PCM) clears Windows Audio Engine
 * (WASAPI/AudioDG) 16-bit +/-1..2 LSB TPDF dither (~3.05e-5..6.1e-5) while
 * waking instantaneously on any real audio signal.
 */
#define COREAUDIO_SILENCE_EPSILON       1.5e-4f
#define COREAUDIO_SILENCE_SUSPEND_MS    10000u  /* AirPods need a second to start again */

/*
 * The sound of the guest comes in small pieces, now and then a little late. Playback begins only when STORE_MS are there, also after a
 * silence and after the store ran empty; without it every late piece is a gap. More than STORE_MAX_MS makes the sound lag behind the
 * picture. That is so after the start of AirPods, which takes a second, and when the clock of the device is slower than the guest's. Then
 * pieces of silence are left out, and of other sound every eighth is blended into the one before.
 */
#define COREAUDIO_STORE_MS              100u    /* 50 more each time it was not enough, up to STORE_TOP_MS */
#define COREAUDIO_STORE_TOP_MS          200u
#define COREAUDIO_STORE_MAX_MS          250u
#define COREAUDIO_BLEND_EVERY           8

#define TYPE_AUDIO_COREAUDIO "audio-coreaudio"
OBJECT_DECLARE_SIMPLE_TYPE(AudioCoreaudio, AUDIO_COREAUDIO)

struct AudioCoreaudio {
    AudioMixengBackend parent_obj;
};

typedef struct coreaudioVoiceOut {
    HWVoiceOut hw;
    pthread_mutex_t buf_mutex;
    AudioDeviceID device_id;
    int frame_size_setting;
    uint32_t buffer_count;
    UInt32 device_frame_size;
    AudioDeviceIOProcID ioprocid;
    bool enabled;
    QEMUBH *suspend_bh;
    uint64_t silent_frames;
    bool suspend_requested;
    bool coreaudio_suspended;
    bool filling;           /* silent until the store is full enough */
    bool draining;          /* the guest has stopped: play the rest, and after a while stop the device */
    unsigned pieces;        /* since the last one that was blended */
    unsigned store_ms;
    RateCtl suspend_rate;
    Float64 device_rate;
    AudioConverterRef converter; /* NULL: the device plays at the rate of the voice */
    QEMUBH *rate_bh;
} CoreaudioVoiceOut;

static void update_out_device_playback_state(CoreaudioVoiceOut *core);

static bool coreaudio_silence_suspend_enabled(void)
{
    static int cached = -1;

    if (unlikely(cached < 0)) {
        const char *env = getenv("QEMU_AUDIO_SILENCE_SUSPEND");
        if (env == NULL) {
            env = getenv("QEMU_COREAUDIO_SILENCE_SUSPEND");
        }
        cached = (env == NULL || strcmp(env, "0") != 0) ? 1 : 0;
    }
    return cached != 0;
}

static bool coreaudio_pcm_f32_is_audible(const void *buf, size_t bytes)
{
    const float *samples = (const float *)buf;
    size_t count = bytes / sizeof(float);

    for (size_t i = 0; i < count; i++) {
        if (fabsf(samples[i]) > COREAUDIO_SILENCE_EPSILON) {
            return true;
        }
    }
    return false;
}

static UInt32 coreaudio_round_frames(CoreaudioVoiceOut *core);

static size_t coreaudio_ms_to_bytes(CoreaudioVoiceOut *core, unsigned ms)
{
    return (size_t)core->hw.info.freq * ms / 1000 * core->hw.info.bytes_per_frame;
}

/* two rounds of the device at least, for one with large rounds, and never more than the buffer can hold */
static size_t coreaudio_store_bytes(CoreaudioVoiceOut *core)
{
    size_t round = (size_t)coreaudio_round_frames(core) * core->hw.info.bytes_per_frame;

    return MIN(MAX(coreaudio_ms_to_bytes(core, core->store_ms), 2 * round), core->hw.size_emul / 4 * 3);
}

static const AudioObjectPropertyAddress voice_out_addr = {
    kAudioHardwarePropertyDefaultOutputDevice,
    kAudioObjectPropertyScopeGlobal,
    kAudioObjectPropertyElementMain
};

static const AudioObjectPropertyAddress device_rate_addr = {
    kAudioDevicePropertyNominalSampleRate,
    kAudioObjectPropertyScopeGlobal,
    kAudioObjectPropertyElementMain
};

static OSStatus coreaudio_get_voice_out(AudioDeviceID *id)
{
    UInt32 size = sizeof(*id);

    return AudioObjectGetPropertyData(kAudioObjectSystemObject,
                                      &voice_out_addr,
                                      0,
                                      NULL,
                                      &size,
                                      id);
}

static OSStatus coreaudio_get_out_framesizerange(AudioDeviceID id,
                                                 AudioValueRange *framerange)
{
    UInt32 size = sizeof(*framerange);
    AudioObjectPropertyAddress addr = {
        kAudioDevicePropertyBufferFrameSizeRange,
        kAudioDevicePropertyScopeOutput,
        kAudioObjectPropertyElementMain
    };

    return AudioObjectGetPropertyData(id,
                                      &addr,
                                      0,
                                      NULL,
                                      &size,
                                      framerange);
}

static OSStatus coreaudio_get_out_framesize(AudioDeviceID id, UInt32 *framesize)
{
    UInt32 size = sizeof(*framesize);
    AudioObjectPropertyAddress addr = {
        kAudioDevicePropertyBufferFrameSize,
        kAudioDevicePropertyScopeOutput,
        kAudioObjectPropertyElementMain
    };

    return AudioObjectGetPropertyData(id,
                                      &addr,
                                      0,
                                      NULL,
                                      &size,
                                      framesize);
}

static OSStatus coreaudio_set_out_framesize(AudioDeviceID id, UInt32 *framesize)
{
    UInt32 size = sizeof(*framesize);
    AudioObjectPropertyAddress addr = {
        kAudioDevicePropertyBufferFrameSize,
        kAudioDevicePropertyScopeOutput,
        kAudioObjectPropertyElementMain
    };

    return AudioObjectSetPropertyData(id,
                                      &addr,
                                      0,
                                      NULL,
                                      size,
                                      framesize);
}

static OSStatus coreaudio_set_out_streamformat(AudioDeviceID id,
                                               AudioStreamBasicDescription *d)
{
    UInt32 size = sizeof(*d);
    AudioObjectPropertyAddress addr = {
        kAudioDevicePropertyStreamFormat,
        kAudioDevicePropertyScopeOutput,
        kAudioObjectPropertyElementMain
    };

    return AudioObjectSetPropertyData(id,
                                      &addr,
                                      0,
                                      NULL,
                                      size,
                                      d);
}

static OSStatus coreaudio_get_device_rate(AudioDeviceID id, Float64 *rate)
{
    UInt32 size = sizeof(*rate);

    return AudioObjectGetPropertyData(id, &device_rate_addr, 0, NULL, &size, rate);
}

static OSStatus coreaudio_get_out_isrunning(AudioDeviceID id, UInt32 *result)
{
    UInt32 size = sizeof(*result);
    AudioObjectPropertyAddress addr = {
        kAudioDevicePropertyDeviceIsRunning,
        kAudioDevicePropertyScopeOutput,
        kAudioObjectPropertyElementMain
    };

    return AudioObjectGetPropertyData(id,
                                      &addr,
                                      0,
                                      NULL,
                                      &size,
                                      result);
}

static void coreaudio_logstatus(OSStatus status)
{
    const char *str = "BUG";

    switch (status) {
    case kAudioHardwareNoError:
        str = "kAudioHardwareNoError";
        break;

    case kAudioHardwareNotRunningError:
        str = "kAudioHardwareNotRunningError";
        break;

    case kAudioHardwareUnspecifiedError:
        str = "kAudioHardwareUnspecifiedError";
        break;

    case kAudioHardwareUnknownPropertyError:
        str = "kAudioHardwareUnknownPropertyError";
        break;

    case kAudioHardwareBadPropertySizeError:
        str = "kAudioHardwareBadPropertySizeError";
        break;

    case kAudioHardwareIllegalOperationError:
        str = "kAudioHardwareIllegalOperationError";
        break;

    case kAudioHardwareBadDeviceError:
        str = "kAudioHardwareBadDeviceError";
        break;

    case kAudioHardwareBadStreamError:
        str = "kAudioHardwareBadStreamError";
        break;

    case kAudioHardwareUnsupportedOperationError:
        str = "kAudioHardwareUnsupportedOperationError";
        break;

    case kAudioDeviceUnsupportedFormatError:
        str = "kAudioDeviceUnsupportedFormatError";
        break;

    case kAudioDevicePermissionsError:
        str = "kAudioDevicePermissionsError";
        break;

    default:
        error_printf(" Reason: status code %" PRId32, (int32_t)status);
        return;
    }

    error_printf(" Reason: %s", str);
}

static void G_GNUC_PRINTF(2, 3) coreaudio_logerr(OSStatus status,
                                                const char *fmt, ...)
{
    va_list ap;

    error_printf("coreaudio: ");
    va_start(ap, fmt);
    error_vprintf(fmt, ap);
    va_end(ap);
    coreaudio_logstatus(status);
    error_printf("\n");
}

static void G_GNUC_PRINTF(3, 4) coreaudio_logerr2(OSStatus status,
                                                  const char *typ,
                                                  const char *fmt, ...)
{
    va_list ap;

    error_printf("coreaudio: Could not initialize %s: ", typ);
    va_start(ap, fmt);
    error_vprintf(fmt, ap);
    va_end(ap);
    coreaudio_logstatus(status);
    error_printf("\n");
}

#define coreaudio_playback_logerr(status, ...) \
    coreaudio_logerr2(status, "playback", __VA_ARGS__)

static int coreaudio_voice_out_buf_lock(CoreaudioVoiceOut *core,
                                        const char *fn_name)
{
    int err;

    err = pthread_mutex_lock(&core->buf_mutex);
    if (err) {
        error_report("coreaudio: Could not lock voice for %s: %s",
                     fn_name, strerror(err));
        return -1;
    }
    return 0;
}

static int coreaudio_voice_out_buf_unlock(CoreaudioVoiceOut *core,
                                          const char *fn_name)
{
    int err;

    err = pthread_mutex_unlock(&core->buf_mutex);
    if (err) {
        error_report("coreaudio: Could not unlock voice for %s: %s",
                     fn_name, strerror(err));
        return -1;
    }
    return 0;
}

static size_t coreaudio_buffer_get_free(HWVoiceOut *hw)
{
    CoreaudioVoiceOut *core = (CoreaudioVoiceOut *)hw;
    size_t ret;

    if (coreaudio_voice_out_buf_lock(core, "coreaudio_buffer_get_free")) {
        return 0;
    }

    /*
     * While CoreAudio is silence-suspended, out_device_ioproc is stopped; pace
     * virtual consumption of queued silent bytes at the hardware sample rate so
     * HDA never overruns and future audible PCM continues flowing into
     * coreaudio_put_buffer_out() to wake playback instantaneously.
     */
    if (core->coreaudio_suspended && hw->pending_emul > 0) {
        size_t drain = audio_rate_get_bytes(&core->suspend_rate, &hw->info,
                                            hw->pending_emul);
        hw->pending_emul -= drain;
    }

    ret = audio_generic_buffer_get_free(hw);

    coreaudio_voice_out_buf_unlock(core, "coreaudio_buffer_get_free");
    return ret;
}

static void *coreaudio_get_buffer_out(HWVoiceOut *hw, size_t *size)
{
    CoreaudioVoiceOut *core = (CoreaudioVoiceOut *)hw;
    void *ret;

    if (coreaudio_voice_out_buf_lock(core, "coreaudio_get_buffer_out")) {
        return 0;
    }

    ret = audio_generic_get_buffer_out(hw, size);

    coreaudio_voice_out_buf_unlock(core, "coreaudio_get_buffer_out");
    return ret;
}

/* True: too much in store, and this piece needs no place of its own. */
static bool coreaudio_shorten(CoreaudioVoiceOut *core, const float *piece, size_t size)
{
    HWVoiceOut *hw = &core->hw;
    size_t count = size / sizeof(float), all = hw->size_emul / sizeof(float), at;

    if (hw->pending_emul < size || hw->pending_emul <= MIN(coreaudio_ms_to_bytes(core, COREAUDIO_STORE_MAX_MS), hw->size_emul / 4 * 3)) {
        return false;
    }
    if (!coreaudio_pcm_f32_is_audible(piece, size)) {
        return true;
    }
    if (++core->pieces < COREAUDIO_BLEND_EVERY) {
        return false;
    }
    core->pieces = 0;
    at = audio_ring_posb(hw->pos_emul, size, hw->size_emul) / sizeof(float);
    for (size_t i = 0; i < count; i++) {
        float *old = (float *)hw->buf_emul + (at + i) % all;
        float part = (float)(i / hw->info.nchannels) / (count / hw->info.nchannels);

        *old += (piece[i] - *old) * part;
    }
    return true;
}

static size_t coreaudio_put_buffer_out(HWVoiceOut *hw, void *buf, size_t size)
{
    CoreaudioVoiceOut *core = (CoreaudioVoiceOut *)hw;
    size_t ret;
    bool need_resume = false;

    if (coreaudio_voice_out_buf_lock(core, "coreaudio_put_buffer_out")) {
        return 0;
    }

    if (!core->coreaudio_suspended && size && coreaudio_shorten(core, buf, size)) {
        coreaudio_voice_out_buf_unlock(core, "coreaudio_put_buffer_out");
        return size;
    }

    ret = audio_generic_put_buffer_out(hw, buf, size);

    if ((core->coreaudio_suspended || core->suspend_requested) &&
        ret > 0 && coreaudio_pcm_f32_is_audible(buf, ret)) {
        core->silent_frames = 0;
        core->suspend_requested = false;
        if (core->coreaudio_suspended) {
            core->coreaudio_suspended = false;
            /* Drop any buffered leading silence so audible playback starts with zero delay. */
            hw->pending_emul = ret;
            core->filling = true;
            need_resume = true;
        }
    }

    coreaudio_voice_out_buf_unlock(core, "coreaudio_put_buffer_out");

    /* Never invoke CoreAudio HAL APIs while holding buf_mutex (HALB_Mutex lock order). */
    if (need_resume && core->enabled && core->device_id != kAudioDeviceUnknown) {
        update_out_device_playback_state(core);
    }

    return ret;
}

static size_t coreaudio_write(HWVoiceOut *hw, void *buf, size_t size)
{
    /*
     * audio_generic_write() routes through buffer_get_free / get_buffer_out /
     * put_buffer_out, each of which manages buf_mutex and wakes suspended
     * playback on audible PCM.
     */
    return audio_generic_write(hw, buf, size);
}

/*
 * Main-loop BH scheduled by out_device_ioproc after 500 ms of pure silence /
 * underrun. Calling AudioDeviceStop() here (never inside out_device_ioproc and
 * never while holding buf_mutex) avoids HALB_Mutex deadlock and lets coreaudiod
 * and the Apple Silicon audio DSP/amp rails power down completely.
 */
static void coreaudio_suspend_bh_cb(void *opaque)
{
    CoreaudioVoiceOut *core = opaque;
    bool should_suspend, drained;

    if (coreaudio_voice_out_buf_lock(core, "coreaudio_suspend_bh_cb")) {
        return;
    }

    drained = core->draining && core->suspend_requested;
    if (drained) {
        core->draining = false;
        core->enabled = false;
        core->suspend_requested = false;
        core->hw.pending_emul = 0;
    }

    should_suspend = core->suspend_requested && core->enabled &&
                     !core->coreaudio_suspended &&
                     core->device_id != kAudioDeviceUnknown &&
                     core->ioprocid != NULL;
    if (should_suspend) {
        core->suspend_requested = false;
        core->coreaudio_suspended = true;
    }

    coreaudio_voice_out_buf_unlock(core, "coreaudio_suspend_bh_cb");

    if (drained && core->device_id != kAudioDeviceUnknown) {
        update_out_device_playback_state(core);
        return;
    }

    if (!should_suspend) {
        return;
    }

    update_out_device_playback_state(core);

    if (!coreaudio_voice_out_buf_lock(core, "coreaudio_suspend_bh_cb(post)")) {
        if (core->coreaudio_suspended) {
            core->hw.pending_emul = 0;
            core->hw.pos_emul = 0;
            audio_rate_start(&core->suspend_rate);
        }
        coreaudio_voice_out_buf_unlock(core, "coreaudio_suspend_bh_cb(post)");
    }
}

/* The converter asks for sound at the rate of the voice; called from out_device_ioproc() with buf_mutex held. */
static OSStatus coreaudio_converter_input(AudioConverterRef converter, UInt32 *packets, AudioBufferList *list,
                                          AudioStreamPacketDescription **descriptions, void *opaque)
{
    HWVoiceOut *hw = opaque;
    size_t start = audio_ring_posb(hw->pos_emul, hw->pending_emul, hw->size_emul);
    size_t bytes = MIN(MIN(hw->pending_emul, hw->size_emul - start), (size_t)*packets * hw->info.bytes_per_frame);

    *packets = bytes / hw->info.bytes_per_frame;
    if (!bytes) {
        return kAudioHardwareNotRunningError; /* nothing now, more later; any error says that */
    }
    /* This place is given to the guest's next sound only after buf_mutex is free again, when the converter is done with it. */
    list->mBuffers[0].mNumberChannels = hw->info.nchannels;
    list->mBuffers[0].mData = (uint8_t *)hw->buf_emul + start;
    list->mBuffers[0].mDataByteSize = bytes;
    hw->pending_emul -= bytes;
    return noErr;
}

/* frames of the voice that one round of the device takes */
static UInt32 coreaudio_round_frames(CoreaudioVoiceOut *core)
{
    return core->converter ? (UInt32)(core->device_frame_size * core->hw.info.freq / core->device_rate) + 64 : core->device_frame_size;
}

/*
 * callback to feed audiooutput buffer. called without BQL.
 * allowed to lock "buf_mutex", but disallowed to have any other locks.
 */
static OSStatus out_device_ioproc(
    AudioDeviceID inDevice,
    const AudioTimeStamp *inNow,
    const AudioBufferList *inInputData,
    const AudioTimeStamp *inInputTime,
    AudioBufferList *outOutputData,
    const AudioTimeStamp *inOutputTime,
    void *hwptr)
{
    UInt32 frame_size, pending_frames, round;
    void *out = outOutputData->mBuffers[0].mData;
    size_t out_cap = outOutputData->mBuffers[0].mDataByteSize;
    HWVoiceOut *hw = hwptr;
    CoreaudioVoiceOut *core = hwptr;
    size_t len;
    bool audible = false;

    if (coreaudio_voice_out_buf_lock(core, "out_device_ioproc")) {
        inInputTime = 0;
        return 0;
    }

    if (inDevice != core->device_id) {
        coreaudio_voice_out_buf_unlock(core, "out_device_ioproc(old device)");
        return 0;
    }

    if (core->coreaudio_suspended) {
        if (out && out_cap) {
            memset(out, 0, out_cap);
        }
        coreaudio_voice_out_buf_unlock(core, "out_device_ioproc(suspended)");
        return 0;
    }

    frame_size = core->device_frame_size;
    len = frame_size * hw->info.bytes_per_frame;
    round = coreaudio_round_frames(core);
    pending_frames = hw->pending_emul / hw->info.bytes_per_frame;

    if (core->draining) {
        /* the last round is seldom a whole one */
        if (pending_frames < round) {
            size_t rest = MIN(hw->size_emul - hw->pending_emul, (size_t)(round - pending_frames) * hw->info.bytes_per_frame);
            while (rest) {
                size_t piece = MIN(rest, hw->size_emul - hw->pos_emul);
                memset((uint8_t *)hw->buf_emul + hw->pos_emul, 0, piece);
                hw->pos_emul = (hw->pos_emul + piece) % hw->size_emul;
                hw->pending_emul += piece;
                rest -= piece;
            }
            pending_frames = hw->pending_emul / hw->info.bytes_per_frame;
        }
    } else if (pending_frames < round) {
        if (!core->filling && !core->silent_frames) {
            core->store_ms = MIN(core->store_ms + 50, COREAUDIO_STORE_TOP_MS);
        }
        core->filling = true;
    } else if (core->filling && hw->pending_emul >= coreaudio_store_bytes(core)) {
        core->filling = false;
    }

    /* if there are not enough samples, zero-fill cleanly and count as silence */
    if (pending_frames < round || (core->filling && !core->draining)) {
        size_t zero_len = MIN(len, out_cap);
        if (out && zero_len) {
            memset(out, 0, zero_len);
        }
        inInputTime = 0;
        audible = false;
    } else if (core->converter) {
        AudioBufferList list = { 1, { { hw->info.nchannels, len, out } } };
        UInt32 frames = frame_size;

        AudioConverterFillComplexBuffer(core->converter, coreaudio_converter_input, hw, &frames, &list, NULL);
        if (frames < frame_size) {
            memset((uint8_t *)out + (size_t)frames * hw->info.bytes_per_frame, 0, (size_t)(frame_size - frames) * hw->info.bytes_per_frame);
        }
        audible = coreaudio_pcm_f32_is_audible(out, len);
    } else {
        uint8_t *out_start = out;
        uint8_t *out_cur = out;
        size_t rem = len;

        while (rem) {
            size_t write_len, start;

            start = audio_ring_posb(hw->pos_emul, hw->pending_emul, hw->size_emul);
            assert(start < hw->size_emul);

            write_len = MIN(MIN(hw->pending_emul, rem),
                            hw->size_emul - start);

            memcpy(out_cur, (uint8_t *)hw->buf_emul + start, write_len);
            hw->pending_emul -= write_len;
            rem -= write_len;
            out_cur += write_len;
        }
        audible = coreaudio_pcm_f32_is_audible(out_start, len);
    }
    if (audible) {
        core->silent_frames = 0;
        core->suspend_requested = false;
    } else if ((coreaudio_silence_suspend_enabled() || core->draining) &&
               core->enabled && !core->coreaudio_suspended) {
        uint64_t threshold_frames = (uint64_t)core->device_rate * COREAUDIO_SILENCE_SUSPEND_MS / 1000u;
        core->silent_frames += frame_size;
        if (core->silent_frames >= threshold_frames &&
            !core->suspend_requested && core->suspend_bh) {
            core->suspend_requested = true;
            qemu_bh_schedule(core->suspend_bh);
        }
    }

    coreaudio_voice_out_buf_unlock(core, "out_device_ioproc");
    return 0;
}

static OSStatus handle_device_rate_change(AudioObjectID in_object_id, UInt32 in_number_addresses,
                                          const AudioObjectPropertyAddress *in_addresses, void *in_client_data)
{
    CoreaudioVoiceOut *core = in_client_data;

    if (core->rate_bh) {
        qemu_bh_schedule(core->rate_bh);
    }
    return 0;
}

static OSStatus init_out_device(CoreaudioVoiceOut *core)
{
    AudioDeviceID device_id;
    AudioDeviceIOProcID ioprocid;
    AudioValueRange value_range;
    OSStatus status;
    UInt32 device_frame_size;
    Float64 device_rate = 0;
    AudioConverterRef converter = NULL;
    int frame_size_setting;

    AudioStreamBasicDescription voice_description, stream_basic_description = {
        .mBitsPerChannel = audio_format_bits(core->hw.info.af),
        .mBytesPerFrame = core->hw.info.bytes_per_frame,
        .mBytesPerPacket = core->hw.info.bytes_per_frame,
        .mChannelsPerFrame = core->hw.info.nchannels,
        .mFormatFlags = kLinearPCMFormatFlagIsFloat,
        .mFormatID = kAudioFormatLinearPCM,
        .mFramesPerPacket = 1,
        .mSampleRate = core->hw.info.freq
    };

    status = coreaudio_get_voice_out(&device_id);
    if (status != kAudioHardwareNoError) {
        coreaudio_playback_logerr(status,
                                  "Could not get default output device");
        return status;
    }
    if (device_id == kAudioDeviceUnknown) {
        error_report("coreaudio: Could not initialize playback: "
                     "Unknown audio device");
        return status;
    }

    /* get minimum and maximum buffer frame sizes */
    status = coreaudio_get_out_framesizerange(device_id, &value_range);
    if (status == kAudioHardwareBadObjectError) {
        return 0;
    }
    if (status != kAudioHardwareNoError) {
        coreaudio_playback_logerr(status,
                                  "Could not get device buffer frame range");
        return status;
    }

    /*
     * The device keeps its rate: it belongs to the whole Mac, and not every device has the one of the voice. AirPods have 24000 and 48000 Hz
     * only, and take any other rate without an error, but then ask for 48000 samples a second all the same.
     */
    status = coreaudio_get_device_rate(device_id, &device_rate);
    if (status != kAudioHardwareNoError || device_rate < 1) {
        device_rate = core->hw.info.freq;
    }
    frame_size_setting = MAX(1, core->frame_size_setting * device_rate / core->hw.info.freq);

    if (value_range.mMinimum > frame_size_setting) {
        device_frame_size = value_range.mMinimum;
        warn_report("coreaudio: Upsizing buffer frames to %f",
                    value_range.mMinimum);
    } else if (value_range.mMaximum < frame_size_setting) {
        device_frame_size = value_range.mMaximum;
        warn_report("coreaudio: Downsizing buffer frames to %f",
                    value_range.mMaximum);
    } else {
        device_frame_size = frame_size_setting;
    }

    /* set Buffer Frame Size */
    status = coreaudio_set_out_framesize(device_id, &device_frame_size);
    if (status == kAudioHardwareBadObjectError) {
        return 0;
    }
    if (status != kAudioHardwareNoError) {
        coreaudio_playback_logerr(status,
                                  "Could not set device buffer frame size %" PRIu32,
                                  (uint32_t)device_frame_size);
        return status;
    }

    /* get Buffer Frame Size */
    status = coreaudio_get_out_framesize(device_id, &device_frame_size);
    if (status == kAudioHardwareBadObjectError) {
        return 0;
    }
    if (status != kAudioHardwareNoError) {
        coreaudio_playback_logerr(status,
                                  "Could not get device buffer frame size");
        return status;
    }

    /* the format of the voice, at the rate of the device */
    voice_description = stream_basic_description;
    stream_basic_description.mSampleRate = device_rate;
    status = coreaudio_set_out_streamformat(device_id,
                                            &stream_basic_description);
    if (status == kAudioHardwareBadObjectError) {
        return 0;
    }
    if (status != kAudioHardwareNoError) {
        coreaudio_playback_logerr(status,
                                  "Could not set samplerate %lf",
                                  stream_basic_description.mSampleRate);
        return status;
    }

    if (device_rate != core->hw.info.freq) {
        status = AudioConverterNew(&voice_description, &stream_basic_description, &converter);
        if (status != noErr) {
            coreaudio_playback_logerr(status, "Could not convert to %lf Hz", device_rate);
            return status;
        }
    }

    /*
     * set Callback.
     *
     * On macOS 11.3.1, Core Audio calls AudioDeviceIOProc after calling an
     * internal function named HALB_Mutex::Lock(), which locks a mutex in
     * HALB_IOThread::Entry(void*). HALB_Mutex::Lock() is also called in
     * AudioObjectGetPropertyData, which is called by coreaudio driver.
     * Therefore, the specified callback must be designed to avoid a deadlock
     * with the callers of AudioObjectGetPropertyData.
     */
    ioprocid = NULL;
    status = AudioDeviceCreateIOProcID(device_id,
                                       out_device_ioproc,
                                       &core->hw,
                                       &ioprocid);
    if (status != kAudioHardwareNoError || ioprocid == NULL) {
        if (converter) {
            AudioConverterDispose(converter);
        }
        if (status == kAudioHardwareBadDeviceError) {
            return 0;
        }
        coreaudio_playback_logerr(status, "Could not set IOProc");
        return status;
    }

    core->device_id = device_id;
    core->device_frame_size = device_frame_size;
    core->device_rate = device_rate;
    core->converter = converter;
    AudioObjectAddPropertyListener(device_id, &device_rate_addr, handle_device_rate_change, core);
    core->hw.samples = core->buffer_count * MAX(core->frame_size_setting, coreaudio_round_frames(core));
    audio_generic_initialize_buffer_out(&core->hw);
    core->ioprocid = ioprocid;
    core->silent_frames = 0;
    core->suspend_requested = false;
    core->filling = true;
    if (core->coreaudio_suspended) {
        audio_rate_start(&core->suspend_rate);
    }

    return 0;
}

static void fini_out_device(CoreaudioVoiceOut *core)
{
    OSStatus status;
    UInt32 isrunning;

    AudioObjectRemovePropertyListener(core->device_id, &device_rate_addr, handle_device_rate_change, core);

    /* stop playback */
    status = coreaudio_get_out_isrunning(core->device_id, &isrunning);
    if (status != kAudioHardwareBadObjectError) {
        if (status != kAudioHardwareNoError) {
            coreaudio_logerr(status,
                             "Could not determine whether device is playing");
        }

        if (isrunning) {
            status = AudioDeviceStop(core->device_id, core->ioprocid);
            if (status != kAudioHardwareBadDeviceError && status != kAudioHardwareNoError) {
                coreaudio_logerr(status, "Could not stop playback");
            }
        }
    }

    /* remove callback */
    status = AudioDeviceDestroyIOProcID(core->device_id,
                                        core->ioprocid);
    if (status != kAudioHardwareBadDeviceError && status != kAudioHardwareNoError) {
        coreaudio_logerr(status, "Could not remove IOProc");
    }
    if (!coreaudio_voice_out_buf_lock(core, "fini_out_device")) {
        core->device_id = kAudioDeviceUnknown; /* a last out_device_ioproc() returns at once */
        if (core->converter) {
            AudioConverterDispose(core->converter);
            core->converter = NULL;
        }
        coreaudio_voice_out_buf_unlock(core, "fini_out_device");
    }
}

static void update_out_device_playback_state(CoreaudioVoiceOut *core)
{
    OSStatus status;
    UInt32 isrunning;

    status = coreaudio_get_out_isrunning(core->device_id, &isrunning);
    if (status != kAudioHardwareNoError) {
        if (status != kAudioHardwareBadObjectError) {
            coreaudio_logerr(status,
                             "Could not determine whether device is playing");
        }

        return;
    }

    if (core->enabled && !core->coreaudio_suspended) {
        /* start playback */
        if (!isrunning) {
            status = AudioDeviceStart(core->device_id, core->ioprocid);
            if (status != kAudioHardwareBadDeviceError && status != kAudioHardwareNoError) {
                coreaudio_logerr(status, "Could not resume playback");
            }
        }
    } else {
        /* stop playback */
        if (isrunning) {
            status = AudioDeviceStop(core->device_id,
                                     core->ioprocid);
            if (status != kAudioHardwareBadDeviceError && status != kAudioHardwareNoError) {
                coreaudio_logerr(status, "Could not pause playback");
            }
        }
    }
}

/* AirPods go from 48000 to 24000 Hz while a program on the Mac uses their microphone, and back. */
static void coreaudio_rate_bh_cb(void *opaque)
{
    CoreaudioVoiceOut *core = opaque;
    Float64 rate;

    if (core->device_id == kAudioDeviceUnknown || coreaudio_get_device_rate(core->device_id, &rate) != kAudioHardwareNoError ||
        rate == core->device_rate) {
        return;
    }
    fini_out_device(core);
    init_out_device(core);
    if (core->device_id) {
        update_out_device_playback_state(core);
    }
}

/* called without BQL. */
static OSStatus handle_voice_out_change(
    AudioObjectID in_object_id,
    UInt32 in_number_addresses,
    const AudioObjectPropertyAddress *in_addresses,
    void *in_client_data)
{
    CoreaudioVoiceOut *core = in_client_data;

    bql_lock();

    if (core->device_id) {
        fini_out_device(core);
    }

    init_out_device(core);

    if (core->device_id) {
        update_out_device_playback_state(core);
    }

    bql_unlock();
    return 0;
}

static int coreaudio_init_out(HWVoiceOut *hw, struct audsettings *as)
{
    OSStatus status;
    CoreaudioVoiceOut *core = (CoreaudioVoiceOut *)hw;
    int err;
    Audiodev *dev = hw->s->dev;
    AudiodevCoreaudioPerDirectionOptions *cpdo = dev->u.coreaudio.out;
    struct audsettings obt_as;

    /* create mutex */
    err = pthread_mutex_init(&core->buf_mutex, NULL);
    if (err) {
        error_report("coreaudio: Could not create mutex: %s", strerror(err));
        return -1;
    }

    core->store_ms = COREAUDIO_STORE_MS;
    core->suspend_bh = qemu_bh_new(coreaudio_suspend_bh_cb, core);
    core->rate_bh = qemu_bh_new(coreaudio_rate_bh_cb, core);
    core->silent_frames = 0;
    core->suspend_requested = false;
    core->coreaudio_suspended = false;
    audio_rate_start(&core->suspend_rate);

    obt_as = *as;
    as = &obt_as;
    as->fmt = AUDIO_FORMAT_F32;
    audio_pcm_init_info(&hw->info, as);

    core->frame_size_setting = audio_buffer_frames(
        qapi_AudiodevCoreaudioPerDirectionOptions_base(cpdo), as, 11610);

    core->buffer_count = cpdo->has_buffer_count ? cpdo->buffer_count : 4;

    status = AudioObjectAddPropertyListener(kAudioObjectSystemObject,
                                            &voice_out_addr,
                                            handle_voice_out_change,
                                            core);
    if (status != kAudioHardwareNoError) {
        coreaudio_playback_logerr(status,
                                  "Could not listen to voice property change");
        qemu_bh_delete(core->suspend_bh);
        core->suspend_bh = NULL;
        qemu_bh_delete(core->rate_bh);
        core->rate_bh = NULL;
        return -1;
    }

    if (init_out_device(core)) {
        status = AudioObjectRemovePropertyListener(kAudioObjectSystemObject,
                                                   &voice_out_addr,
                                                   handle_voice_out_change,
                                                   core);
        if (status != kAudioHardwareNoError) {
            coreaudio_playback_logerr(status,
                                      "Could not remove voice property change listener");
        }
        qemu_bh_delete(core->suspend_bh);
        core->suspend_bh = NULL;
        qemu_bh_delete(core->rate_bh);
        core->rate_bh = NULL;
        return -1;
    }

    return 0;
}

static void coreaudio_fini_out (HWVoiceOut *hw)
{
    OSStatus status;
    int err;
    CoreaudioVoiceOut *core = (CoreaudioVoiceOut *)hw;

    status = AudioObjectRemovePropertyListener(kAudioObjectSystemObject,
                                               &voice_out_addr,
                                               handle_voice_out_change,
                                               core);
    if (status != kAudioHardwareNoError) {
        coreaudio_logerr(status, "Could not remove voice property change listener");
    }

    fini_out_device(core);

    if (core->suspend_bh) {
        qemu_bh_delete(core->suspend_bh);
        core->suspend_bh = NULL;
        qemu_bh_delete(core->rate_bh);
        core->rate_bh = NULL;
    }

    /* destroy mutex */
    err = pthread_mutex_destroy(&core->buf_mutex);
    if (err) {
        error_report("coreaudio: Could not destroy mutex: %s", strerror(err));
    }
}

static void coreaudio_enable_out(HWVoiceOut *hw, bool enable)
{
    CoreaudioVoiceOut *core = (CoreaudioVoiceOut *)hw;

    if (!coreaudio_voice_out_buf_lock(core, "coreaudio_enable_out")) {
        /* coreaudio_suspend_bh_cb() stops the device, when the rest has been played and nothing new came for a while. */
        bool rest = !enable && core->enabled && !core->coreaudio_suspended && core->device_id != kAudioDeviceUnknown;

        core->silent_frames = 0;
        core->suspend_requested = false;
        core->coreaudio_suspended = false;
        core->filling = true;
        if (enable && !core->draining) {
            core->store_ms = COREAUDIO_STORE_MS;
        }
        core->draining = rest;
        if (!enable && !rest) {
            hw->pending_emul = 0;
        }
        coreaudio_voice_out_buf_unlock(core, "coreaudio_enable_out");
        if (rest) {
            return;
        }
    }
    core->enabled = enable;
    update_out_device_playback_state(core);
}

static void audio_coreaudio_class_init(ObjectClass *klass, const void *data)
{
    AudioMixengBackendClass *k = AUDIO_MIXENG_BACKEND_CLASS(klass);

    k->max_voices_out = 1;
    k->max_voices_in = 0;
    k->voice_size_out = sizeof(CoreaudioVoiceOut);
    k->voice_size_in = 0;

    k->init_out = coreaudio_init_out;
    k->fini_out = coreaudio_fini_out;
    /* wrapper for audio_generic_write */
    k->write = coreaudio_write;
    /* wrapper for audio_generic_buffer_get_free */
    k->buffer_get_free = coreaudio_buffer_get_free;
    /* wrapper for audio_generic_get_buffer_out */
    k->get_buffer_out = coreaudio_get_buffer_out;
    /* wrapper for audio_generic_put_buffer_out */
    k->put_buffer_out = coreaudio_put_buffer_out;
    k->enable_out = coreaudio_enable_out;
}

static const TypeInfo audio_types[] = {
    {
        .name = TYPE_AUDIO_COREAUDIO,
        .parent = TYPE_AUDIO_MIXENG_BACKEND,
        .instance_size = sizeof(AudioCoreaudio),
        .class_init = audio_coreaudio_class_init,
    },
};

DEFINE_TYPES(audio_types)
module_obj(TYPE_AUDIO_COREAUDIO);
