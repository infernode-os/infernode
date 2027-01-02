/*
 * Windows audio backend. The same SDL3 implementation as macOS, iOS and
 * Android -- one source at emu/MacOSX/audio-sdl3.c, forwarded here.
 * SDL3 on Windows drives WASAPI. It is linked into the GUI emulator
 * alone (GUI_SDL3); the headless one gets that file's stubs, as macOS's
 * does, and the device's fake hardware ($INFERNODE_AUDIO_FAKE) in both.
 *
 * It takes the place of audio.c, the waveIn/waveOut driver, which no
 * build script had compiled in years.
 */
#include "../MacOSX/audio-sdl3.c"
