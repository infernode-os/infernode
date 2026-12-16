/*
 * Audio out of HDMI (#1216): the BCM2835 family's HDMI block (a Zero 2
 * W, a 3B+, a 3A+) and the BCM2711's two (a Pi 4). Each port is a
 * device of its own: #A on a Zero 2 W, which has no jack, #A1 beside
 * the jack on a 3B+, and #A1 and #A2 (HDMI0 and HDMI1) beside it on a
 * Pi 4 (audio.h's Audioout, the board's audioout.c). Served by
 * os/port/devaudio.c as audio(3), like the jack.
 *
 * HOW. The HDMI block has an audio FIFO, the MAI, which a DMA channel
 * feeds through the block's own DREQ, from the same ring of buffers the
 * jack uses (audioring.h). The MAI takes IEC 958 subframes, not
 * samples: one 32-bit word for each channel of each frame, the sample
 * in bits 12-27 (16 bits, high-aligned in the 24), the channel-status
 * bit for that frame in bit 30 and even parity in 31, and in bits 0-3 a
 * code for the preamble -- 8 for the first left of a 192-frame block, 2
 * for any other left, 4 for a right. That is alsa-lib's layout, which is
 * the one the block is programmed to read (the B-frame code 8 in
 * the audio packet configuration below).
 *
 * The sink makes its own audio clock from the TMDS clock and two numbers
 * sent with the audio, N and CTS: N = 128 fs / 1000 and CTS = the pixel
 * clock times N over 128 fs (HDMI 1.4 7.2). And the MAI takes samples
 * at the rate of a divider (MAI_SMP) on the block's audio clock.
 *
 * The two generations differ in where things are and in those clocks,
 * which is what a Port says; the sequence is the same.
 *   BCM2835 family: the audio clock is the HDMI state machine's, HSM,
 *	worked out from the clock manager's registers, as Linux's
 *	clk-bcm2835 does: its source and divider, then that source's PLL.
 *	The pixel clock is the firmware's to say (the mailbox's PIXEL).
 *   BCM2711: the audio clock is the DVP's fixed 108 MHz, through a gate
 *	for each port. The pixel clock is the HDMI PHY's own PLL, set by
 *	the firmware for the mode: read back from its rate manager's
 *	offset and its VCO divider, as vc4_hdmi_phy.c computes them.
 *
 * THE FIRMWARE OWNS THE MODE. It chose the resolution and whether the
 * sink is driven as HDMI or as DVI, and DVI carries no sound: a sink so
 * driven is refused at open, with hdmi_drive=2 in config.txt as the
 * way to force HDMI. Nothing here touches the video.
 *
 * Each buffer is a whole number of 192-frame blocks, so a buffer always
 * begins a block, and a word's preamble and status bit depend only on
 * its place in the buffer: the writer and the interrupt's silence come
 * out alike without a count kept between them.
 *
 *   BCM2712 (a Pi 5, DMA40 in its mem.h): the BCM2711's sequence and
 *	its 108 MHz audio clock, the HDMI core's audio registers eight
 *	bytes further up, everything at 0x10_xxxx_xxxx, and fed by the
 *	BCM2712's own DMA engines (os/bcm2712/dma40.c), whose control
 *	blocks are another shape and whose addresses are the ARM's own.
 *	The pixel clock is the one fb.c set from the monitor's EDID (the
 *	firmware's mailbox is asked only if it set none); the PHY is not
 *	the BCM2711's and is not read.
 *
 * Register offsets and fields are from the Raspberry Pi Linux vc4_hdmi,
 * vc4_hdmi_phy, clk-bcm2835 and clk-bcm2711-dvp drivers and the
 * BCM2711 and BCM2712 device trees (vc4_hdmi_regs.h, vc4_regs.h,
 * bcm2711.dtsi, the Pi 5's firmware's bcm2712-rpi-5-b.dtb): hardware
 * facts, written here in this tree's way.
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
#include "audioring.h"

#ifdef DMA40
/* a BCM2712 block, as the device tree names it under soc, where the ARM and the DMA engines reach it */
#define SOC(a)	((uintptr)0x1000000000ULL + (a))
#else
/* a bus address in the peripheral window, as the ARM reaches it */
#define IO(bus)	((uintptr)PHYSIO + ((bus) - 0x7E000000))
#endif

enum {
	/* MAI_CTL */
	Mreset		= 1<<0,
	Merrorf		= 1<<1,
	Merrore		= 1<<2,
	Menable		= 1<<3,
	Mchnum		= 4,		/* the channel count's shift */
	Mflush		= 1<<9,
	Mempty		= 1<<10,
	Mfull		= 1<<11,
	Mwholsmp	= 1<<12,
	Mchalign	= 1<<13,
	Mdlate		= 1<<15,
	/* MAI_FMT */
	Fpcm		= 2<<16,
	Frate		= 8,		/* the sample-rate code's shift */
	/* MAI_CONFIG */
	Cbitrev		= 1<<26,
	Cfmtrev		= 1<<27,
	/* AUDIO_PACKET_CONFIG */
	Pzeroinactive	= 1<<24,
	Pzeroflat	= 1<<29,
	Pbframe		= 10,		/* the B-frame code's shift */
	/* RAM_PACKET_CONFIG */
	Ramenable	= 1<<16,
	/* CRP_CFG */
	Extcts		= 1<<24,
	Crpdisable	= 1<<25,	/* no clock regeneration packets */
	/* SCHEDULER_CONTROL */
	Modehdmi	= 1<<0,

	Packetstride	= 0x24,
	Audioinfo	= 0x84,		/* the audio InfoFrame's type: packet 4 */

	/* clock manager (BCM2835 family) */
	Cmhsmctl	= 0x088,
	Cmhsmdiv	= 0x08c,
	Xoschz		= 19200000,

	/* BCM2711 */
	Dvpmisc		= 0x08,		/* DVP_HT_RPI_MISC_CONFIG: a gate bit a port, set to stop its 108 MHz */
	Dvphz		= 108000000,
	Phypowerdown	= 0x004,	/* TX_PHY_POWERDOWN_CTL */
	Rndgenpwrdn	= 1<<4,
	Phyclkdiv	= 0x028,	/* TX_PHY_CLK_DIV: the VCO's divider in 15:8 */
	Rmoffset	= 0x018,	/* RM_OFFSET: the VCO over 54 MHz, 9.21, in 30:0 */
	Phyrefhz	= 54000000,

	Csblock		= 192,		/* frames in an IEC 958 channel-status block */
	Maxframes	= 10*Csblock,	/* 43.5 ms at 44.1 kHz: the default, and what is allocated */
	Lowlat		= 2*Csblock,	/* at or below this the writer keeps ONE buffer ahead */
	Bufbytes	= Maxframes * 2 * 4,

#ifdef DMA40
	/* control block ti, srci and dsti (os/bcm2712/dma40.c) */
	Tinten		= 1<<0,
	Tiwaitresp	= 1<<2,
	Tipermap	= 9,
	Tidestdreq	= 1<<15,
	Iinc		= 1<<12,	/* srci, dsti: the address increments; width 32 bits (0), single beats (0) */
#else
	/* control block Ti */
	Tinten		= 1<<0,
	Tiwaitresp	= 1<<3,
	Tidestdreq	= 1<<6,
	Tisrcinc	= 1<<8,
	Tipermap	= 16,
#endif

	Pixelclock	= 9,		/* the mailbox's clock id */
	Settlems	= 300,		/* silence after a change of rate, for the sink to lock */
};

#ifdef DMA40
#define DVPREGS	SOC(0x7C700000)	/* the DVP's gates and resets (BCM2712) */
#else
#define CMREGS	IO(0x7E101000)	/* the clock manager and the PLLs (BCM2835 family) */
#define DVPREGS	IO(0x7EF00000)	/* the DVP's gates and resets (BCM2711) */
#endif
#define REG(b, r)	(*(volatile u32int*)((uintptr)(b) + (r)))
#define CM(r)	REG(CMREGS, r)

/*
 * One HDMI port: where its blocks are (ARM addresses), its registers'
 * offsets in them, how it is fed and how its clocks are found.
 */
typedef struct Port Port;
struct Port {
	char	*name;
	int	vc5;		/* the BCM2711's or the BCM2712's: the clocks found its way */
	int	vc6;		/* the BCM2712's: no PHY of the BCM2711's to read or set */
	int	dispid;		/* the firmware's number for its display (BCM2712): 2 HDMI0, 7 HDMI1 */
	uintptr	hd;		/* the HD block, which has the MAI */
	uintptr	hdmi;		/* the HDMI core */
	uintptr	ram;		/* the packet RAM */
	uintptr	phy;		/* the PHY (BCM2711) */
	uintptr	rm;		/* its rate manager (BCM2711) */
	uvlong	maibus;		/* MAI_DATA as the DMA engine addresses it */
	/* in hd */
	int	maictl, maithr, maifmt, maismp;
	/* in hdmi */
	int	chanmap, maiconfig, audiopacket, ramcfg, ramstatus, crpcfg, cts0, cts1, sched;
	u32int	thr;		/* MAI_THR: panic high and low, DREQ high and low */
	int	mapshift;	/* bits a channel in MAI_CHANNEL_MAP */
	int	dreq;
	int	dmachan;
	int	dvpgate;	/* its bit in the DVP's gate register (BCM2711) */
};

static Port ports[] = {
#ifdef DMA40
{	/* BCM2712 HDMI0: vc6_hdmi_hdmi0_fields; dmas = <&dma40 10> */
	.name	= "audio hdmi0",
	.vc5	= 1,
	.vc6	= 1,
	.dispid	= 2,
	.hd	= SOC(0x7C720000),
	.hdmi	= SOC(0x7C701400),
	.ram	= SOC(0x7C703800),
	.maibus	= 0x107C720000ULL + 0x1c,
	.maictl = 0x10, .maithr = 0x14, .maifmt = 0x18, .maismp = 0x20,
	.chanmap = 0x0a4, .maiconfig = 0x0a8, .audiopacket = 0x0c0,
	.ramcfg = 0x0c4, .ramstatus = 0x0cc, .crpcfg = 0x0d0,
	.cts0 = 0x0d4, .cts1 = 0x0d8, .sched = 0x0e8,
	.thr	= 0x10<<24 | 0x10<<16 | 0x1c<<8 | 0x1c,	/* the C steppings'; hdmiinit puts D0's */
	.mapshift = 4,
	.dreq	= 10,
	.dmachan = 6,
	.dvpgate = 3,
},
{	/* BCM2712 HDMI1: vc6_hdmi_hdmi1_fields; dmas = <&dma40 17> */
	.name	= "audio hdmi1",
	.vc5	= 1,
	.vc6	= 1,
	.dispid	= 7,
	.hd	= SOC(0x7C720000),
	.hdmi	= SOC(0x7C706400),
	.ram	= SOC(0x7C708800),
	.maibus	= 0x107C720000ULL + 0x3c,
	.maictl = 0x30, .maithr = 0x34, .maifmt = 0x38, .maismp = 0x40,
	.chanmap = 0x0a4, .maiconfig = 0x0a8, .audiopacket = 0x0c0,
	.ramcfg = 0x0c4, .ramstatus = 0x0cc, .crpcfg = 0x0d0,
	.cts0 = 0x0d4, .cts1 = 0x0d8, .sched = 0x0e8,
	.thr	= 0x10<<24 | 0x10<<16 | 0x1c<<8 | 0x1c,
	.mapshift = 4,
	.dreq	= 17,
	.dmachan = 7,
	.dvpgate = 4,
},
#else
{	/* the BCM2835 family's one port: vc4_hdmi_fields */
	.name	= "audio hdmi",
	.hd	= IO(0x7E808000),
	.hdmi	= IO(0x7E902000),
	.ram	= IO(0x7E902000) + 0x400,
	.maibus	= 0x7E808000 + 0x20,
	.maictl = 0x14, .maithr = 0x18, .maifmt = 0x1c, .maismp = 0x2c,
	.chanmap = 0x090, .maiconfig = 0x094, .audiopacket = 0x09c,
	.ramcfg = 0x0a0, .ramstatus = 0x0a4, .crpcfg = 0x0a8,
	.cts0 = 0x0ac, .cts1 = 0x0b0, .sched = 0x0c0,
	.thr	= 8<<24 | 8<<16 | 6<<8 | 8,
	.mapshift = 3,
	.dreq	= 17,
	.dmachan = 4,		/* the jack has 5 */
	.dvpgate = -1,
},
{	/* BCM2711 HDMI0: vc5_hdmi_hdmi0_fields; dmas = <&dma 10> */
	.name	= "audio hdmi0",
	.vc5	= 1,
	.hd	= IO(0x7EF20000),
	.hdmi	= IO(0x7EF00700),
	.ram	= IO(0x7EF01B00),
	.phy	= IO(0x7EF00F00),
	.rm	= IO(0x7EF00F80),
	.maibus	= 0x7EF20000 + 0x1c,
	.maictl = 0x10, .maithr = 0x14, .maifmt = 0x18, .maismp = 0x20,
	.chanmap = 0x09c, .maiconfig = 0x0a0, .audiopacket = 0x0b8,
	.ramcfg = 0x0bc, .ramstatus = 0x0c4, .crpcfg = 0x0c8,
	.cts0 = 0x0cc, .cts1 = 0x0d0, .sched = 0x0e0,
	.thr	= 0x10<<24 | 0x10<<16 | 0x1c<<8 | 0x1c,
	.mapshift = 4,
	.dreq	= 10,
	.dmachan = 4,
	.dvpgate = 3,
},
{	/* BCM2711 HDMI1: vc5_hdmi_hdmi1_fields; dmas = <&dma 17> */
	.name	= "audio hdmi1",
	.vc5	= 1,
	.hd	= IO(0x7EF20000),
	.hdmi	= IO(0x7EF05700),
	.ram	= IO(0x7EF06B00),
	.phy	= IO(0x7EF05F00),
	.rm	= IO(0x7EF05F80),
	.maibus	= 0x7EF20000 + 0x3c,
	.maictl = 0x30, .maithr = 0x34, .maifmt = 0x38, .maismp = 0x40,
	.chanmap = 0x09c, .maiconfig = 0x0a0, .audiopacket = 0x0b8,
	.ramcfg = 0x0bc, .ramstatus = 0x0c4, .crpcfg = 0x0c8,
	.cts0 = 0x0cc, .cts1 = 0x0d0, .sched = 0x0e0,
	.thr	= 0x10<<24 | 0x10<<16 | 0x1c<<8 | 0x1c,
	.mapshift = 4,
	.dreq	= 17,
	.dmachan = 6,
	.dvpgate = 4,
},
#endif
};

typedef struct Cb Cb;
#ifdef DMA40
struct Cb {		/* the BCM2712's: os/bcm2712/dma40.c */
	u32int	ti;
	u32int	src;
	u32int	srci;	/* the source's top 8 bits and how it is read */
	u32int	dst;
	u32int	dsti;
	u32int	len;
	u32int	next;	/* the next block's address over 32 */
	u32int	pad;
};
#else
struct Cb {
	u32int	ti;
	u32int	src;
	u32int	dst;
	u32int	len;
	u32int	stride;
	u32int	next;
	u32int	pad[2];
};
#endif

typedef struct Ctlr Ctlr;
struct Ctlr {
	QLock	lk;		/* named: docs/PLAN9-C-UNDER-OTHER-COMPILERS.md */
	Lock	rlk;		/* the ring, between the writer and the interrupt */
	Rendez	r;
	Port	*p;
	int	running;	/* MAI and DMA are up */
	int	open;
	int	sounding;	/* written to since this open: a silenced buffer now is a gap */
	Cb	*cb;
	u32int	*buf[Nbuf];
	u32int	*quiet;		/* one block of silence, the words the interrupt copies */
	Ring	rg;
	int	woff;		/* words already in the writer's buffer */
	uchar	part[4];	/* a frame begun by a write that ended in it */
	int	npart;		/* its bytes */
	int	frames;		/* frames per buffer: a multiple of Csblock */
	ulong	played;
	ulong	underruns;
	uchar	cs[Csblock/8];	/* the channel status, a bit a frame */
	ulong	hsm;		/* the MAI's clock, Hz */
	ulong	pixel;		/* the pixel clock, Hz */
	char	*pixfrom;	/* where it was found */
	int	n;
	ulong	cts;
	u32int	smp;		/* what MAI_SMP was given */
	ulong	settle;		/* ticks: no sound before this, after a new rate */
	Audio_t	av;
};

static Ctlr ctlrs[nelem(ports)];

#define HD(c, r)	REG((c)->p->hd, (c)->p->r)
#define HDMI(c, r)	REG((c)->p->hdmi, (c)->p->r)

#ifndef DMA40

/*
 * A PLL's output and one of its channels, as clk-bcm2835 reads them:
 * the crystal times (NDIV + FRAC/2^20) over PDIV, doubled where the
 * feedback pre-divider is on (a bit of the PLL's second analogue
 * register), then the channel's divider, 0 meaning 256.
 */
static uvlong
pllhz(int ctrl, int frac, int ana0, u32int prediv, int chan)
{
	u32int c, ndiv, pdiv, fdiv, div;
	uvlong hz;

	c = CM(ctrl);
	ndiv = c & 0x3FF;
	pdiv = (c >> 12) & 7;
	fdiv = CM(frac) & 0xFFFFF;
	if(pdiv == 0)
		return 0;
	if(CM(ana0 + 4) & prediv){
		ndiv *= 2;
		fdiv *= 2;
	}
	hz = ((uvlong)Xoschz * (((uvlong)ndiv << 20) + fdiv) / pdiv) >> 20;
	div = CM(chan) & 0xFF;
	if(div == 0)
		div = 256;
	return hz / div;
}

/* HSM: its source, by the clock manager's number for it, over its divider (12.12) */
static ulong
hsmhz(void)
{
	u32int ctl, div;
	uvlong in;

	ctl = CM(Cmhsmctl);
	div = CM(Cmhsmdiv);
	switch(ctl & 0xF){
	case 1:
		in = Xoschz;
		break;
	case 4:
		in = pllhz(0x1100, 0x1200, 0x1010, 1<<14, 0x1500);	/* PLLA PER */
		break;
	case 5:
		in = pllhz(0x1120, 0x1220, 0x1030, 1<<14, 0x1520);	/* PLLC PER */
		break;
	case 6:
		in = pllhz(0x1140, 0x1240, 0x1050, 1<<14, 0x1540);	/* PLLD PER */
		break;
	case 7:
		in = pllhz(0x1160, 0x1260, 0x1070, 1<<11, 0x1360);	/* PLLH AUX */
		break;
	default:
		return 0;
	}
	if((div >> 12) == 0)
		return 0;
	return in * 4096 / div;
}

/*
 * The BCM2711's pixel clock, from the PHY's PLL as the firmware set it:
 * the rate manager's offset is the VCO over the 54 MHz reference in
 * 9.21 (vc4_hdmi_phy.c's phy_get_rm_offset), and the TMDS clock is the
 * VCO over ten times the PHY's divider (phy_get_vco_freq). At eight
 * bits a colour, which is what the firmware drives, that is the pixel
 * clock.
 */
static ulong
phypixelhz(Port *p)
{
	u32int off, div;
	uvlong vco;

	off = REG(p->rm, Rmoffset) & 0x7FFFFFFF;
	div = (REG(p->phy, Phyclkdiv) >> 8) & 0xFF;
	if(off == 0 || div == 0)
		return 0;
	vco = ((uvlong)off * Phyrefhz) >> 21;
	return vco / (div * 10);
}
#endif

/* the pixel clock, and where it came from */
static ulong
pixelhz(Ctlr *c)
{
	ulong hz;

#ifdef DMA40
	/* the clock fb.c set from the sink's EDID, when it set one */
	hz = fbpixelkhz(c->p->dispid) * 1000;
	if(hz != 0){
		c->pixfrom = "edid";
		return hz;
	}
#else
	if(c->p->vc5){
		hz = phypixelhz(c->p);
		if(hz >= 20000000 && hz <= 600000000){	/* what a mode can be */
			c->pixfrom = "phy";
			return hz;
		}
	}
#endif
	hz = mboxclockrate(Pixelclock);
	c->pixfrom = "mbox";
#ifndef DMA40
	if(hz == 0 && !c->p->vc5){
		/* PLLH's PIX channel, a fixed tenth more, if the firmware will not say */
		hz = pllhz(0x1160, 0x1260, 0x1070, 1<<11, 0x1560) / 10;
		c->pixfrom = "pllh";
	}
#endif
	return hz;
}

/* the MAI's own clock: HSM on the BCM2835 family; on the BCM2711 the DVP's 108 MHz, ungated */
static ulong
maiclockhz(Ctlr *c)
{
	Port *p;

	p = c->p;
#ifndef DMA40
	if(!p->vc5)
		return hsmhz();
#endif
	if(REG(DVPREGS, Dvpmisc) & (1 << p->dvpgate))
		REG(DVPREGS, Dvpmisc) &= ~(1 << p->dvpgate);
	return Dvphz;
}

/* MAI_FMT's code for a rate, and IEC 958's (channel status byte 3) */
static int
ratecode(int rate, int *iec)
{
	switch(rate){
	case 32000:
		*iec = 0x03;
		return 7;
	case 44100:
		*iec = 0x00;
		return 8;
	case 48000:
		*iec = 0x02;
		return 9;
	}
	return -1;
}

/*
 * MAI_SMP: N/M as near as fits to the MAI's clock over fs, N in 24 bits
 * and M at most 256 (M-1 in the field), which is what makes the MAI
 * take fs samples a second.
 */
static u32int
maismp(ulong hsm, int rate)
{
	uvlong n, bn, bm, m, err, best;

	best = ~0ULL;
	bn = bm = 1;
	for(m = 1; m <= 256; m++){
		n = ((uvlong)hsm * m + rate/2) / rate;
		if(n == 0 || n > 0xFFFFFF)
			break;
		err = n * rate > (uvlong)hsm * m? n * rate - (uvlong)hsm * m : (uvlong)hsm * m - n * rate;
		err = err * 256 / m;	/* the error per sample, scaled alike for each m */
		if(err < best){
			best = err;
			bn = n;
			bm = m;
			if(err == 0)
				break;
		}
	}
	return (u32int)(bn << 8) | (u32int)(bm - 1);
}

/* odd number of ones */
static int
parity(u32int w)
{
	w ^= w >> 16;
	w ^= w >> 8;
	w ^= w >> 4;
	w ^= w >> 2;
	w ^= w >> 1;
	return w & 1;
}

/* the subframe for sample s (signed 16-bit), left or right, at frame f of its block */
static u32int
subframe(Ctlr *c, int s, int right, int f)
{
	u32int w;

	w = ((u32int)s & 0xFFFF) << 12;
	if((c->cs[f >> 3] >> (f & 7)) & 1)
		w |= 1<<30;
	if(parity(w))
		w |= 1<<31;
	if(right)
		w |= 0x4;
	else if(f == 0)
		w |= 0x8;
	else
		w |= 0x2;
	return w;
}

/*
 * The channel status, the same for both channels (IEC 60958-3, the
 * consumer format): PCM, no copyright asserted, an original from a PCM
 * coder, the rate, 16-bit words.
 */
static void
setstatus(Ctlr *c, int iecrate)
{
	int i;

	memset(c->cs, 0, sizeof c->cs);
	c->cs[0] = 0x04;
	c->cs[1] = 0x82;
	c->cs[3] = iecrate;
	c->cs[4] = 0x02;
	for(i = 0; i < Csblock; i++){
		c->quiet[2*i] = subframe(c, 0, 0, i);
		c->quiet[2*i+1] = subframe(c, 0, 1, i);
	}
}

static void
fillsilence(Ctlr *c, u32int *b)
{
	int i;

	for(i = 0; i < c->frames; i += Csblock)
		memmove(b + 2*i, c->quiet, Csblock * 2 * sizeof(u32int));
	cachedwbse(b, c->frames * 2 * 4);
}

/*
 * The audio InfoFrame (CEA-861 6.6): two channels, and everything else
 * left to the stream. In the packet RAM as the block reads it: seven
 * bytes to two words, the first of three bytes; the rest of the
 * packet's room zero, or a sink's checksum sees it. Stopped while it is
 * written, and started again.
 */
static void
infoframe(Ctlr *c)
{
	uchar f[14];
	int i, sum;
	uintptr reg, end;

	memset(f, 0, sizeof f);
	f[0] = Audioinfo;
	f[1] = 1;
	f[2] = 10;
	f[4] = 1;		/* CC: two channels; CT 0: refer to the stream */
	sum = 0;
	for(i = 0; i < (int)nelem(f); i++)
		sum += f[i];
	f[3] = -sum;

	if((HDMI(c, ramcfg) & Ramenable) == 0)
		HDMI(c, ramcfg) |= Ramenable;
	HDMI(c, ramcfg) &= ~(1 << (Audioinfo - 0x80));
	for(i = 0; i < 100 && (HDMI(c, ramstatus) & (1 << (Audioinfo - 0x80))); i++)
		microdelay(1000);
	reg = c->p->ram + Packetstride * (Audioinfo - 0x80);
	end = reg + Packetstride;
	for(i = 0; i < (int)nelem(f); i += 7){
		REG(reg, 0) = f[i] | f[i+1]<<8 | f[i+2]<<16;
		reg += 4;
		REG(reg, 0) = f[i+3] | f[i+4]<<8 | f[i+5]<<16 | f[i+6]<<24;
		reg += 4;
	}
	for(; reg < end; reg += 4)
		REG(reg, 0) = 0;
	HDMI(c, ramcfg) |= 1 << (Audioinfo - 0x80);
}

/*
 * The MAI set for a rate: reset, its sample divider, two channels whole
 * and aligned, PCM at that rate; the channel map and the packet layout;
 * N and CTS; the InfoFrame. As vc4_hdmi's startup and prepare do it.
 */
static void
prepare(Ctlr *c, int rate)
{
	int code, iec;
	uvlong cts;
	Port *p;

	p = c->p;
	code = ratecode(rate, &iec);
	if(code < 0)
		error("audio: HDMI plays at 32000, 44100 or 48000 Hz");
	HD(c, maictl) = Mreset | Mflush | Mdlate | Merrore | Merrorf;
	if(p->vc5 && !p->vc6)	/* the PHY's random generator on, as vc4_hdmi's startup has it (vc5_hdmi_phy_rng_enable) */
		REG(p->phy, Phypowerdown) &= ~Rndgenpwrdn;
	c->smp = maismp(c->hsm, rate);
	HD(c, maismp) = c->smp;
	HD(c, maictl) = (2 << Mchnum) | Mwholsmp | Mchalign | Menable;
	HD(c, maifmt) = (code << Frate) | Fpcm;
	HD(c, maithr) = p->thr;
	HDMI(c, maiconfig) = Cbitrev | Cfmtrev | 3;	/* channels 0 and 1 */
	HDMI(c, chanmap) = 0 | 1 << p->mapshift;	/* each to itself */
	HDMI(c, audiopacket) = Pzeroflat | Pzeroinactive | (8 << Pbframe) | 3;
	c->n = 128 * rate / 1000;
	cts = (uvlong)c->pixel * c->n / (128 * (uvlong)rate);
	c->cts = cts;
	/*
	 * The pair changes together: the sink is not sent the new N with
	 * the old CTS, a clock it would chase, while they are written.
	 */
	HDMI(c, crpcfg) = Crpdisable | Extcts | c->n;
	HDMI(c, cts0) = c->cts;
	HDMI(c, cts1) = c->cts;
	HDMI(c, crpcfg) = Extcts | c->n;
	infoframe(c);
	setstatus(c, iec);
}

/* the end of a buffer: audiopwm.c's, with this file's silence */
static void
audiointr(void *a)
{
	Ctlr *c;
	int done;

	c = a;
	c->played++;
	ilock(&c->rlk);
	switch(ringplayed(&c->rg)){
	case Rplay:
		break;
	case Rmove:
		memmove(c->buf[(c->rg.pbuf + 1) % Nbuf], c->buf[c->rg.pbuf], c->woff * sizeof(u32int));
		ringmove(&c->rg);
		/* fall through */
	case Rsilence:
		fillsilence(c, c->buf[c->rg.pbuf]);
		if(c->open && c->sounding)
			c->underruns++;
		break;
	}
	/*
	 * And the buffer just played, silenced now, while the engine is
	 * three buffers from it. Silenced only when it is reached, as
	 * above, it was being read as it was cleared: the first of it
	 * played what it held from last time round, and a tone stopped
	 * by a close (tone(1) closes as its sine ends) was followed by
	 * three clicks, one a buffer, on an HDMI TV. A writer still in it
	 * (it filled a buffer as the engine played it) keeps it.
	 */
	done = (c->rg.pbuf + Nbuf - 1) % Nbuf;
	if(done != c->rg.writing && !c->rg.full[done])
		fillsilence(c, c->buf[done]);
	iunlock(&c->rlk);
	wakeup(&c->r);
}

static void
ring(Ctlr *c)
{
	int i;

	for(i = 0; i < Nbuf; i++){
		fillsilence(c, c->buf[i]);
#ifdef DMA40
		c->cb[i].ti = Tinten | Tiwaitresp | Tidestdreq | (c->p->dreq << Tipermap);
		c->cb[i].src = (u32int)PADDR(c->buf[i]);
		c->cb[i].srci = (u32int)((uvlong)PADDR(c->buf[i]) >> 32) | Iinc;
		c->cb[i].dst = (u32int)c->p->maibus;
		c->cb[i].dsti = (u32int)(c->p->maibus >> 32);
		c->cb[i].len = c->frames * 2 * 4;
		c->cb[i].next = (u32int)(PADDR(&c->cb[(i+1) % Nbuf]) >> 5);
		c->cb[i].pad = 0;
#else
		c->cb[i].ti = Tinten | Tiwaitresp | Tidestdreq | Tisrcinc | (c->p->dreq << Tipermap);
		c->cb[i].src = BUSADDR(PADDR(c->buf[i]));
		c->cb[i].dst = c->p->maibus;
		c->cb[i].len = c->frames * 2 * 4;
		c->cb[i].stride = 0;
		c->cb[i].next = BUSADDR(PADDR(&c->cb[(i+1) % Nbuf]));
#endif
	}
	cachedwbse(c->cb, Nbuf * sizeof(Cb));
	ringreset(&c->rg);
	c->woff = 0;
}

/* "buf n": the buffer as a share of Maxframes, in whole blocks, one at least */
static int
framesfor(ulong pct)
{
	int f;

	f = Maxframes * pct / 100 / Csblock * Csblock;
	if(f < Csblock)
		f = Csblock;
	if(f > Maxframes)
		f = Maxframes;
	return f;
}

static void
setframes(Ctlr *c, int frames)
{
	int i;

	if(frames == c->frames)
		return;
	for(i = 0; i < Nbuf; i++)
		if(c->rg.full[i] || c->woff != 0)
			error("audio: sound is queued; set buf before writing");
	if(c->running)
		dmastop(c->p->dmachan);
	c->frames = frames;
	c->rg.ahead = frames <= Lowlat ? 1 : Nbuf - 1;
	if(c->running){
		ring(c);
		dmastart(c->p->dmachan, c->cb);
	}
}

/*
 * Up: refused, with the reason, where the firmware drove the sink as
 * DVI or the clocks cannot be read. It stays up after the last close,
 * playing silence, as the jack does: a sink that loses its audio stream
 * mutes, and some take seconds to unmute for the next sound.
 */
static void
start(Ctlr *c)
{
	int i;

	if(c->running)
		return;
	if((HDMI(c, sched) & Modehdmi) == 0)
		error("audio: the firmware drives this port's sink as DVI, or drives none; DVI has no sound (hdmi_drive=2 in config.txt)");
	c->hsm = maiclockhz(c);
	if(c->hsm == 0)
		error("audio: the HDMI audio clock cannot be read");
	c->pixel = pixelhz(c);
	if(c->pixel == 0)
		error("audio: the HDMI pixel clock cannot be found");
	if(c->cb == nil){
		c->cb = dmaalloc(Nbuf * sizeof(Cb), 32);
		for(i = 0; i < Nbuf; i++)
			c->buf[i] = dmaalloc(Bufbytes, 32);
		c->quiet = malloc(Csblock * 2 * sizeof(u32int));
		if(c->cb == nil || c->buf[0] == nil || c->buf[Nbuf-1] == nil || c->quiet == nil)
			error(Enomem);
	}
	prepare(c, c->av.out.rate);
	ring(c);
	if(dmaenable(c->p->dmachan, audiointr, c, c->p->name) < 0)
		error("audio: no DMA channel");
	dmastart(c->p->dmachan, c->cb);
	c->running = 1;
}

static void
hdmiinit(Ctlr *c, Port *p)
{
	c->p = p;
#ifdef DMA40
	/* the D0 stepping moved MAI_THR's fields (vc4_regs.h's VC6_D_HD_MAI_THR) */
	if(socd0())
		p->thr = 0x10<<23 | 0x10<<15 | 0x1c<<7 | 0x1c;
#endif
	audio_info_init(&c->av);
	c->frames = Maxframes;
	c->rg.ahead = Nbuf - 1;
	c->av.out.buf = 100;
	c->av.out.rate = 44100;
	c->av.out.chan = 2;
	c->av.out.bits = 16;
	c->pixfrom = "-";
}

static void
hdmiopen(Ctlr *c, int omode)
{
	if(omode == OREAD || omode == ORDWR)
		error("audio: HDMI has no input");
	qlock(&c->lk);
	if(waserror()){
		qunlock(&c->lk);
		nexterror();
	}
	if(c->open)
		error(Einuse);
	start(c);
	c->sounding = 0;
	c->npart = 0;
	c->open = 1;
	poperror();
	qunlock(&c->lk);
}

static void
hdmiclose(Ctlr *c)
{
	qlock(&c->lk);
	c->open = 0;
	c->sounding = 0;
	c->npart = 0;		/* half a frame at the end is not played */
	/* the last buffer, part written: the rest silence, and played */
	if(c->woff != 0){
		u32int *b;
		int f;

		b = c->buf[c->rg.wbuf];
		for(; c->woff < c->frames * 2; c->woff += 2){
			f = (c->woff / 2) % Csblock;
			b[c->woff] = c->quiet[2*f];
			b[c->woff+1] = c->quiet[2*f+1];
		}
		cachedwbse(b, c->frames * 2 * 4);
		ilock(&c->rlk);
		ringfilled(&c->rg);
		iunlock(&c->rlk);
		c->woff = 0;
	}
	if(c->frames != Maxframes && !waserror()){
		c->woff = 0;
		memset(c->rg.full, 0, sizeof c->rg.full);
		c->rg.writing = -1;
		c->rg.parked = 0;
		setframes(c, Maxframes);
		c->av.out.buf = 100;
		poperror();
	}
	qunlock(&c->lk);
}

static int
roomfor(void *a)
{
	return ringroom(&((Ctlr*)a)->rg);
}

/* a sample at a channel's gain (0 to Audio_Max_Val) */
static int
gain(int s, int g)
{
	return (long)s * g / Audio_Max_Val;
}

static long
hdmiwrite(Ctlr *c, void *va, long count)
{
	uchar *p;
	long n, ba;
	int l, r, bits, chans, lg, rg, f;
	u32int *b;

	/* a new rate: the sink is still locking to it (hdmictl) */
	while((long)(c->settle - MACHP(0)->ticks) > 0)
		tsleep(&up->sleep, return0, 0, TK2MS(c->settle - MACHP(0)->ticks) + 1);
	qlock(&c->lk);
	if(waserror()){
		ilock(&c->rlk);
		ringpark(&c->rg);
		iunlock(&c->rlk);
		qunlock(&c->lk);
		nexterror();
	}
	if(!c->open)
		error(Eperm);
	bits = c->av.out.bits;
	chans = c->av.out.chan;
	lg = c->av.out.left;
	rg = c->av.out.right;
	ba = bits * chans / Bits_Per_Byte;
	p = va;
	ilock(&c->rlk);
	ringunpark(&c->rg);
	iunlock(&c->rlk);
	/*
	 * A write need not be whole frames. It was refused if it was
	 * not, and sound from a network connection -- cat from a TCP
	 * stream, whose reads are what arrived -- stopped at the first
	 * write with a frame cut in two. The part of a frame a write
	 * ends with is kept, and the next write finishes it.
	 */
	for(n = 0; n < count; n++){
		c->part[c->npart++] = p[n];
		if(c->npart < ba)
			continue;
		c->npart = 0;
		if(c->woff == 0){
			ringbegin(&c->rg);
			while(!roomfor(c))
				sleep(&c->r, roomfor, c);
			ilock(&c->rlk);
			ringwriting(&c->rg);
			iunlock(&c->rlk);
		}
		if(bits == 16){
			l = (short)(c->part[0] | (c->part[1] << 8));
			r = chans == 2? (short)(c->part[2] | (c->part[3] << 8)) : l;
		}else{
			l = ((int)c->part[0] - 128) << 8;
			r = chans == 2? ((int)c->part[1] - 128) << 8 : l;
		}
		b = c->buf[c->rg.wbuf];
		f = (c->woff / 2) % Csblock;
		b[c->woff++] = subframe(c, gain(l, lg), 0, f);
		b[c->woff++] = subframe(c, gain(r, rg), 1, f);
		if(c->woff >= c->frames * 2){
			cachedwbse(b, c->frames * 2 * 4);
			ilock(&c->rlk);
			ringfilled(&c->rg);
			iunlock(&c->rlk);
			c->woff = 0;
			c->sounding = 1;
		}
	}
	ilock(&c->rlk);
	ringpark(&c->rg);
	iunlock(&c->rlk);
	poperror();
	qunlock(&c->lk);
	return count;
}

static long
hdmictl(Ctlr *c, void *va, long count)
{
	Audio_t tmp;
	int iec;

	tmp = c->av;
	tmp.in.flags = 0;
	tmp.out.flags = 0;
	if(!audioparse(va, count, &tmp))
		error(Ebadarg);
	/*
	 * A verb with no "in" or "out" sets both (audioparse), and was
	 * refused here for the input it named: "rate 48000 chans 2 bits
	 * 16", as tone(1) writes it, changed nothing, and the tone played
	 * at the old rate. Only a line that sets input alone is refused;
	 * the input half of one that sets both is dropped.
	 */
	if(tmp.in.flags != 0 && tmp.out.flags == 0)
		error("audio: HDMI has no input");
	tmp.in = c->av.in;
	qlock(&c->lk);
	if(waserror()){
		qunlock(&c->lk);
		nexterror();
	}
	if(tmp.out.flags & AUDIO_ENC_FLAG && tmp.out.enc != Audio_Pcm_Val)
		error("audio: PCM only");
	if(tmp.out.flags & AUDIO_BITS_FLAG && tmp.out.bits != 8 && tmp.out.bits != 16)
		error("audio: 8 or 16 bits");
	if(tmp.out.flags & AUDIO_CHAN_FLAG && tmp.out.chan != 1 && tmp.out.chan != 2)
		error("audio: 1 or 2 channels");
	if(tmp.out.flags & AUDIO_RATE_FLAG && ratecode(tmp.out.rate, &iec) < 0)
		error("audio: HDMI plays at 32000, 44100 or 48000 Hz");
	if(tmp.out.flags & AUDIO_RATE_FLAG && tmp.out.rate != c->av.out.rate && c->running){
		dmastop(c->p->dmachan);
		prepare(c, tmp.out.rate);
		/*
		 * A new rate is a new stream to the sink, which mutes while it
		 * locks to it: sound written at once was played into that, and
		 * a tone after a change from 44.1 to 48 kHz began and ended
		 * garbled on an HDMI TV where the same tone at an unchanged
		 * rate was clean. Silence for a moment first (hdmiwrite).
		 */
		c->settle = MACHP(0)->ticks + Settlems * HZ / 1000;
		ring(c);
		dmastart(c->p->dmachan, c->cb);
	}
	if(tmp.out.flags & AUDIO_BUF_FLAG)
		setframes(c, framesfor(tmp.out.buf));
	if(tmp.out.bits != c->av.out.bits || tmp.out.chan != c->av.out.chan)
		c->npart = 0;		/* a frame begun in the old size is not one in the new */
	tmp.out.flags = 0;
	c->av = tmp;
	poperror();
	qunlock(&c->lk);
	return count;
}

/*
 * An HDMI port's audiostat: the jack's line, then what HDMI adds -- the
 * mode the firmware drove the sink in, the two clocks this file read
 * (and where the pixel clock came from) and the N and CTS it sent from
 * them, MAI_SMP, and the MAI's own state (its control register: bit 10
 * empty, 11 full, 1 and 2 its error flags).
 */
static char*
hdmistatus(Ctlr *c, char *buf, char *e)
{
	char *mode;
	u32int mai;

	/*
	 * The registers only once the engine is up, which open checked
	 * could be: under QEMU, which models no HDMI block, a read of
	 * one may fault, and reading audiostat must not.
	 */
	mode = "-";
	mai = 0;
	if(c->running){
		mode = (HDMI(c, sched) & Modehdmi)? "hdmi" : "dvi";
		mai = HD(c, maictl);
	}
	buf = seprint(buf, e, "engine %s open %d mode %s rate %lud chans %lud bits %lud frames %d ahead %d played %lud underruns %lud hsm %lud pixel %lud from %s n %d cts %lud smp %#ux mai %#ux\n",
		c->running? "running" : "idle", c->open, mode,
		c->av.out.rate, c->av.out.chan, c->av.out.bits,
		c->frames, c->rg.ahead, c->played, c->underruns,
		c->hsm, c->pixel, c->pixfrom, c->n, c->cts, c->smp, mai);
	/* the registers as they stand, for comparing with what prepare wrote */
	if(c->running){
		Port *p;
		uintptr pk;

		p = c->p;
		pk = p->ram + Packetstride * (Audioinfo - 0x80);
		buf = seprint(buf, e, "regs sched %#ux crp %#ux cts %#ux %#ux packet %#ux ramcfg %#ux ramstatus %#ux maiconfig %#ux chanmap %#ux fmt %#ux thr %#ux smp %#ux",
			HDMI(c, sched), HDMI(c, crpcfg), HDMI(c, cts0), HDMI(c, cts1), HDMI(c, audiopacket),
			HDMI(c, ramcfg), HDMI(c, ramstatus), HDMI(c, maiconfig), HDMI(c, chanmap),
			HD(c, maifmt), HD(c, maithr), HD(c, maismp));
		if(p->vc6)
			buf = seprint(buf, e, " dvp %#ux dma %#ux", REG(DVPREGS, Dvpmisc), dmawhere(p->dmachan));
		else if(p->vc5)
			buf = seprint(buf, e, " dvp %#ux phypd %#ux", REG(DVPREGS, Dvpmisc), REG(p->phy, Phypowerdown));
		buf = seprint(buf, e, " infoframe %#ux %#ux %#ux %#ux\n", REG(pk, 0), REG(pk, 4), REG(pk, 8), REG(pk, 12));
	}
	return buf;
}

/*
 * Each port as an output. audio.h's functions name no output, so each
 * port has its own, which name its controller.
 */
#define OUTPUT(out, i) \
static void out##init(void){ hdmiinit(&ctlrs[i], &ports[i]); } \
static void out##open(Chan *c, int omode){ USED(c); hdmiopen(&ctlrs[i], omode); } \
static long out##read(Chan *c, void *va, long n, vlong o){ USED(c); USED(va); USED(n); USED(o); error("audio: HDMI has no input"); return 0; } \
static long out##write(Chan *c, void *va, long n, vlong o){ USED(c); USED(o); return hdmiwrite(&ctlrs[i], va, n); } \
static long out##ctl(Chan *c, void *va, long n, vlong o){ USED(c); USED(o); return hdmictl(&ctlrs[i], va, n); } \
static void out##close(Chan *c){ USED(c); hdmiclose(&ctlrs[i]); } \
static char* out##status(char *b, char *e){ return hdmistatus(&ctlrs[i], b, e); } \
static Audio_t* out##dev(void){ return &ctlrs[i].av; } \
Audioout out = { \
	.name = "hdmi", .init = out##init, .open = out##open, .read = out##read, \
	.write = out##write, .ctl = out##ctl, .close = out##close, \
	.status = out##status, .dev = out##dev, \
};

#ifdef DMA40
OUTPUT(audiohdmi0out, 0)	/* the BCM2712's two: os/bcm2712/audioout.c */
OUTPUT(audiohdmi1out, 1)
#else
OUTPUT(audiohdmiout, 0)		/* the BCM2835 family's: os/bcm2837/audioout.c */
OUTPUT(audiohdmi0out, 1)	/* the BCM2711's two: os/bcm2711/audioout.c */
OUTPUT(audiohdmi1out, 2)
#endif
