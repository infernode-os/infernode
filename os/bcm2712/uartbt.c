/*
 * The Bluetooth half of the radio, on the SoC's Broadcom UART, a 16550
 * with its registers a word apart and a 96MHz clock (Linux's
 * bcm2712-rpi-5-b.dts). It is #H's hci0 (devhci.c, #1330), not a
 * serial port: it is not in #t's table (../bcm/uart.c names
 * pl011physuart, which this board has none of: stubs.c), and the
 * table below gives it to #H.
 */
#include "u.h"
#include "../port/lib.h"
#include "mem.h"
#include "dat.h"
#include "io.h"
#include "fns.h"
#include "board.h"
#include "../port/error.h"
#include "../port/uart.h"
#include "../port/hci.h"

extern PhysUart btphysuart;

#define R(r)	(*(volatile u32int*)(uintptr)(0x107D50C000ULL + 4*(r)))

enum
{
	Clock	= 96000000,
	IRQbt	= IRQspi + 276,

	Rbr	= 0,
	Thr	= 0,
	Dll	= 0,
	Ier	= 1,
	Dlm	= 1,
	Iir	= 2,
	Fcr	= 2,
	Lcr	= 3,
	Mcr	= 4,
	Lsr	= 5,
	Usr	= 31,		/* DesignWare's status: reading it ends a busy detect */

	Iidmask	= 0xF,
	Iidbusy	= 0x7,		/* an LCR write while the UART was busy */
	Iidtimeout= 0xC,	/* received data sat in the FIFO unread */

	Irx	= 1<<0,
	Itx	= 1<<1,
	Ils	= 1<<2,

	Fifoen	= 1<<0,
	Fiforst	= 3<<1,
	Fifotrig= 2<<6,		/* interrupt at half full */

	Dlab	= 1<<7,
	Brk	= 1<<6,
	Pen	= 1<<3,
	Eps	= 1<<4,
	Stb	= 1<<2,

	Dtr	= 1<<0,
	Rts	= 1<<1,
	Out2	= 1<<3,
	Afe	= 1<<5,		/* RTS and CTS by the hardware */

	Ldr	= 1<<0,
	Oe	= 1<<1,
	Pe	= 1<<2,
	Fe	= 1<<3,
	Bi	= 1<<4,
	Thre	= 1<<5,

	Fifosize= 16,
	Txspin	= 1000000,
};

static Uart btuart = {
	.name	= "uart0",
	.freq	= Clock,
	.baud	= 115200,
	.bits	= 8,
	.stop	= 1,
	.parity	= 'n',
	.phys	= &btphysuart,
};

static ulong nintr, nrx, ntx, nbusy, nbogus;

static int	baud(Uart*, int);

/*
 * The line control register, written until it holds. This is a
 * DesignWare UART: a write to LCR while it is receiving is ignored and
 * raises a busy-detect interrupt instead, which only a read of USR
 * ends (Linux's 8250_dw.c, dw8250_check_lcr). Ignored, the divisor's
 * writes that follow land in THR and IER; unread, the interrupt is
 * taken again for ever and the core runs nothing else. Both happened
 * when #H's data was opened while the controller was still answering
 * a command sent before the last close.
 */
static void
lcr(u32int v)
{
	int i;

	for(i = 0; i < 1000; i++){
		R(Lcr) = v;
		coherence();
		if((R(Lcr) & 0xFF) == (v & 0xFF))
			return;
		R(Fcr) = Fifoen | Fiforst | Fifotrig;
		(void)R(Rbr);
		(void)R(Usr);
	}
	iprint("uartbt: LCR %#ux would not take\n", v);
}

static Uart*
pnp(void)
{
	return &btuart;
}

static void
rxhold(Uart *uart, int on)
{
	ilock(&uart->tlock);
	uart->rxheld = on;
	if(on){
		uart->nhold++;
		R(Ier) &= ~(u32int)(Irx|Ils);
	}else
		R(Ier) |= Irx|Ils;
	coherence();
	iunlock(&uart->tlock);
}

static void
kick(Uart *uart)
{
	int i;

	coherence();
	if(R(Lsr) & Thre){
		for(i = 0; i < Fifosize; i++){
			if(uart->op >= uart->oe && uartstageoutput(uart) == 0){
				R(Ier) &= ~(u32int)Itx;
				coherence();
				return;
			}
			R(Thr) = *(uart->op++);
			ntx++;
		}
	}
	R(Ier) |= Itx;
	coherence();
}

static void
interrupt(Ureg*, void *arg)
{
	Uart *uart;
	u32int l, iir;

	uart = arg;
	nintr++;
	iir = R(Iir) & Iidmask;
	if(iir == Iidbusy){
		(void)R(Usr);
		nbusy++;
	}else if(iir == Iidtimeout && (R(Lsr) & (Ldr|Bi)) == 0){
		/*
		 * A receive timeout with nothing to receive. This UART
		 * (DesignWare) gets into it when its FIFO is reset as a
		 * character arrives -- enable() does that, and #H's data
		 * opened again just after a close with the controller's
		 * answer on its way does it every few dozen times -- and
		 * only a read of RBR ends it. Unread, the interrupt is
		 * taken again at once for ever: a million a second, the
		 * core that takes it never returns to its process, and the
		 * Dis programs waiting on that process wait for good
		 * (#1368). Linux's 8250_dw reads RBR for the same reason.
		 */
		(void)R(Rbr);
		nbogus++;
	}
	for(;;){
		l = R(Lsr);
		if((l & Ldr) == 0)
			break;
		if(uart->modem && !uartroom(uart)){
			rxhold(uart, 1);
			break;
		}
		if(l & Fe)
			uart->ferr++;
		if(l & Pe)
			uart->perr++;
		if(l & Oe)
			uart->oerr++;
		nrx++;
		uartrecv(uart, R(Rbr) & 0xFF);
	}
	if(l & Thre)
		uartkick(uart);
	coherence();
}

static void
enable(Uart *uart, int ie)
{
	static int linked;

	btpins();
	R(Ier) = 0;
	R(Fcr) = Fifoen | Fiforst | Fifotrig;
	lcr(3);				/* 8 bits, no parity, one stop */
	R(Mcr) = Dtr | Rts | Out2 | (uart->modem ? Afe : 0);
	baud(uart, uart->baud);
	uart->rxheld = 0;
	if(ie){
		if(!linked){
			linked = 1;
			intrenable(IRQbt, interrupt, uart, 0, uart->name);
		}
		R(Ier) = Irx | Ils;
	}
	coherence();
}

static void
disable(Uart*)
{
	R(Ier) = 0;
	coherence();
}

static void
dobreak(Uart*, int ms)
{
	lcr(R(Lcr) | Brk);
	microdelay(ms*1000);
	lcr(R(Lcr) & ~(u32int)Brk);
}

static int
baud(Uart *uart, int n)
{
	u32int d, l;

	if(n <= 0)
		return -1;
	d = (Clock + 8*n) / (16*n);
	if(d == 0 || d > 0xFFFF)
		return -1;
	l = R(Lcr) & ~(u32int)Dlab;
	lcr(l | Dlab);
	R(Dll) = d & 0xFF;
	R(Dlm) = d >> 8;
	lcr(l);
	coherence();
	uart->baud = n;
	return 0;
}

static int
bits(Uart *uart, int n)
{
	if(n < 5 || n > 8)
		return -1;
	lcr((R(Lcr) & ~(u32int)3) | (n - 5));
	uart->bits = n;
	return 0;
}

static int
stop(Uart *uart, int n)
{
	if(n != 1 && n != 2)
		return -1;
	if(n == 2)
		lcr(R(Lcr) | Stb);
	else
		lcr(R(Lcr) & ~(u32int)Stb);
	uart->stop = n;
	return 0;
}

static int
parity(Uart *uart, int c)
{
	u32int l;

	l = R(Lcr) & ~(u32int)(Pen|Eps);
	switch(c){
	case 'n':	break;
	case 'o':	l |= Pen; break;
	case 'e':	l |= Pen|Eps; break;
	default:	return -1;
	}
	lcr(l);
	uart->parity = c;
	return 0;
}

static void
modemctl(Uart *uart, int on)
{
	uart->modem = on;
	if(on)
		R(Mcr) |= Afe;
	else
		R(Mcr) &= ~(u32int)Afe;
}

static void
rts(Uart *uart, int on)
{
	if(uart->modem)
		return;
	if(on)
		R(Mcr) |= Rts;
	else
		R(Mcr) &= ~(u32int)Rts;
}

static void
donothing(Uart*, int)
{
}

static long
status(Uart *uart, void *buf, long n, long offset)
{
	char *p;

	p = malloc(READSTR);
	if(p == nil)
		error(Enomem);
	snprint(p, READSTR,
		"b%d c%d d%d e%d l%d m%d p%c r%d s%d\n"
		"dev(%d) type(%d) framing(%d) overruns(%d) parity(%d) freq(%lud)\n"
		"lsr(0x%ux) mcr(0x%ux) ier(0x%ux) intrs(%lud) rx(%lud) tx(%lud) busy(%lud) bogus(%lud)\n",
		uart->baud, uart->hup_dcd, uart->dsr, uart->hup_dsr,
		uart->bits, uart->modem, uart->parity, uart->cts, uart->stop,
		uart->dev, uart->type, uart->ferr, uart->oerr, uart->perr, uart->freq,
		R(Lsr), R(Mcr), R(Ier), nintr, nrx, ntx, nbusy, nbogus);
	n = readstr(offset, buf, n, p);
	free(p);
	return n;
}

static void
putc(Uart*, int c)
{
	long i;

	for(i = 0; (R(Lsr) & Thre) == 0 && i < Txspin; i++)
		;
	R(Thr) = c & 0xFF;
}

static int
getc(Uart*)
{
	if((R(Lsr) & Ldr) == 0)
		return -1;
	return R(Rbr) & 0xFF;
}

PhysUart btphysuart = {
	.name		= "bcm7271",
	.pnp		= pnp,
	.enable		= enable,
	.disable	= disable,
	.kick		= kick,
	.dobreak	= dobreak,
	.baud		= baud,
	.bits		= bits,
	.stop		= stop,
	.parity		= parity,
	.modemctl	= modemctl,
	.rts		= rts,
	.dtr		= donothing,
	.fifo		= donothing,
	.status		= status,
	.getc		= getc,
	.putc		= putc,
	.rxhold		= rxhold,
};

/*
 * BT_ON (GPIO 29, radio.c), with our RTS -- the chip's CTS -- held
 * deasserted across its rising edge. A Broadcom radio samples CTS as it
 * comes out of reset, and asserted it chooses autobaud mode (Linux's
 * binding calls a board that wants that brcm,requires-autobaud-mode),
 * in which this controller answered HCI_Reset and then nothing. btpins'
 * pulse at the first open never saw it, because MCR is still at its
 * reset value then; every later cycle had RTS asserted under automatic
 * flow control. The FIFO is emptied after, of what the line carried
 * while the radio was off; the receive timeout that can leave is
 * interrupt()'s to end.
 */
static void
btuartpower(int on)
{
	u32int mcr;

	mcr = R(Mcr);
	R(Mcr) = mcr & ~(u32int)(Rts|Afe);
	coherence();
	btpower(on);
	if(on){
		microdelay(100000);	/* out of reset, as btpins waits */
		R(Fcr) = Fifoen | Fiforst | Fifotrig;
	}
	R(Mcr) = mcr;
	coherence();
}

Hcitransport hcitransports[] = {
	{ "hci0", &btphysuart, btuartpower },
	{ nil },
};
