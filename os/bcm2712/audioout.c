/*
 * A BCM2712 board's outputs (#1216): a Pi 5 has no jack, so its HDMI
 * ports are all its sound, HDMI0 as #A and HDMI1 as #A1
 * (os/bcm/audiohdmi.c), in the order the board's silkscreen numbers
 * them, as a Zero 2 W's one HDMI port is its #A.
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

extern Audioout audiohdmi0out, audiohdmi1out;

Audioout*
audioout(int n)
{
	static Audioout *pi5[] = { &audiohdmi0out, &audiohdmi1out, nil };
	int i;

	if(n < 0)
		return nil;
	for(i = 0; i < n; i++)
		if(pi5[i] == nil)
			return nil;
	return pi5[n];
}
