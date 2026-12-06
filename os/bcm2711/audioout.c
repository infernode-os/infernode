/*
 * A BCM2711 board's outputs (#1216): the jack, #A (os/bcm/audiopwm.c),
 * then the two HDMI ports, HDMI0 as #A1 and HDMI1 as #A2
 * (os/bcm/audiohdmi.c), in the order the board's silkscreen numbers
 * them.
 */

#include "u.h"
#include "../port/lib.h"
#include "mem.h"
#include "dat.h"
#include "fns.h"
#include "io.h"
#include "board.h"
#include "../port/error.h"
#include "../port/audio.h"

extern Audioout audiopwmout, audiohdmi0out, audiohdmi1out;

Audioout*
audioout(int n)
{
	static Audioout *pi4[] = { &audiopwmout, &audiohdmi0out, &audiohdmi1out, nil };
	Audioout **l;
	int i;

	l = pi4;
	if(n < 0)
		return nil;
	for(i = 0; i < n; i++)
		if(l[i] == nil)
			return nil;
	return l[n];
}
