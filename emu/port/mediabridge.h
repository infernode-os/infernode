/*
 * mediabridge — the host's volume and media keys, for devmedia (#Ω,
 * media(3)).
 *
 * Per-platform implementations:
 *   emu/Android/mediabridge.c	AudioManager, through android-app/.../
 *				InfernodeMediaBridge.kt
 *   emu/port/mediabridge-stub.c	hosts with none, unless
 *				$INFERNODE_MEDIA_FAKE (for tests)
 *
 * Called from a kproc; each may wait for the host a few seconds, and
 * returns -1 with the reason in err.
 */
#ifndef MEDIABRIDGE_H
#define MEDIABRIDGE_H

#ifdef __cplusplus
extern "C" {
#endif

/* how a volume is changed */
enum
{
	Vset,		/* to n, 0 to 100 */
	Vadd,		/* by n, -100 to 100 */
	Vmute,
	Vunmute,
};

void	mediabridge_init(void);
/* a line a stream, "media 40\n"; the length */
int	mediabridge_volumes(char *buf, int n, char *err, int errlen);
int	mediabridge_volume(const char *stream, int how, int n, char *err, int errlen);
/* 1 something plays, 0 nothing */
int	mediabridge_playing(char *err, int errlen);
/* play pause next previous stop */
int	mediabridge_key(const char *key, char *err, int errlen);

#ifdef __cplusplus
}
#endif

#endif
