/*
 * videobridge — the host's camera, for devvideo (#Λ, video(3)).
 *
 * Per-platform implementations:
 *   emu/Android/videobridge.c	Camera2, through android-app/.../
 *				InfernodeVideoBridge.kt
 *   emu/iOS/videobridge.m	AVFoundation
 *   emu/port/videobridge-stub.c	every other host: none, unless
 *				$INFERNODE_VIDEO_FAKE gives colour bars (tests)
 *
 * As locationbridge.h:
 *
 *   1. Device -> bridge: videobridge_start when the first reader opens
 *      #Λ/y4m, with the camera (0 back, 1 front), the size asked and
 *      the rate; it returns 0 and the size it will give (*w, *h, which
 *      the bridge may round to one its camera has), or -1 with the
 *      reason in err.  videobridge_stop when the last reader closes.
 *      Neither blocks: work on another thread is posted there.
 *      videobridge_offers fills buf with what the cameras can give, a
 *      line of text, and returns its length (0 for nothing known).
 *
 *   2. Bridge -> device: videobridge_post_frame for each frame, I420
 *      packed (Y, then U, then V, each plane's rows unpadded), at the
 *      size start returned; from any thread, never blocking.
 */

#ifndef VIDEOBRIDGE_H
#define VIDEOBRIDGE_H

#ifdef __cplusplus
extern "C" {
#endif

void	videobridge_init(void);
int	videobridge_start(int camera, int *w, int *h, int fps, char *err, int errlen);
void	videobridge_stop(void);
int	videobridge_offers(char *buf, int n);
void	videobridge_post_frame(const unsigned char *i420, int w, int h);

#ifdef __cplusplus
}
#endif

#endif
