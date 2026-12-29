/*
 * Video and optional PCM audio decoding (MP4 with H.264, or HEVC when its codec is installed) through a Media
 * Foundation source reader. Frames are delivered in system memory as BGRA.
 */
#ifndef PC_WIN_MF_VIDEO_H
#define PC_WIN_MF_VIDEO_H

#include <stdbool.h>
#include <stdint.h>

#include "../pc_status.h"

#ifdef __cplusplus
extern "C" {
#endif

/* Times are in 100 ns units: 10,000,000 per second. */

/* Owns Media Foundation and the D3D11 device. Create one and keep it for the app's lifetime. */
typedef struct pc_video_context pc_video_context;
typedef struct pc_video pc_video;

typedef struct pc_video_info {
    uint32_t width;
    uint32_t height;
    uint32_t fps_numerator; /* 0/0 when the file does not state a frame rate. */
    uint32_t fps_denominator;
    int64_t duration; /* 0 when unknown. */
    /*
     * True when the reader was given the D3D11 device, which lets Windows decode on the GPU.
     * Windows can still choose a software decoder for a codec that the GPU does not support.
     */
    bool uses_d3d11;
    bool has_audio;
} pc_video_info;

typedef struct pc_video_frame {
    /*
     * Top-down rows, bytes in B, G, R, A order, alpha always 255. Owned by the video and valid
     * until the next call that takes the same pc_video.
     */
    const uint8_t *pixels;
    uint32_t width; /* Can change mid-stream; use these values, not pc_video_info. */
    uint32_t height;
    uint32_t stride; /* Bytes per row. */
    int64_t timestamp;
    uint32_t loop_index; /* Times the video has restarted; timestamps restart with it. */
} pc_video_frame;

/*
 * With allow_hardware, creates a D3D11 device, or continues in software when there is none.
 * After PC_ERR_DEVICE_LOST, close all videos and create a new context. PC_ERR_UNSUPPORTED means that
 * Windows came without its media pack.
 */
pc_status pc_video_context_create(bool allow_hardware, pc_video_context **out_context,
                                  uint32_t *os_error);

/* PC_ERR_BUSY, with nothing released, while videos are open. NULL is allowed. */
pc_status pc_video_context_destroy(pc_video_context *context);

/*
 * Opens a local file. Falls back to software decoding if the GPU path cannot be set up.
 * PC_ERR_CODEC_MISSING means that Windows has no decoder for the format, which is common for
 * HEVC. PC_ERR_UNSUPPORTED means that the file is not a usable video. A picture wider than
 * `max_width` is made smaller, in its own shape, where Windows can; 0 leaves it as it is.
 */
pc_status pc_video_open(pc_video_context *context, const char *path, bool loop, uint32_t max_width,
                        pc_video **out_video, pc_video_info *info, uint32_t *os_error);

/*
 * Decodes the next frame, blocking while it does. It does not pace playback: show each frame
 * at its timestamp. Without `loop`, returns PC_END_OF_STREAM after the last frame. Use each
 * video from one thread at a time; different videos can use different threads.
 */
pc_status pc_video_next_frame(pc_video *video, pc_video_frame *frame, uint32_t *os_error);

/* Seeks to the key frame at or before `position`. */
pc_status pc_video_seek(pc_video *video, int64_t position, uint32_t *os_error);

/* Worker-only. Pump at presentation time, not when decoding the next (future) frame. */
void pc_video_set_audio(pc_video *video, bool muted, uint32_t volume_pct);
void pc_video_set_paused(pc_video *video, bool paused);
void pc_video_pump_audio(pc_video *video, int64_t timestamp);

/* NULL is allowed. */
void pc_video_close(pc_video *video);

#ifdef __cplusplus
}
#endif

#endif
