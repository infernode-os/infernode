/*
 * The BCM2712's DMA engines, as much of them as a peripheral that
 * streams from memory needs: os/bcm/dma.c's interface (dmaenable,
 * dmastart, dmastop, dmaactive, dmawhere, dmadisable) over the Pi 5's
 * own engines, which are not the BCM2835's.
 *
 * The ARM's channels are 6 to 10 (the device tree's dma40 node, whose
 * channel mask is 0x7c0), at 0x10_0001_0000 plus 0x100 a channel, each
 * with an interrupt of its own (GIC SPI 86 for channel 6, one more for
 * each after). They are the "DMA4" kind the BCM2711 has four of, with
 * forty address bits:
 *
 *  - A control block is 32 bytes, 32-byte aligned, and laid out
 *    differently from the BCM2835's: the transfer information, then for
 *    the source and for the destination its low 32 bits and an "info"
 *    word holding the top 8 bits, whether it increments, its width and
 *    burst; then the length and the next block. A block's address, in
 *    the CB register and in a block's next field, is its address over 32.
 *  - Addresses are the ARM's physical ones. The engines sit on the AXI
 *    bus, whose view of memory and of the peripherals at 0x10_xxxx_xxxx
 *    is the ARM's (the device tree's axi dma-ranges map 0 to 0), so
 *    nothing is translated: not busaddr(), which is the VideoCore's
 *    alias and the BCM2711's first gigabyte.
 *  - The channel is reset through its DEBUG register, not CS, and is
 *    paused, not aborted, to stop it.
 *
 * As in dma.c, everything the engine reads is written back from the
 * ARM's caches first (cachedwbse) by the caller: the engine does not
 * snoop them.
 *
 * The register layout is from the Raspberry Pi Linux bcm2835-dma
 * driver's BCM2711_DMA40 definitions and the BCM2712 device tree:
 * hardware facts, written here in this tree's way.
 */

#include "u.h"
#include "../port/lib.h"
#include "mem.h"
#include "dat.h"
#include "fns.h"
#include "io.h"
#include "board.h"

enum {
	Chan0		= 6,		/* the first channel the ARM may use */
	Nchan		= 11,		/* 6 to 10 */
	Chanstride	= 0x100,
	IRQdma6		= IRQspi + 86,

	/* per-channel registers */
	Cs		= 0x00,
	Cb		= 0x04,
	Debug		= 0x0c,
	Ti		= 0x10,
	Src		= 0x14,
	Dest		= 0x1c,
	Len		= 0x24,
	Nextcb		= 0x28,

	/* Cs */
	Active		= 1<<0,
	End		= 1<<1,
	Int		= 1<<2,
	Prot		= 3<<8,
	Error		= 1<<10,
	Transactions	= 1<<25,

	/* Debug */
	Reset		= 1<<23,
};

/* priority 10, panic priority 15: what the device tree asks for HDMI audio */
#define CSFLAGS	(10<<16 | 15<<20)

#define DMA40REGS	0x1000010000ULL
#define DREG(c, r)	(*(volatile u32int*)(uintptr)(DMA40REGS + (c)*Chanstride + (r)))

typedef struct Dmachan Dmachan;
struct Dmachan {
	void	(*intr)(void*);
	void	*arg;
	char	*owner;
};

static Dmachan chans[Nchan];

static void
dmaintr(Ureg*, void *a)
{
	Dmachan *ch;
	int c;
	u32int cs;

	ch = a;
	c = ch - chans;
	cs = DREG(c, Cs);
	if((cs & Int) == 0)
		return;
	/* Int is write-1-to-clear; Active stays, or the ring stops */
	DREG(c, Cs) = Int | (cs & Active) | Prot | CSFLAGS;
	if(cs & Error)
		print("dma%d: error, debug %#ux\n", c, DREG(c, Debug));
	if(ch->intr != nil)
		ch->intr(ch->arg);
}

static void
chanhalt(int c)
{
	int i;

	if(DREG(c, Cb) == 0)
		return;		/* idle: Active is not to be trusted on these */
	DREG(c, Cs) = DREG(c, Cs) & ~Active;
	for(i = 0; i < 1000 && (DREG(c, Cs) & Transactions); i++)
		microdelay(1);
	DREG(c, Cs) = Prot;
	DREG(c, Debug) = DREG(c, Debug) | Reset;
	microdelay(10);
}

/*
 * Take channel c (6 to 10): reset it and route its interrupt to f(arg).
 * Returns -1 if the channel is taken or is not one the ARM may use.
 */
int
dmaenable(int c, void (*f)(void*), void *arg, char *owner)
{
	if(c < Chan0 || c >= Nchan)
		return -1;
	if(chans[c].owner != nil){
		print("dma%d: in use by %s\n", c, chans[c].owner);
		return -1;
	}
	chans[c].intr = f;
	chans[c].arg = arg;
	chans[c].owner = owner;
	chanhalt(c);
	DREG(c, Cs) = Int | End | Prot;
	intrenable(IRQdma6 + (c - Chan0), dmaintr, &chans[c], 0, owner);
	return 0;
}

/* start channel c on the control block chain at cb (a kernel address, written back) */
void
dmastart(int c, void *cb)
{
	DREG(c, Cs) = Int | End | Prot;
	DREG(c, Cb) = PADDR(cb) >> 5;
	coherence();
	DREG(c, Cs) = Active | Prot | CSFLAGS;
}

void
dmastop(int c)
{
	chanhalt(c);
	DREG(c, Cs) = Int | End | Prot;
}

int
dmaactive(int c)
{
	return (DREG(c, Cs) & Active) != 0;
}

/* which control block the channel is on, as the CB register holds it (address over 32) */
u32int
dmawhere(int c)
{
	return DREG(c, Cb);
}

void
dmadisable(int c)
{
	if(c < Chan0 || c >= Nchan || chans[c].owner == nil)
		return;
	dmastop(c);
	chans[c].intr = nil;
	chans[c].arg = nil;
	chans[c].owner = nil;
}
