/*
 * Common USB definitions.
 *
 * IMPORTED VERBATIM from Plan 9 4th edition, sys/src/9/port/usb.h, via the
 * 0intro/plan9 mirror, which carries a repo-root LICENSE reading
 * "Copyright 2021 Plan 9 Foundation" with the full MIT text. Nokia
 * transferred Plan 9 copyright to the Foundation in 2021 and it
 * relicensed editions 1-4 under MIT; this tree's LICENSE already
 * credits the Plan 9 Foundation.
 *
 * Taken from Plan 9 directly and NOT through any third-party Raspberry
 * Pi fork. A line-level study (INFR-404) found those forks are
 * 96-99.8% verbatim Plan 9 on exactly these files, so the fork adds
 * nothing but a licensing question -- what is original to them is the
 * Inferno kernel glue, which os/arm64 and os/bcm2837 already provide
 * for AArch64.
 *
 * Compiled against this kernel's headers with ONE error, a header
 * path. That is not luck: these are native-kernel sources in the same
 * Plan 9 C dialect os/port is written in, and because InferNode is
 * LP64 with ulong the width of a pointer, upstream's "ulong holds a
 * pointer" convention is correct here by construction rather than
 * broken.
 */
/*
 * common USB definitions.
 */

/*
 * Supplied here rather than imported: HOWMANY and BUSUNKNOWN come from
 * Plan 9 headers this kernel does not have (BUSUNKNOWN is a PCI bus
 * address, and there is no PCI on a BCM2837 -- the value only ever
 * means "not a PCI device").
 */
#ifndef HOWMANY
#define HOWMANY(x, y)	(((x)+((y)-1))/(y))
#endif
#ifndef BUSUNKNOWN
#define BUSUNKNOWN	(-1)
#endif
#define dprint		if(debug)print
#define ddprint		if(debug>1)print
#define deprint		if(debug || ep->debug)print
#define ddeprint	if(debug>1 || ep->debug>1)print

#define	GET2(p)		((((p)[1]&0xFF)<<8)|((p)[0]&0xFF))
#define	PUT2(p,v)	{((p)[0] = (v)); ((p)[1] = (v)>>8);}

typedef struct Udev Udev;	/* USB device */
typedef struct Ep Ep;		/* Endpoint */
typedef struct Hci Hci;		/* Host Controller Interface */
typedef struct Hciimpl Hciimpl;	/* Link to the controller impl. */

enum
{
	/* fundamental constants */
	Ndeveps	= 16,		/* max nb. of endpoints per device */

	/* tunable parameters */
	Nhcis	= 16,		/* max nb. of HCIs */
	Neps	= 128,		/* max nb. of endpoints */
	Maxctllen = 32*1024, /* max allowed sized for ctl. xfers; see Maxdevconf */
	Xfertmout = 2000,	/* default request time out (ms) */

	/* transfer types. keep this order */
	Tnone = 0,		/* no tranfer type configured */
	Tctl,			/* wr req + rd/wr data + wr/rd sts */
	Tiso,			/* stream rd or wr (real time) */
	Tbulk,			/* stream rd or wr */
	Tintr,			/* msg rd or wr */
	Nttypes,		/* number of transfer types */

	Epmax	= 0xF,		/* max ep. addr */
	Devmax	= 0x7F,		/* max dev. addr */

	/* Speeds */
	Fullspeed = 0,
	Lowspeed,
	Highspeed,
	Nospeed,
	Superspeed,		/* after Nospeed: xHCI only, and the three above are indices elsewhere */

	/* request type */
	Rh2d = 0<<7,
	Rd2h = 1<<7,
	Rstd = 0<<5,
	Rclass =  1<<5,
	Rdev = 0,
	Rep = 2,
	Rother = 3,

	/* req offsets */
	Rtype	= 0,
	Rreq	= 1,
	Rvalue	= 2,
	Rindex	= 4,
	Rcount	= 6,
	Rsetuplen = 8,

	/* standard requests */
	Rgetstatus	= 0,
	Rclearfeature	= 1,
	Rsetfeature	= 3,
	Rsetaddr	= 5,
	Rgetdesc	= 6,

	/* device states */
	Dconfig	 = 0,		/* configuration in progress */
	Denabled,		/* address assigned */
	Ddetach,		/* device is detached */
	Dreset,			/* its port is being reset */

	/* (root) Hub reply to port status (reported to usbd) */
	HPpresent	= 0x1,
	HPenable	= 0x2,
	HPsuspend	= 0x4,
	HPovercurrent	= 0x8,
	HPreset		= 0x10,
	HPpower		= 0x100,
	HPslow		= 0x200,
	HPhigh		= 0x400,
	HPsuper		= 0x800,	/* this tree's: an xHCI root port at SuperSpeed (a real hub's bit 11 is test mode) */
	HPstatuschg	= 0x10000,
	HPchange	= 0x20000,
};

/*
 * Services provided by the driver.
 * epopen allocates hardware structures to prepare the endpoint
 * for I/O. This happens when the user opens the data file.
 * epclose releases them. This happens when the data file is closed.
 * epwrite tries to write the given bytes, waiting until all of them
 * have been written (or failed) before returning; but not for Iso.
 * epread does the same for reading.
 * It can be assumed that endpoints are DMEXCL but concurrent
 * read/writes may be issued and the controller must take care.
 * For control endpoints, device-to-host requests must be followed by
 * a read of the expected length if needed.
 * The port requests are called when usbd issues commands for root
 * hubs. Port status must return bits as a hub request would do.
 * Toggle handling and other details are left for the controller driver
 * to avoid mixing too much the controller and the comon device.
 * While an endpoint is closed, its toggles are saved in the Ep struct.
 */
struct Hciimpl
{
	void	*aux;				/* for controller info */
	void	(*init)(Hci*);			/* init. controller */
	void	(*dump)(Hci*);			/* debug */
	void	(*interrupt)(Ureg*, void*);	/* service interrupt */
	void	(*epopen)(Ep*);			/* prepare ep. for I/O */
	void	(*epclose)(Ep*);		/* terminate I/O on ep. */
	long	(*epread)(Ep*,void*,long);	/* transmit data for ep */
	long	(*epwrite)(Ep*,void*,long);	/* receive data for ep */
	char*	(*seprintep)(char*,char*,Ep*);	/* debug */
	int	(*portenable)(Hci*, int, int);	/* enable/disable port */
	int	(*portreset)(Hci*, int, int);	/* set/clear port reset */
	int	(*portstatus)(Hci*, int);	/* get port status */
	void	(*shutdown)(Hci*);		/* shutdown for reboot */
	void	(*debug)(Hci*, int);		/* set/clear debug flag */
};

struct Hci
{
	/*
	 * De-anonymized. Upstream writes "ISAConf;" and "Hciimpl;" --
	 * Plan 9 C anonymous struct members, which clang does not accept
	 * (no -fplan9-extensions in any clang on this host, and
	 * -fms-extensions only gets part way). os/port is de-anonymized by
	 * hand throughout and these follow it.
	 *
	 * ISAConf is the PC ISA bus configuration struct and does not exist
	 * in this kernel -- there is no ISA bus on a BCM2837. Only three of
	 * its fields are ever touched, so they are spelled out rather than
	 * dragging in a struct that describes hardware this machine does
	 * not have.
	 *
	 * Hciimpl's members are FLATTENED rather than named, so that every
	 * "hp->init", "hp->aux" and so on in devusb.c and usbdwc.c keeps
	 * working untouched. Naming it would have meant editing thirty-odd
	 * call sites across two files we want to stay diffable against
	 * Plan 9.
	 */
	char*	type;				/* controller name, e.g. "dwcotg" */
	uintptr	port;				/* register base */
	int	irq;

	int	tbdf;				/* type+busno+devno+funcno */
	int	ctlrno;				/* controller number */
	int	nports;				/* number of ports in hub */
	int	highspeed;

	/* Hciimpl, flattened */
	void	*aux;				/* for controller info */
	void	(*init)(Hci*);			/* init. controller */
	void	(*dump)(Hci*);			/* debug */
	void	(*interrupt)(Ureg*, void*);	/* service interrupt */
	void	(*epopen)(Ep*);			/* prepare ep. for I/O */
	void	(*epclose)(Ep*);		/* terminate I/O on ep. */
	long	(*epread)(Ep*,void*,long);	/* transmit data for ep */
	long	(*epwrite)(Ep*,void*,long);	/* receive data for ep */
	char*	(*seprintep)(char*,char*,Ep*);	/* debug */
	int	(*portenable)(Hci*, int, int);	/* enable/disable port */
	int	(*portreset)(Hci*, int, int);	/* set/clear port reset */
	int	(*portstatus)(Hci*, int);	/* get port status */
	void	(*shutdown)(Hci*);		/* shutdown for reboot */
	void	(*debug)(Hci*, int);		/* set/clear debug flag */

	/*
	 * Not Plan 9's: what an xHCI controller needs and the others do
	 * not, so nil for the others. An xHC keeps state per DEVICE (a
	 * slot) and must be told a device is a hub before it will address
	 * anything behind it.
	 */
	void	(*devclose)(Udev*);		/* the device's last endpoint has gone */
	void	(*epstop)(Ep*);			/* the device is detached: abort what is pending on ep, so its reader wakes */
	void	(*hubupdate)(Ep*);		/* ep0 of a device whose nports, ttt or mtt were just set */
};

/*
 * USB endpoint.
 * All endpoints are kept in a global array. The first
 * block of fields is constant after endpoint creation.
 * The rest is configuration information given to all controllers.
 * The first endpoint for a device (known as ep0) represents the
 * device and is used to configure it and create other endpoints.
 * Its QLock also protects per-device data in dev.
 * See Hciimpl for clues regarding how this is used by controllers.
 */
struct Ep
{
	Ref	r;		/* one per fid (and per dev ep for ep0s) */

	/* const once inited. */
	int	idx;		/* index in global eps array */
	int	nb;		/* endpoint number in device */
	Hci*	hp;		/* HCI it belongs to */
	Udev*	dev;		/* device for the endpoint */
	Ep*	ep0;		/* control endpoint for its device */

	QLock	ql;		/* protect fields below */
	char*	name;		/* for ep file names at #u/ */
	int	inuse;		/* endpoint is open */
	int	mode;		/* OREAD, OWRITE, or ORDWR */
	int	clrhalt;	/* true if halt was cleared on ep. */
	int	debug;		/* per endpoint debug flag */
	int	nerr;		/* consecutive transfer errors, for reporting */
	char*	info;		/* for humans to read */
	long	maxpkt;		/* maximum packet size */
	int	ttype;		/* tranfer type */
	ulong	load;		/* in µs, for a fransfer of maxpkt bytes */
	void*	aux;		/* for controller specific info */
	int	rhrepl;		/* fake root hub replies */
	int	toggle[2];	/* saved toggles (while ep is not in use) */
	long	pollival;		/* poll interval ([µ]frames; intr/iso) */
	long	hz;		/* poll frequency (iso) */
	long	samplesz;	/* sample size (iso) */
	int	ntds;		/* nb. of Tds per µframe */
	int	tmout;		/* 0 or timeout for transfers (ms) */
	int	singleshot;	/* bulk: whole transfers in one channel op */
};

/*
 * Per-device configuration and cached list of endpoints.
 * eps[0]->QLock protects it.
 */
struct Udev
{
	int	nb;		/* USB device number */
	int	uid;		/* this device and no other: numbers are used again, this is not (devusb's views) */
	int	state;		/* state for the device */
	int	ishub;		/* hubs can allocate devices */
	int	isroot;		/* is a root hub */
	int	speed;		/* Full/Low/High/No -speed */
	int	hub;		/* dev number for the parent hub */
	int	port;		/* port number in the parent hub */
	Ep*	eps[Ndeveps];	/* end points for this device (cached) */

	/*
	 * Where the device is, as an xHC's slot context wants it said
	 * (9front's fields and arithmetic; set at newdev, and harmless to
	 * a controller that addresses devices by number). A Udev is never
	 * freed, so tthub cannot dangle; the slot behind its aux can have
	 * gone, and usbxhci.c checks.
	 */
	int	addr;		/* the address the CONTROLLER gave it, if it is one that does */
	int	depth;		/* hubs between it and the root port; -1 for a root hub */
	int	rootport;	/* the root hub port it is below */
	int	routestr;	/* route string: 4 bits of port number per tier */
	int	nports;		/* if a hub: downstream ports ("hub N" ctl) */
	int	ttt;		/* if a high-speed hub: TT think time */
	int	mtt;		/* ...and whether it has a TT per port */
	Udev*	tthub;		/* low/full speed: the high-speed hub whose TT serves it */
	int	ttport;		/* ...and the port on that hub */
	void*	aux;		/* the controller's */
};

void	addhcitype(char *type, int (*reset)(Hci*));

extern char *usbmodename[];

extern char *seprintdata(char*,char*,uchar*,int);
