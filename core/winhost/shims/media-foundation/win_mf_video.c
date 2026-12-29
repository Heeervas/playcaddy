#define COBJMACROS

#include "win_mf_video.h"

#include "../pc_internal.h"
#include "../platform/win_platform.h"

#include <string.h>

#include <objbase.h>
#include <mmsystem.h>

#include <d3d11.h>
#include <mfapi.h>
#include <mferror.h>
#include <mfidl.h>
#include <mfreadwrite.h>

#define VIDEO_STREAM ((DWORD)MF_SOURCE_READER_FIRST_VIDEO_STREAM)
#define BYTES_PER_PIXEL 4u
#define MAX_DIMENSION 16384u
#define MAX_READS_PER_FRAME 300

/* ---- What Windows brings ---------------------------------------------------------------- */

/*
 * Looked up when the first video is asked for, and kept. An edition of Windows without its media
 * pack still opens the app, and whoever sees no video does not load any of it.
 */
static struct {
    __typeof__(&MFStartup) startup;
    __typeof__(&MFShutdown) shutdown;
    __typeof__(&MFCreateAttributes) create_attributes;
    __typeof__(&MFCreateMediaType) create_media_type;
    __typeof__(&MFCreateDXGIDeviceManager) create_device_manager;
    __typeof__(&MFCreateSourceReaderFromURL) create_reader;
    __typeof__(&D3D11CreateDevice) create_device;
} media;

static INIT_ONCE media_once = INIT_ONCE_STATIC_INIT;

/* `target` is a function pointer of `media`. */
static bool find_function(HMODULE library, const char *name, void *target)
{
    FARPROC found = library != NULL ? GetProcAddress(library, name) : NULL;
    memcpy(target, &found, sizeof(found));
    return found != NULL;
}

static HMODULE system_library(const wchar_t *name)
{
    return LoadLibraryExW(name, NULL, LOAD_LIBRARY_SEARCH_SYSTEM32);
}

/* Fails when anything is missing, and is then tried again with the next video. */
static BOOL CALLBACK find_media(PINIT_ONCE once, PVOID parameter, PVOID *context)
{
    (void)once;
    (void)parameter;
    (void)context;
    HMODULE platform = system_library(L"mfplat.dll");
    if (platform == NULL) {
        return FALSE;
    }
    HMODULE reader = system_library(L"mfreadwrite.dll");
    HMODULE graphics = system_library(L"d3d11.dll");
    bool found = find_function(platform, "MFStartup", &media.startup) &&
                 find_function(platform, "MFShutdown", &media.shutdown) &&
                 find_function(platform, "MFCreateAttributes", &media.create_attributes) &&
                 find_function(platform, "MFCreateMediaType", &media.create_media_type) &&
                 find_function(platform, "MFCreateDXGIDeviceManager", &media.create_device_manager) &&
                 find_function(reader, "MFCreateSourceReaderFromURL", &media.create_reader) &&
                 find_function(graphics, "D3D11CreateDevice", &media.create_device);
    if (!found) {
        /* Or each further try would hold them once more. */
        FreeLibrary(platform);
        if (reader != NULL) {
            FreeLibrary(reader);
        }
        if (graphics != NULL) {
            FreeLibrary(graphics);
        }
    }
    return found;
}

struct pc_video_context {
    CO_MTA_USAGE_COOKIE mta_cookie;
    ID3D11Device *device;
    ID3D11DeviceContext *immediate;
    IMFDXGIDeviceManager *device_manager; /* NULL means software decoding only. */
    volatile LONG open_videos;
};

#define AUDIO_STREAM ((DWORD)MF_SOURCE_READER_FIRST_AUDIO_STREAM)
#define AUDIO_SLOTS 6u
#define AUDIO_FRAMES 1920u /* 40 ms at 48 kHz */
#define TICKS_PER_SEC 10000000LL

typedef struct trailer_audio {
    IMFSourceReader *reader;
    HWAVEOUT device;
    WAVEHDR headers[AUDIO_SLOTS];
    int16_t pcm[AUDIO_SLOTS][AUDIO_FRAMES * 2];
    DWORD rate;
    unsigned slot, volume;
    bool muted, paused, primed, eof;
    int64_t until;
    IMFMediaBuffer *pending;
    int64_t sample_time;
    DWORD consumed;
} trailer_audio;

struct pc_video {
    trailer_audio audio;
    pc_video_context *context;
    IMFSourceReader *reader;
    bool loop;
    bool uses_d3d11;
    bool broken; /* The reader failed for good, and takes no more calls. */
    bool has_frame_since_start; /* Stops an empty stream from looping forever. */
    uint32_t loop_index;

    /* Decoder surface layout, and the visible rectangle inside it. */
    uint32_t coded_width;
    uint32_t coded_height;
    LONG coded_stride; /* Negative for bottom-up images. */
    uint32_t crop_x;
    uint32_t crop_y;
    uint32_t width;
    uint32_t height;

    /* The reader can refuse scaling or change format mid-stream. Never stage
       a second, source-sized image just to decimate it in the bridge. */
    uint32_t max_width;
    uint32_t output_width;
    uint32_t output_height;
    uint8_t *pixels;
    size_t pixels_size;
};

static pc_status video_fail(uint32_t *os_error, HRESULT hr)
{
    pc_internal_set_error(os_error, (uint32_t)hr);
    if (hr == HRESULT_FROM_WIN32(ERROR_FILE_NOT_FOUND) ||
        hr == HRESULT_FROM_WIN32(ERROR_PATH_NOT_FOUND)) {
        return PC_ERR_NOT_FOUND;
    }
    switch (hr) {
    case E_OUTOFMEMORY:
        return PC_ERR_OUT_OF_MEMORY;
    case DXGI_ERROR_DEVICE_REMOVED:
    case DXGI_ERROR_DEVICE_RESET:
        return PC_ERR_DEVICE_LOST;
    case MF_E_TOPO_CODEC_NOT_FOUND:
        return PC_ERR_CODEC_MISSING;
    case MF_E_UNSUPPORTED_BYTESTREAM_TYPE:
    case MF_E_INVALIDSTREAMNUMBER: /* The file has no video stream. */
    case MF_E_INVALIDMEDIATYPE:
        return PC_ERR_UNSUPPORTED;
    default:
        return PC_ERR_OS;
    }
}

/*
 * What went wrong first: with the graphics card gone, whatever is asked next fails in a way of its
 * own, and only a new context helps.
 */
static HRESULT first_cause(const pc_video_context *context, HRESULT hr)
{
    if (FAILED(hr) && context->device != NULL &&
        FAILED(ID3D11Device_GetDeviceRemovedReason(context->device))) {
        return DXGI_ERROR_DEVICE_REMOVED;
    }
    return hr;
}

/* ---- Context -------------------------------------------------------------------------- */

static void release_device(pc_video_context *context)
{
    if (context->device_manager != NULL) {
        IMFDXGIDeviceManager_Release(context->device_manager);
        context->device_manager = NULL;
    }
    if (context->immediate != NULL) {
        ID3D11DeviceContext_Release(context->immediate);
        context->immediate = NULL;
    }
    if (context->device != NULL) {
        ID3D11Device_Release(context->device);
        context->device = NULL;
    }
}

static HRESULT create_device(pc_video_context *context)
{
    HRESULT hr = media.create_device(
        NULL, D3D_DRIVER_TYPE_HARDWARE, NULL,
        D3D11_CREATE_DEVICE_VIDEO_SUPPORT | D3D11_CREATE_DEVICE_BGRA_SUPPORT, NULL, 0,
        D3D11_SDK_VERSION, &context->device, NULL, &context->immediate);
    if (FAILED(hr)) {
        return hr;
    }

    /* Media Foundation uses the device from its own threads. */
    ID3D10Multithread *multithread = NULL;
    hr = ID3D11Device_QueryInterface(context->device, &IID_ID3D10Multithread,
                                     (void **)&multithread);
    if (FAILED(hr)) {
        return hr;
    }
    ID3D10Multithread_SetMultithreadProtected(multithread, TRUE);
    ID3D10Multithread_Release(multithread);

    UINT reset_token = 0;
    hr = media.create_device_manager(&reset_token, &context->device_manager);
    if (SUCCEEDED(hr)) {
        hr = IMFDXGIDeviceManager_ResetDevice(context->device_manager,
                                              (IUnknown *)context->device, reset_token);
    }
    return hr;
}

pc_status pc_video_context_create(bool allow_hardware, pc_video_context **out_context,
                                  uint32_t *os_error)
{
    pc_internal_set_error(os_error, 0);
    if (out_context == NULL) {
        return PC_ERR_INVALID_ARG;
    }
    *out_context = NULL;
    if (!InitOnceExecuteOnce(&media_once, find_media, NULL, NULL)) {
        return PC_ERR_UNSUPPORTED;
    }
    pc_video_context *context = pc_internal_alloc(sizeof(*context));
    if (context == NULL) {
        return PC_ERR_OUT_OF_MEMORY;
    }

    /* Keeps COM usable from every thread without per-thread CoInitialize bookkeeping. */
    HRESULT hr = CoIncrementMTAUsage(&context->mta_cookie);
    if (FAILED(hr)) {
        pc_free(context);
        return video_fail(os_error, hr);
    }
    hr = media.startup(MF_VERSION, MFSTARTUP_LITE);
    if (FAILED(hr)) {
        CoDecrementMTAUsage(context->mta_cookie);
        pc_free(context);
        return video_fail(os_error, hr);
    }
    if (allow_hardware && FAILED(create_device(context))) {
        release_device(context);
    }
    *out_context = context;
    return PC_OK;
}

pc_status pc_video_context_destroy(pc_video_context *context)
{
    if (context == NULL) {
        return PC_OK;
    }
    if (InterlockedCompareExchange(&context->open_videos, 0, 0) != 0) {
        return PC_ERR_BUSY;
    }
    release_device(context);
    media.shutdown();
    CoDecrementMTAUsage(context->mta_cookie);
    pc_free(context);
    return PC_OK;
}

/* ---- Opening -------------------------------------------------------------------------- */

/* The software converter and the D3D manager are mutually exclusive reader attributes. */
static HRESULT create_reader_attributes(IMFDXGIDeviceManager *manager, IMFAttributes **out)
{
    HRESULT hr = media.create_attributes(out, 2);
    if (FAILED(hr)) {
        return hr;
    }
    if (manager == NULL) {
        return IMFAttributes_SetUINT32(*out, &MF_SOURCE_READER_ENABLE_VIDEO_PROCESSING, TRUE);
    }
    hr = IMFAttributes_SetUnknown(*out, &MF_SOURCE_READER_D3D_MANAGER, (IUnknown *)manager);
    if (SUCCEEDED(hr)) {
        hr = IMFAttributes_SetUINT32(*out, &MF_SOURCE_READER_ENABLE_ADVANCED_VIDEO_PROCESSING,
                                     TRUE);
    }
    return hr;
}

static HRESULT select_rgb32_output(IMFSourceReader *reader)
{
    HRESULT hr = IMFSourceReader_SetStreamSelection(
        reader, (DWORD)MF_SOURCE_READER_ALL_STREAMS, FALSE);
    if (SUCCEEDED(hr)) {
        hr = IMFSourceReader_SetStreamSelection(reader, VIDEO_STREAM, TRUE);
    }
    if (FAILED(hr)) {
        return hr;
    }

    IMFMediaType *type = NULL;
    hr = media.create_media_type(&type);
    if (FAILED(hr)) {
        return hr;
    }
    hr = IMFMediaType_SetGUID(type, &MF_MT_MAJOR_TYPE, &MFMediaType_Video);
    if (SUCCEEDED(hr)) {
        hr = IMFMediaType_SetGUID(type, &MF_MT_SUBTYPE, &MFVideoFormat_RGB32);
    }
    if (SUCCEEDED(hr)) {
        hr = IMFSourceReader_SetCurrentMediaType(reader, VIDEO_STREAM, NULL, type);
    }
    IMFMediaType_Release(type);
    return hr;
}

static HRESULT open_reader(const wchar_t *path, IMFDXGIDeviceManager *manager,
                           IMFSourceReader **out_reader)
{
    IMFAttributes *attributes = NULL;
    IMFSourceReader *reader = NULL;
    HRESULT hr = create_reader_attributes(manager, &attributes);
    if (SUCCEEDED(hr)) {
        hr = media.create_reader(path, attributes, &reader);
    }
    if (attributes != NULL) {
        IMFAttributes_Release(attributes);
    }
    if (SUCCEEDED(hr)) {
        hr = select_rgb32_output(reader);
    }
    if (FAILED(hr) && reader != NULL) {
        IMFSourceReader_Release(reader);
        reader = NULL;
    }
    *out_reader = reader;
    return hr;
}

/* Decoders pad frames (1080p is often 1920x1088); the aperture gives the visible part. */
static void read_visible_area(pc_video *video, IMFMediaType *type)
{
    MFVideoArea area = {0};
    video->crop_x = 0;
    video->crop_y = 0;
    video->width = video->coded_width;
    video->height = video->coded_height;
    if (FAILED(IMFMediaType_GetBlob(type, &MF_MT_MINIMUM_DISPLAY_APERTURE, (UINT8 *)&area,
                                    sizeof(area), NULL))) {
        return;
    }
    if (area.OffsetX.value < 0 || area.OffsetY.value < 0 || area.Area.cx <= 0 ||
        area.Area.cy <= 0) {
        return;
    }
    uint32_t x = (uint32_t)area.OffsetX.value;
    uint32_t y = (uint32_t)area.OffsetY.value;
    uint32_t width = (uint32_t)area.Area.cx;
    uint32_t height = (uint32_t)area.Area.cy;
    if (width <= video->coded_width && x <= video->coded_width - width &&
        height <= video->coded_height && y <= video->coded_height - height) {
        video->crop_x = x;
        video->crop_y = y;
        video->width = width;
        video->height = height;
    }
}

/* Fit previews into 960x540, retaining the uncapped API for other callers.
   Round scaled sizes down to even dimensions for MF where possible. */
static void output_size(pc_video *video)
{
    uint32_t w = video->width;
    uint32_t h = video->height;
    const uint32_t limit = video->max_width;
    uint32_t max_height = MAX_DIMENSION;
    if (limit == 960u || limit == 1920u) { max_height = limit * 9u / 16u; }
    if (limit != 0 && (w > limit || h > max_height)) {
        if ((uint64_t)w * max_height > (uint64_t)h * limit) {
            h = (uint32_t)((uint64_t)h * limit / w);
            w = limit;
        } else {
            w = (uint32_t)((uint64_t)w * max_height / h);
            h = max_height;
        }
        w = w < 2 ? 1 : w & ~1u;
        h = h < 2 ? 1 : h & ~1u;
    }
    video->output_width = w;
    video->output_height = h;
}

/*
 * Reads the current format without allocating until the first actual sample. A video that asks to be
 * turned (MF_MT_VIDEO_ROTATION) is shown as it is stored: the short videos of the stores never do.
 */
static HRESULT update_format(pc_video *video, pc_video_info *info)
{
    IMFMediaType *type = NULL;
    HRESULT hr = IMFSourceReader_GetCurrentMediaType(video->reader, VIDEO_STREAM, &type);
    if (FAILED(hr)) {
        return hr;
    }
    GUID subtype = {0};
    hr = IMFMediaType_GetGUID(type, &MF_MT_SUBTYPE, &subtype);
    if (SUCCEEDED(hr) && !IsEqualGUID(&subtype, &MFVideoFormat_RGB32)) {
        hr = MF_E_INVALIDMEDIATYPE;
    }
    if (FAILED(hr)) {
        goto cleanup;
    }
    UINT64 frame_size = 0;
    hr = IMFMediaType_GetUINT64(type, &MF_MT_FRAME_SIZE, &frame_size);
    if (FAILED(hr)) {
        goto cleanup;
    }
    video->coded_width = (uint32_t)(frame_size >> 32);
    video->coded_height = (uint32_t)frame_size;
    if (video->coded_width == 0 || video->coded_width > MAX_DIMENSION ||
        video->coded_height == 0 || video->coded_height > MAX_DIMENSION) {
        hr = MF_E_INVALIDMEDIATYPE;
        goto cleanup;
    }

    UINT32 stride = 0;
    if (SUCCEEDED(IMFMediaType_GetUINT32(type, &MF_MT_DEFAULT_STRIDE, &stride))) {
        video->coded_stride = (LONG)stride;
    } else {
        video->coded_stride = (LONG)(video->coded_width * BYTES_PER_PIXEL);
    }
    read_visible_area(video, type);
    output_size(video);

    if (info != NULL) {
        UINT64 rate = 0;
        if (SUCCEEDED(IMFMediaType_GetUINT64(type, &MF_MT_FRAME_RATE, &rate))) {
            info->fps_numerator = (uint32_t)(rate >> 32);
            info->fps_denominator = (uint32_t)rate;
        }
        info->width = video->output_width;
        info->height = video->output_height;
    }

cleanup:
    IMFMediaType_Release(type);
    return hr;
}

/* Asks for smaller frames, so that they cost less from here on. Without them it goes on with those it has. */
static HRESULT limit_output(pc_video *video, pc_video_info *info)
{
    if (video->width == video->output_width && video->height == video->output_height) {
        return S_OK;
    }
    IMFMediaType *type = NULL;
    HRESULT hr = media.create_media_type(&type);
    if (FAILED(hr)) {
        return S_OK;
    }
    hr = IMFMediaType_SetGUID(type, &MF_MT_MAJOR_TYPE, &MFMediaType_Video);
    if (SUCCEEDED(hr)) {
        hr = IMFMediaType_SetGUID(type, &MF_MT_SUBTYPE, &MFVideoFormat_RGB32);
    }
    if (SUCCEEDED(hr)) {
        hr = IMFMediaType_SetUINT64(type, &MF_MT_FRAME_SIZE, ((UINT64)video->output_width << 32) | video->output_height);
    }
    if (SUCCEEDED(hr)) {
        hr = IMFSourceReader_SetCurrentMediaType(video->reader, VIDEO_STREAM, NULL, type);
    }
    IMFMediaType_Release(type);
    /* Read again also when it was refused: what counts is what the reader now has. */
    return update_format(video, info);
}

static int64_t read_duration(IMFSourceReader *reader)
{
    PROPVARIANT value;
    PropVariantInit(&value);
    int64_t duration = 0;
    if (SUCCEEDED(IMFSourceReader_GetPresentationAttribute(
            reader, (DWORD)MF_SOURCE_READER_MEDIASOURCE, &MF_PD_DURATION, &value)) &&
        value.vt == VT_UI8) {
        duration = (int64_t)value.uhVal.QuadPart;
    }
    PropVariantClear(&value);
    return duration;
}

/* An independent audio cursor can seek on unmute without disturbing the video decoder.
   Never select video on this reader or audio on the D3D reader: unread streams can grow
   an unbounded queue. Only the decoder thread touches this ring; no callback races. */
static void reset_audio(trailer_audio *a)
{
    if (a->device && a->primed) { waveOutReset(a->device); }
    if (a->pending) {
        IMFMediaBuffer_Release(a->pending);
        a->pending = NULL;
    }
    a->primed = false;
    a->eof = false;
}

static void close_audio(trailer_audio *a)
{
    reset_audio(a);
    if (a->device) {
        for (unsigned i = 0; i < AUDIO_SLOTS; ++i) {
            if (a->headers[i].dwFlags & WHDR_PREPARED) {
                waveOutUnprepareHeader(a->device, &a->headers[i], sizeof(WAVEHDR));
            }
        }
        waveOutClose(a->device);
        a->device = NULL;
    }
    if (a->reader) {
        IMFSourceReader_Release(a->reader);
        a->reader = NULL;
    }
}

static bool select_pcm(IMFSourceReader *reader, DWORD rate)
{
    IMFMediaType *type = NULL;
    if (FAILED(media.create_media_type(&type))) { return false; }
    bool ok = SUCCEEDED(IMFMediaType_SetGUID(type, &MF_MT_MAJOR_TYPE, &MFMediaType_Audio)) &&
              SUCCEEDED(IMFMediaType_SetGUID(type, &MF_MT_SUBTYPE, &MFAudioFormat_PCM)) &&
              SUCCEEDED(IMFMediaType_SetUINT32(type, &MF_MT_AUDIO_BITS_PER_SAMPLE, 16)) &&
              SUCCEEDED(IMFMediaType_SetUINT32(type, &MF_MT_AUDIO_NUM_CHANNELS, 2)) &&
              SUCCEEDED(IMFMediaType_SetUINT32(type, &MF_MT_AUDIO_SAMPLES_PER_SECOND, rate)) &&
              SUCCEEDED(IMFMediaType_SetUINT32(type, &MF_MT_AUDIO_BLOCK_ALIGNMENT, 4)) &&
              SUCCEEDED(IMFMediaType_SetUINT32(type, &MF_MT_AUDIO_AVG_BYTES_PER_SECOND, rate * 4)) &&
              SUCCEEDED(IMFSourceReader_SetCurrentMediaType(reader, AUDIO_STREAM, NULL, type));
    IMFMediaType_Release(type);
    return ok;
}

static bool open_audio(trailer_audio *a, const wchar_t *path)
{
    a->muted = true;
    if (FAILED(media.create_reader(path, NULL, &a->reader)) ||
        FAILED(IMFSourceReader_SetStreamSelection(a->reader, (DWORD)MF_SOURCE_READER_ALL_STREAMS, FALSE)) ||
        FAILED(IMFSourceReader_SetStreamSelection(a->reader, AUDIO_STREAM, TRUE))) {
        close_audio(a);
        return false;
    }
    a->rate = 48000;
    if (!select_pcm(a->reader, a->rate)) {
        /* Some AAC and MP3 decoders only deliver their native rate. */
        a->rate = 44100;
        if (!select_pcm(a->reader, a->rate)) {
            close_audio(a);
            return false;
        }
    }
    WAVEFORMATEX fmt = {WAVE_FORMAT_PCM, 2, a->rate, a->rate * 4, 4, 16, 0};
    if (waveOutOpen(&a->device, WAVE_MAPPER, &fmt, 0, 0, CALLBACK_NULL) != MMSYSERR_NOERROR) {
        close_audio(a);
        return false;
    }
    for (unsigned i = 0; i < AUDIO_SLOTS; ++i) {
        WAVEHDR *h = &a->headers[i];
        h->lpData = (LPSTR)a->pcm[i];
        h->dwBufferLength = sizeof(a->pcm[i]);
        if (waveOutPrepareHeader(a->device, h, sizeof(*h)) != MMSYSERR_NOERROR) {
            close_audio(a);
            return false;
        }
    }
    return true;
}

void pc_video_set_audio(pc_video *video, bool muted, uint32_t volume_pct)
{
    trailer_audio *a = &video->audio;
    a->muted = muted || volume_pct == 0;
    a->volume = volume_pct > 100 ? 100 : volume_pct;
    if (a->muted && a->primed) { reset_audio(a); }
}

void pc_video_set_paused(pc_video *video, bool paused)
{
    video->audio.paused = paused;
    if (paused) { reset_audio(&video->audio); }
}

static bool read_pcm(trailer_audio *a)
{
    IMFSample *sample = NULL;
    DWORD flags = 0;
    LONGLONG time = 0;
    HRESULT hr = IMFSourceReader_ReadSample(a->reader, AUDIO_STREAM, 0, NULL, &flags, &time, &sample);
    a->eof = (flags & MF_SOURCE_READERF_ENDOFSTREAM) != 0;
    if (sample) {
        if (SUCCEEDED(hr)) { hr = IMFSample_ConvertToContiguousBuffer(sample, &a->pending); }
        IMFSample_Release(sample);
        a->sample_time = time;
        a->consumed = 0;
    }
    return SUCCEEDED(hr) && !(flags & (MF_SOURCE_READERF_ERROR | MF_SOURCE_READERF_CURRENTMEDIATYPECHANGED));
}

/* Trim preroll, preserve gaps, and split large samples without holding a buffer locked. */
static bool queue_pcm(trailer_audio *a)
{
    BYTE *data = NULL;
    DWORD size = 0;
    if (FAILED(IMFMediaBuffer_Lock(a->pending, &data, NULL, &size))) { return false; }
    /* Refuse out-of-range media times before signed arithmetic. */
    if (a->sample_time < -TICKS_PER_SEC * 3600 || a->sample_time > INT64_MAX / 2) {
        IMFMediaBuffer_Unlock(a->pending);
        return false;
    }
    int64_t delta = a->until - a->sample_time;
    DWORD frames = size / 4;
    DWORD skip = 0;
    if (delta > TICKS_PER_SEC * 3600) { skip = frames; }
    else if (delta > 0) { skip = (DWORD)(delta * a->rate / TICKS_PER_SEC); }
    if (skip > a->consumed) { a->consumed = skip; }
    DWORD count = a->consumed < frames ? frames - a->consumed : 0;
    if (count > AUDIO_FRAMES) { count = AUDIO_FRAMES; }
    bool gap = delta < -10000;
    int16_t *dst = a->pcm[a->slot];
    if (gap) {
        count = delta < -400000 ? AUDIO_FRAMES : (DWORD)(-delta * a->rate / TICKS_PER_SEC);
        memset(dst, 0, count * 4);
    } else if (count) {
        const int16_t *src = (const int16_t *)(const void *)data + 2 * a->consumed;
        for (DWORD i = 0; i < count * 2; ++i) {
            dst[i] = (int16_t)(src[i] * (int)a->volume / 100);
        }
        a->consumed += count;
    }
    IMFMediaBuffer_Unlock(a->pending);
    if (a->consumed >= frames) {
        IMFMediaBuffer_Release(a->pending);
        a->pending = NULL;
    }
    if (!count) { return true; }
    WAVEHDR *h = &a->headers[a->slot];
    h->dwBufferLength = count * 4;
    if (waveOutWrite(a->device, h, sizeof(*h)) != MMSYSERR_NOERROR) { return false; }
    a->until += count * TICKS_PER_SEC / a->rate;
    a->slot = (a->slot + 1) % AUDIO_SLOTS;
    return true;
}

void pc_video_pump_audio(pc_video *video, int64_t timestamp)
{
    trailer_audio *a = &video->audio;
    if (!a->device || a->muted || a->paused || timestamp < 0 || timestamp > INT64_MAX / 2) { return; }
    if (!a->primed) {
        static const GUID units = {0};
        PROPVARIANT pos;
        PropVariantInit(&pos);
        pos.vt = VT_I8;
        pos.hVal.QuadPart = timestamp;
        if (FAILED(IMFSourceReader_SetCurrentPosition(a->reader, &units, &pos))) {
            close_audio(a);
            return;
        }
        a->primed = true;
        a->until = timestamp;
    }
    if (a->until < timestamp) { a->until = timestamp; }
    for (unsigned n = 0; n < 32 && a->until - timestamp < 1200000; ++n) {
        if (a->headers[a->slot].dwFlags & WHDR_INQUEUE) { break; }
        if (!a->pending && a->eof) { break; }
        if ((!a->pending && !read_pcm(a)) || (a->pending && !queue_pcm(a))) {
            close_audio(a);
            break;
        }
    }
}

pc_status pc_video_open(pc_video_context *context, const char *path, bool loop, uint32_t max_width,
                        pc_video **out_video, pc_video_info *info, uint32_t *os_error)
{
    pc_internal_set_error(os_error, 0);
    if (out_video == NULL || info == NULL) {
        return PC_ERR_INVALID_ARG;
    }
    *out_video = NULL;
    *info = (pc_video_info){0};
    if (context == NULL) {
        return PC_ERR_INVALID_ARG;
    }

    wchar_t *wide_path = NULL;
    pc_status status = pc_internal_full_path(path, false, &wide_path, os_error);
    if (status != PC_OK) {
        return status;
    }
    /* The reader also accepts network URLs; requiring an existing file keeps it local. */
    if (GetFileAttributesW(wide_path) == INVALID_FILE_ATTRIBUTES) {
        HRESULT missing = HRESULT_FROM_WIN32(GetLastError());
        pc_free(wide_path);
        return video_fail(os_error, missing);
    }
    pc_video *video = pc_internal_alloc(sizeof(*video));
    if (video == NULL) {
        pc_free(wide_path);
        return PC_ERR_OUT_OF_MEMORY;
    }
    video->context = context;
    video->loop = loop;
    video->max_width = max_width;
    InterlockedIncrement(&context->open_videos);

    HRESULT hr = E_FAIL;
    if (context->device_manager != NULL) {
        hr = open_reader(wide_path, context->device_manager, &video->reader);
        video->uses_d3d11 = SUCCEEDED(hr);
        hr = first_cause(context, hr);
    }
    if (FAILED(hr) && hr != DXGI_ERROR_DEVICE_REMOVED) {
        hr = open_reader(wide_path, NULL, &video->reader);
    }
    if (SUCCEEDED(hr)) {
        hr = update_format(video, info);
    }
    if (SUCCEEDED(hr)) {
        hr = limit_output(video, info);
    }
    if (SUCCEEDED(hr)) {
        /* Most short previews are silent. Probe without opening a second file. */
        IMFMediaType *native = NULL;
        if (SUCCEEDED(IMFSourceReader_GetNativeMediaType(video->reader, AUDIO_STREAM, 0, &native))) {
            IMFMediaType_Release(native);
            info->has_audio = open_audio(&video->audio, wide_path);
        }
    }
    pc_free(wide_path);
    if (FAILED(hr)) {
        hr = first_cause(context, hr);
        pc_video_close(video);
        *info = (pc_video_info){0};
        return video_fail(os_error, hr);
    }
    info->duration = read_duration(video->reader);
    info->uses_d3d11 = video->uses_d3d11;
    *out_video = video;
    return PC_OK;
}

/* ---- Decoding ------------------------------------------------------------------------- */

/* Copies the visible rows, top row first. RGB32 leaves alpha undefined, so it is set here. */
static void copy_visible_rows(pc_video *video, const BYTE *top_row, LONG stride)
{
    const uint32_t w = video->output_width;
    const uint32_t h = video->output_height;
    for (uint32_t y = 0; y < h; ++y) {
        const uint32_t sy = video->crop_y + y * video->height / h;
        const BYTE *source = top_row + (ptrdiff_t)stride * sy +
                             (size_t)video->crop_x * BYTES_PER_PIXEL;
        uint32_t *target = (uint32_t *)(void *)video->pixels + (size_t)y * w;
        if (w == video->width) {
            memcpy(target, source, (size_t)w * BYTES_PER_PIXEL);
            for (uint32_t x = 0; x < w; ++x) {
                target[x] |= 0xFF000000u;
            }
        } else {
            /* Dimensions are bounded by MAX_DIMENSION, including on format changes. */
            for (uint32_t x = 0; x < w; ++x) {
                const uint32_t sx = x * video->width / w;
                uint32_t pixel;
                memcpy(&pixel, source + sx * BYTES_PER_PIXEL, sizeof(pixel));
                target[x] = pixel | 0xFF000000u;
            }
        }
    }
}

/* Whether rows this far apart hold the whole picture. */
static bool holds_rows(const pc_video *video, LONG stride)
{
    int64_t pitch = stride < 0 ? -(int64_t)stride : stride;
    return pitch >= (int64_t)video->coded_width * BYTES_PER_PIXEL;
}

static HRESULT copy_linear_buffer(pc_video *video, IMFMediaBuffer *buffer)
{
    BYTE *data = NULL;
    DWORD length = 0;
    HRESULT hr = IMFMediaBuffer_Lock(buffer, &data, NULL, &length);
    if (FAILED(hr)) {
        return hr;
    }
    LONG stride = video->coded_stride;
    size_t pitch = stride < 0 ? (size_t)(-(int64_t)stride) : (size_t)stride;
    if (!holds_rows(video, stride) || pitch * video->coded_height > length) {
        hr = MF_E_INVALIDMEDIATYPE;
    } else {
        const BYTE *top_row = stride < 0 ? data + pitch * (video->coded_height - 1u) : data;
        copy_visible_rows(video, top_row, stride);
    }
    IMFMediaBuffer_Unlock(buffer);
    return hr;
}

static HRESULT copy_sample(pc_video *video, IMFSample *sample)
{
    size_t needed = (size_t)video->output_width * video->output_height * BYTES_PER_PIXEL;
    if (needed != video->pixels_size) {
        pc_free(video->pixels);
        video->pixels_size = 0;
        video->pixels = pc_internal_alloc(needed);
        if (video->pixels == NULL) { return E_OUTOFMEMORY; }
        video->pixels_size = needed;
    }
    IMFMediaBuffer *buffer = NULL;
    HRESULT hr = IMFSample_ConvertToContiguousBuffer(sample, &buffer);
    if (FAILED(hr)) {
        return hr;
    }
    /* GPU surfaces expose IMF2DBuffer, which reports the real pitch and avoids a copy. */
    IMF2DBuffer *surface = NULL;
    if (SUCCEEDED(IMFMediaBuffer_QueryInterface(buffer, &IID_IMF2DBuffer, (void **)&surface))) {
        BYTE *top_row = NULL;
        LONG stride = 0;
        hr = IMF2DBuffer_Lock2D(surface, &top_row, &stride);
        if (SUCCEEDED(hr)) {
            if (holds_rows(video, stride)) {
                copy_visible_rows(video, top_row, stride);
            } else {
                hr = MF_E_INVALIDMEDIATYPE;
            }
            IMF2DBuffer_Unlock2D(surface);
        }
        IMF2DBuffer_Release(surface);
    } else {
        hr = copy_linear_buffer(video, buffer);
    }
    IMFMediaBuffer_Release(buffer);
    return hr;
}

static HRESULT seek_reader(pc_video *video, int64_t position)
{
    reset_audio(&video->audio);
    static const GUID time_in_100ns = {0}; /* GUID_NULL selects 100 ns units. */
    PROPVARIANT value;
    PropVariantInit(&value);
    value.vt = VT_I8;
    value.hVal.QuadPart = position;
    HRESULT hr = IMFSourceReader_SetCurrentPosition(video->reader, &time_in_100ns, &value);
    if (SUCCEEDED(hr)) {
        video->has_frame_since_start = false;
    }
    return hr;
}

pc_status pc_video_seek(pc_video *video, int64_t position, uint32_t *os_error)
{
    pc_internal_set_error(os_error, 0);
    if (video == NULL || position < 0) {
        return PC_ERR_INVALID_ARG;
    }
    HRESULT hr = seek_reader(video, position);
    return SUCCEEDED(hr) ? PC_OK : video_fail(os_error, hr);
}

pc_status pc_video_next_frame(pc_video *video, pc_video_frame *frame, uint32_t *os_error)
{
    pc_internal_set_error(os_error, 0);
    if (frame == NULL) {
        return PC_ERR_INVALID_ARG;
    }
    *frame = (pc_video_frame){0};
    if (video == NULL) {
        return PC_ERR_INVALID_ARG;
    }

    /* A successful read without a sample is normal: a format change, a gap or the end. A broken file can go on like that. */
    for (int read = 0; read < MAX_READS_PER_FRAME; read++) {
        DWORD flags = 0;
        LONGLONG timestamp = 0;
        IMFSample *sample = NULL;
        HRESULT hr = IMFSourceReader_ReadSample(video->reader, VIDEO_STREAM, 0, NULL, &flags,
                                                &timestamp, &sample);
        if (SUCCEEDED(hr) && (flags & MF_SOURCE_READERF_ERROR) != 0) {
            video->broken = true;
            hr = E_FAIL;
        }
        if (SUCCEEDED(hr) && (flags & MF_SOURCE_READERF_CURRENTMEDIATYPECHANGED) != 0) {
            hr = update_format(video, NULL);
        }
        if (SUCCEEDED(hr) && sample != NULL) {
            hr = copy_sample(video, sample);
        }
        bool got_frame = sample != NULL;
        if (sample != NULL) {
            IMFSample_Release(sample);
        }
        if (FAILED(hr)) {
            return video_fail(os_error, first_cause(video->context, hr));
        }

        if (got_frame) {
            video->has_frame_since_start = true;
            frame->pixels = video->pixels;
            frame->width = video->output_width;
            frame->height = video->output_height;
            frame->stride = video->output_width * BYTES_PER_PIXEL;
            frame->timestamp = timestamp;
            frame->loop_index = video->loop_index;
            return PC_OK;
        }
        if ((flags & MF_SOURCE_READERF_ENDOFSTREAM) != 0) {
            if (!video->loop || !video->has_frame_since_start) {
                return PC_END_OF_STREAM;
            }
            hr = seek_reader(video, 0);
            if (FAILED(hr)) {
                return video_fail(os_error, first_cause(video->context, hr));
            }
            video->loop_index++;
        }
    }
    return PC_ERR_UNSUPPORTED;
}

void pc_video_close(pc_video *video)
{
    if (video == NULL) {
        return;
    }
    close_audio(&video->audio);
    pc_free(video->pixels);
    if (video->reader != NULL) {
        /* Drops queued samples while the decoder still exists. Closing continues if it fails. */
        if (!video->broken) {
            (void)IMFSourceReader_Flush(video->reader, (DWORD)MF_SOURCE_READER_ALL_STREAMS);
        }
        IMFSourceReader_Release(video->reader);
    }
    if (video->uses_d3d11) {
        /* D3D11 defers destruction; without a flush, closed videos keep their surfaces. */
        ID3D11DeviceContext_Flush(video->context->immediate);
    }
    InterlockedDecrement(&video->context->open_videos);
    pc_free(video);
}
