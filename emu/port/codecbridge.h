/*
 * codecbridge — the host's media hardware, for devcodec (#Ψ, codec(3)).
 *
 * Per-platform implementations:
 *   emu/port/codecbridge-vt.c	VideoToolbox (macOS; iOS to come)
 *   emu/port/codecbridge-stub.c	every other host: none
 *
 * Plain C types only: an implementation includes its platform's
 * headers and this, never the emulator's own (lib9.h's names clash
 * with the frameworks').
 *
 *   1. codecbridge_open makes a session: enc 1 to encode I420 frames of
 *      w by h into codec's stream (rate fps, bitrate bits a second, a
 *      key frame at least every keyint frames), enc 0 to decode codec's
 *      stream into I420 frames of w by h.  It returns the session, or
 *      nil with the reason in err.
 *
 *   2. codecbridge_write gives it input: to an encoder one whole frame
 *      (w*h + 2*(w/2)*(h/2) bytes), to a decoder one access unit of the
 *      stream (Annex B: start codes, then the units of one picture).
 *      It returns 0, or -1 with the reason in err.  It may block for as
 *      long as the hardware takes over one frame; never longer.
 *
 *   3. The session gives its output to out(arg, p, n), from any thread,
 *      in order: an encoder each picture's stream (Annex B, the
 *      parameter sets before a key frame), a decoder each frame, I420,
 *      packed.  out must not block.
 *
 *   4. codecbridge_flush gives out whatever is still inside the session
 *      and returns when it has; codecbridge_close ends it, after which
 *      out is not called.
 *
 *   5. codecbridge_offers fills buf with a line for each codec and
 *      direction the hardware has ("h264 encode", "h264 decode") and
 *      returns its length; 0 for none.
 */

#ifndef CODECBRIDGE_H
#define CODECBRIDGE_H

#ifdef __cplusplus
extern "C" {
#endif

typedef void (*Codecout)(void *arg, const unsigned char *p, int n);

void*	codecbridge_open(int enc, const char *codec, int w, int h, int fps, int bitrate, int keyint,
		Codecout out, void *arg, char *err, int errlen);
int	codecbridge_write(void *s, const unsigned char *p, int n, char *err, int errlen);
void	codecbridge_flush(void *s);
void	codecbridge_close(void *s);
int	codecbridge_offers(char *buf, int n);

#ifdef __cplusplus
}
#endif

#endif
