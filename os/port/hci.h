/*
 * A board's Bluetooth controllers, for devhci.c (#H): each the UART
 * its radio hangs off, and how to switch the radio on and off.
 *
 * The board's file defines
 *
 *	Hcitransport hcitransports[] = {
 *		{ "hci0", &btphysuart, btpower },
 *		{ nil },
 *	};
 *
 * power nil: the board cannot switch it (the firmware leaves it on),
 * and ctl's "power" is refused saying so. A PhysUart named here is
 * the radio's alone: it must not be in physuart[] as well, or #t and
 * #H would drive one UART at once.
 */
typedef struct Hcitransport Hcitransport;

struct Hcitransport
{
	char*		name;
	PhysUart*	phys;
	void		(*power)(int on);
};

extern Hcitransport	hcitransports[];
