/*
 * IMPORTED from upstream Inferno (inferno-os/inferno-os), os/ip/ipv6.c.
 * The NOTICE at that tree's root states "The bulk of the tree is
 * covered by the permissive MIT licence"; this tree's LICENSE already
 * credits Vita Nuova's revisions.
 *
 * Being ported to 64-bit. No upstream os/ port has ever been LP64, and
 * os/ip is where that matters most quietly: the wire formats are all
 * uchar arrays so sizeof is exact and alignment is 1, but anything
 * holding an ADDRESS or a SEQUENCE NUMBER in a ulong is 32 bits of
 * meaning in a 64-bit word, and the arithmetic on those silently
 * changes answers rather than failing. See tests/host/iproute_test.sh.
 */
#include	"u.h"
#include	"../port/lib.h"
#include	"mem.h"
#include	"dat.h"
#include	"fns.h"
#include	"../port/error.h"

#include	"ip.h"
#include	"ipv6.h"

enum
{
	IP4HDR		= 20,		/* sizeof(Ip4hdr) */
	IP6HDR		= 40,		/* sizeof(Ip6hdr) */
	IP_HLEN4	= 0x05,		/* Header length in words */
	IP_DF		= 0x4000,	/* Don't fragment */
	IP_MF		= 0x2000,	/* More fragments */
	IP6FHDR		= 8, 		/* sizeof(Fraghdr6) */
	IP_MAX		= (32*1024),	/* Maximum Internet packet size */
};

#define IPV6CLASS(hdr) ((hdr->vcf[0]&0x0F)<<2 | (hdr->vcf[1]&0xF0)>>2)
#define BLKIPVER(xp)	(((Ip6hdr*)((xp)->rp))->vcf[0]&0xF0)
/*
 * This sleazy macro is stolen shamelessly from ip.c, see comment there.
 */
#define BKFG(xp)	((Ipfrag*)((xp)->base))

typedef struct	IP	IP;
typedef struct	Fragment4	Fragment4;
typedef struct	Fragment6	Fragment6;
typedef struct	Ipfrag	Ipfrag;

Block*		ip6reassemble(IP*, int, Block*, Ip6hdr*);
void		ipfragfree6(IP*, Fragment6*);
Fragment6*	ipfragallo6(IP*);
static Block*		procxtns(IP *ip, Block *bp, int doreasm);
int		unfraglen(Block *bp, uchar *nexthdr, int setfh);
Block*		procopts(Block *bp);

/* MIB II counters */
enum
{
	Forwarding,
	DefaultTTL,
	InReceives,
	InHdrErrors,
	InAddrErrors,
	ForwDatagrams,
	InUnknownProtos,
	InDiscards,
	InDelivers,
	OutRequests,
	OutDiscards,
	OutNoRoutes,
	ReasmTimeout,
	ReasmReqds,
	ReasmOKs,
	ReasmFails,
	FragOKs,
	FragFails,
	FragCreates,

	Nstats,
};

static char *statnames[] =
{
[Forwarding]	"Forwarding",
[DefaultTTL]	"DefaultTTL",
[InReceives]	"InReceives",
[InHdrErrors]	"InHdrErrors",
[InAddrErrors]	"InAddrErrors",
[ForwDatagrams]	"ForwDatagrams",
[InUnknownProtos]	"InUnknownProtos",
[InDiscards]	"InDiscards",
[InDelivers]	"InDelivers",
[OutRequests]	"OutRequests",
[OutDiscards]	"OutDiscards",
[OutNoRoutes]	"OutNoRoutes",
[ReasmTimeout]	"ReasmTimeout",
[ReasmReqds]	"ReasmReqds",
[ReasmOKs]	"ReasmOKs",
[ReasmFails]	"ReasmFails",
[FragOKs]	"FragOKs",
[FragFails]	"FragFails",
[FragCreates]	"FragCreates",
};

struct Fragment4
{
	Block*	blist;
	Fragment4*	next;
	ulong 	src;
	ulong 	dst;
	ushort	id;
	ulong 	age;
};

struct Fragment6
{
	Block*	blist;
	Fragment6*	next;
	uchar 	src[IPaddrlen];
	uchar 	dst[IPaddrlen];
	uint	id;
	ulong 	age;
};

struct Ipfrag
{
	ushort	foff;
	ushort	flen;
	ushort	ufl;	/* this fragment's own unfragmentable length: they need not agree */
	ushort	more;	/* its M flag */
};

enum {
	Maxfrags6	= 64,	/* fragments held for one datagram: 64K at the least MTU is 54 */
};

/* an instance of IP */
struct IP
{
	ulong		stats[Nstats];

	QLock		fraglock4;
	Fragment4*	flisthead4;
	Fragment4*	fragfree4;
	Ref		id4;

	QLock		fraglock6;
	Fragment6*	flisthead6;
	Fragment6*	fragfree6;
	Ref		id6;

	int		iprouting;	/* true if we route like a gateway */
};

int
ipoput6(Fs *f, Block *bp, int gating, int ttl, int tos, Conv *c)
{
	int tentative;
	Ipifc *ifc;
	uchar *gate, nexthdr;
	Ip6hdr *eh;
	int medialen, len, chunk, uflen, flen, seglen, lid, offset, fragoff, morefrags, blklen;
	Route *r, *sr;
	Fraghdr6 fraghdr;
	Block *xp, *nb;
	IP *ip;
	int rv = 0;

	ip = f->ip;

	/* Fill out the ip header */
	eh = (Ip6hdr*)(bp->rp);

	ip->stats[OutRequests]++;

	/* Number of uchars in data and ip header to write */
	len = blocklen(bp);
	
	tentative = iptentative(f, eh->src);
	if(tentative){
		netlog(f, Logip, "reject tx of packet with tentative src address\n");
		goto free;
	}

	if(gating){
		chunk = nhgets(eh->ploadlen);
		if(chunk > len){
			ip->stats[OutDiscards]++;
			netlog(f, Logip, "short gated packet\n");
			goto free;
		}
		if(chunk + IPV6HDR_LEN < len)
			len = chunk + IPV6HDR_LEN;
	}

	if(len >= IP_MAX){
//		print("len > IP_MAX, free\n");
		ip->stats[OutDiscards]++;
		netlog(f, Logip, "exceeded ip max size %I\n", eh->dst);
		goto free;
	}

	r = v6lookup(f, eh->dst, c);
	if(r == nil){
//		print("no route for %I, src %I free\n", eh->dst, eh->src);
		ip->stats[OutNoRoutes]++;
		netlog(f, Logip, "no interface %I\n", eh->dst);
		rv = -1;
		goto free;
	}

	ifc = r->ifc;
	if(r->type & Runi){
		gate = eh->dst;
		ifc = selfifc(f, ifc);
	}
	else
	if(r->type & Rifc)
		gate = eh->dst;
	else
	if(r->type & (Rbcast|Rmulti)) {
		gate = eh->dst;
		sr = v6lookup(f, eh->src, nil);
		if(sr != nil && (sr->type & Runi))
			ifc = sr->ifc;
	}
	else
		gate = r->v6.gate;

	if(!gating)
		eh->vcf[0] = IP_VER6;
	eh->ttl = ttl;
	if(!gating) {
		eh->vcf[0] |= (tos >> 4);
		eh->vcf[1] = (tos << 4);
	}

	if(!canrlock(&ifc->rwl)) {
		goto free;
	}

	if(waserror()){
		runlock(&ifc->rwl);
		nexterror();
	}

	if(ifc->m == nil) {
		goto raise;
	}

	/* If we dont need to fragment just send it */
	medialen = ifc->maxtu - ifc->m->hsize;
	if(len <= medialen) {
		hnputs(eh->ploadlen, len-IPV6HDR_LEN);
		ifc->m->bwrite(ifc, bp, V6, gate);
		runlock(&ifc->rwl);
		poperror();
		return 0;
	}

	if(gating) 
	if(ifc->reassemble <= 0) {

		/* v6 intermediate nodes are not supposed to fragment pkts;
		   we fragment if ifc->reassemble is turned on; an exception
		   needed for nat.
		 */

		ip->stats[OutDiscards]++;
		icmppkttoobig6(f, ifc, bp);
		netlog(f, Logip, "%I: gated pkts not fragmented\n", eh->dst);
		goto raise;
	}
		
	/* start v6 fragmentation */
	uflen = unfraglen(bp, &nexthdr, 1);
	if(uflen < 0 || uflen > medialen) {
		ip->stats[FragFails]++;
		ip->stats[OutDiscards]++;
		netlog(f, Logip, "%I: unfragmentable part too big\n", eh->dst);
		goto raise;
	}

	flen = len - uflen;
	seglen = (medialen - (uflen + IP6FHDR)) & ~7;
	if(seglen < 8) {
		ip->stats[FragFails]++;
		ip->stats[OutDiscards]++;
		netlog(f, Logip, "%I: seglen < 8\n", eh->dst);
		goto raise;
	}

	lid = incref(&ip->id6);
	fraghdr.nexthdr = nexthdr;
	fraghdr.res = 0;
	hnputl(fraghdr.id, lid);

	xp = bp;
	offset = uflen;
	while (xp != nil && offset && offset >= BLEN(xp)) {
		offset -= BLEN(xp);
		xp = xp->next;
	}
	xp->rp += offset;

	fragoff = 0; 
	morefrags = 1;

	for(; fragoff < flen; fragoff += seglen) {
		nb = allocb(uflen + IP6FHDR + seglen);

		if(fragoff + seglen >= flen) {
			seglen = flen - fragoff;
			morefrags = 0;
		}

		hnputs(eh->ploadlen, seglen+IP6FHDR);
		memmove(nb->wp, eh, uflen);
		nb->wp += uflen;

		hnputs(fraghdr.offsetRM, fragoff); // last 3 bits must be 0
		fraghdr.offsetRM[1] |= morefrags;
		memmove(nb->wp, &fraghdr, IP6FHDR);
		nb->wp += IP6FHDR;

		/* Copy data */
		chunk = seglen;
		while (chunk) {
			if(!xp) {
				ip->stats[OutDiscards]++;
				ip->stats[FragFails]++;
				freeblist(nb);
				netlog(f, Logip, "!xp: chunk in v6%d\n", chunk);
				goto raise;
			}
			blklen = chunk;
			if(BLEN(xp) < chunk)
				blklen = BLEN(xp);
			memmove(nb->wp, xp->rp, blklen);

			nb->wp += blklen;
			xp->rp += blklen;
			chunk -= blklen;
			if(xp->rp == xp->wp)
				xp = xp->next; 
		}

		ifc->m->bwrite(ifc, nb, V6, gate);
		ip->stats[FragCreates]++;
	}
	ip->stats[FragOKs]++;

raise:
	runlock(&ifc->rwl);
	poperror();
free:
	freeblist(bp);	
	return rv;
}

void
ipiput6(Fs *f, Ipifc *ifc, Block *bp)
{
	int hl;
	int hop, tos;
	uchar proto;
	Ip6hdr *h;
	Proto *p;
	int notforme;
	int tentative;
	uchar v6dst[IPaddrlen];
	IP *ip;
	Route *r, *sr;

	ip = f->ip;
	ip->stats[InReceives]++;

	/*
	 *  Ensure we have all the header info in the first
	 *  block.  Make life easier for other protocols by
	 *  collecting up to the first 64 bytes in the first block.
	 */
	if(BLEN(bp) < 64) {
		hl = blocklen(bp);
		if(hl < IP6HDR)
			hl = IP6HDR;
		if(hl > 64)
			hl = 64;
		bp = pullupblock(bp, hl);
		if(bp == nil)
			return;
	}

	h = (Ip6hdr *)(bp->rp);

	memmove(&v6dst[0], &(h->dst)[0], IPaddrlen);
	/* not ipforme: an interface asking for an IPv4 lease takes no IPv6 for it */
	notforme = ipself(f, v6dst) == 0;
	tentative = iptentative(f, v6dst);
  
	if(tentative && (h->proto != ICMPv6)) {
		netlog(f, Logip, "ip6: tentative addr, drop\n");
		freeblist(bp);
		return;
	}

	/* Check header version */
	if(BLKIPVER(bp) != IP_VER6) {
		ip->stats[InHdrErrors]++;
		netlog(f, Logip, "ip: bad version %ux\n", (h->vcf[0]&0xF0)>>2);
		freeblist(bp);
		return;
	}

	/*
	 * Ignore link-layer padding, but never let extension-header parsing
	 * walk past the payload length advertised by the IPv6 header.
	 */
	hl = IP6HDR + nhgets(h->ploadlen);
	if(blocklen(bp) < hl) {
		ip->stats[InHdrErrors]++;
		freeblist(bp);
		return;
	}
	if(blocklen(bp) != hl) {
		bp = trimblock(bp, 0, hl);
		if(bp == nil)
			return;
	}
	if(BLEN(bp) < hl) {
		bp = pullupblock(bp, hl);
		if(bp == nil)
			return;
	}
	h = (Ip6hdr *)bp->rp;

	/* route */
	if(notforme) {
		if(!ip->iprouting){
			freeblist(bp);
			return;
		}
		/* don't forward to source's network */
		sr = v6lookup(f, h->src, nil);
		r = v6lookup(f, h->dst, nil);

		if(r == nil || sr == r){
			ip->stats[OutDiscards]++;
			freeblist(bp);
			return;
		}

		/* don't forward if packet has timed out */
		hop = h->ttl;
		if(hop < 1) {
			ip->stats[InHdrErrors]++;
			icmpttlexceeded6(f, ifc, bp);
			freeblist(bp);
			return;
		}

		/* process headers & reassemble if the interface expects it */
		bp = procxtns(ip, bp, r->ifc->reassemble);

		if(bp == nil)
			return;

		ip->stats[ForwDatagrams]++;
		h = (Ip6hdr *) (bp->rp);
		tos = IPV6CLASS(h);
		hop = h->ttl;
		ipoput6(f, bp, 1, hop-1, tos, nil);
		return;
	}

	/* reassemble & process headers if needed */
	bp = procxtns(ip, bp, 1);

	if(bp == nil)
		return;

	h = (Ip6hdr *) (bp->rp);
	proto = h->proto;
	p = Fsrcvpcol(f, proto);
	if(p != nil && p->rcv != nil) {
		ip->stats[InDelivers]++;
		(*p->rcv)(p, ifc, bp);
		return;
	}

	ip->stats[InDiscards]++;
	ip->stats[InUnknownProtos]++;
	freeblist(bp);
}

/*
 * ipfragfree6 - copied from ipfragfree4 - assume hold fraglock6
 */
void
ipfragfree6(IP *ip, Fragment6 *frag)
{
	Fragment6 *fl, **l;

	if(frag->blist)
		freeblist(frag->blist);

	memset(frag->src, 0, IPaddrlen);
	frag->id = 0;
	frag->blist = nil;

	l = &ip->flisthead6;
	for(fl = *l; fl; fl = fl->next) {
		if(fl == frag) {
			*l = frag->next;
			break;
		}
		l = &fl->next;
	}

	frag->next = ip->fragfree6;
	ip->fragfree6 = frag;

}

/*
 * ipfragallo6 - copied from ipfragalloc4
 */
Fragment6*
ipfragallo6(IP *ip)
{
	Fragment6 *f;

	while(ip->fragfree6 == nil) {
		/* free last entry on fraglist */
		for(f = ip->flisthead6; f->next; f = f->next)
			;
		ipfragfree6(ip, f);
	}
	f = ip->fragfree6;
	ip->fragfree6 = f->next;
	f->next = ip->flisthead6;
	ip->flisthead6 = f;
	f->age = NOW + 30000;

	return f;
}

static Block*
procxtns(IP *ip, Block *bp, int doreasm) {

	int offset;
	uchar proto;
	Ip6hdr *h;

	h = (Ip6hdr *) (bp->rp);
	offset = unfraglen(bp, &proto, 0);
	if(offset < 0) {
		freeblist(bp);
		return nil;
	}

	if(proto == FH && doreasm == 0){
		/*
		 * unfraglen named the fragment header's own next header in
		 * the header before it, which is right once the fragment
		 * header is taken out; passed on as it is, the packet must
		 * still say that a fragment header comes next.
		 */
		if(unfraglen(bp, &proto, 1) < 0){
			freeblist(bp);
			return nil;
		}
	}
	if((proto == FH) && (doreasm != 0)) {
		bp = ip6reassemble(ip, offset, bp, h);
		if(bp == nil) 
			return nil; 
		offset = unfraglen(bp, &proto, 0);
		if(offset < 0) {
			freeblist(bp);
			return nil;
		}
	}

	if(proto == DOH || offset > IP6HDR) 
		bp = procopts(bp);

	return bp;
}


/*	returns length of "Unfragmentable part", i.e., sum of lengths of ipv6 hdr,
 *	hop-by-hop & routing headers if present; *nexthdr is set to nexthdr value
 *	of the last header in the "Unfragmentable part"; if setfh != 0, nexthdr
 *	field of the last header in the "Unfragmentable part" is set to FH.
 */
int
unfraglen(Block *bp, uchar *nexthdr, int setfh)
{
	uchar *e, *p, *q;
	int ufl, hs;

	p = bp->rp;
	e = bp->wp;
	if(e - p < IP6HDR)
		return -1;
	q = p+6;	/* proto, = p+sizeof(Ip6hdr.vcf)+sizeof(Ip6hdr.ploadlen) */
	*nexthdr = *q;
	ufl = IP6HDR;
	p += ufl;

	for(;;) {
		if(*nexthdr == HBH || *nexthdr == RH) {
			if(e - p < 2)
				return -1;
			*nexthdr = *p;
			hs = ((int)*(p+1) + 1) * 8;
			if(hs > e - p)
				return -1;
			ufl += hs;
			q = p;
			p += hs;
		}
		else
			break;
	}

	if(*nexthdr == FH) {
		if(e - p < IP6FHDR)
			return -1;
		*q = *p;
	}

	if(setfh)
		*q = FH;

	return ufl;
}

Block*
procopts(Block *bp)
{
	return bp;
}

/* a block that holds the headers before a fragment header, and the fragment header */
static int
fragfits(int blen, int uflen)
{
	return uflen >= IP6HDR && uflen <= blen && blen - uflen >= IP6FHDR;
}

/*
 * A fragment of flen bytes at offset: some data, in whole 8-byte units
 * unless it is the last, ending within the largest payload there is.
 */
static int
fragok(int offset, int flen, int more)
{
	if(offset < 0 || flen <= 0 || flen > 65535 || offset > 65535 - flen)
		return 0;
	if(more && (flen & 7) != 0)
		return 0;
	return 1;
}

Block*
ip6reassemble(IP* ip, int uflen, Block* bp, Ip6hdr* ih)
{
	int fend, offset, flen, more, n, len, pktposn, overlap;
	uint id;
	Fragment6 *f, *q, *fnext;
	Fraghdr6 *fraghdr;
	uchar src[IPaddrlen], dst[IPaddrlen];
	Block *bl, **l, *prev;

	/*
	 *  block lists are too hard, pullupblock into a single block;
	 *  and only then look at it: the block is another one after
	 */
	if(bp->next){
		bp = pullupblock(bp, blocklen(bp));
		if(bp == nil)
			return nil;
	}
	if(!fragfits(BLEN(bp), uflen)){
		ip->stats[ReasmFails]++;
		freeblist(bp);
		return nil;
	}
	ih = (Ip6hdr *)(bp->rp);
	fraghdr = (Fraghdr6 *) (bp->rp + uflen);
	memmove(src, ih->src, IPaddrlen);
	memmove(dst, ih->dst, IPaddrlen);
	id = nhgetl(fraghdr->id);
	offset = nhgets(fraghdr->offsetRM) & ~7;
	more = fraghdr->offsetRM[1] & 1;
	/* what this fragment carries is what came, not what a header says came */
	flen = BLEN(bp) - uflen - IP6FHDR;

	qlock(&ip->fraglock6);

	/*
	 *  find a reassembly queue for this fragment, and let go of
	 *  every one that has waited too long, this one's too
	 */
	f = nil;
	for(q = ip->flisthead6; q; q = fnext){
		fnext = q->next;
		if(q->age < NOW){
			ip->stats[ReasmTimeout]++;
			ipfragfree6(ip, q);
			continue;
		}
		if(f == nil && ipcmp(q->src, src)==0 && ipcmp(q->dst, dst)==0 && q->id == id)
			f = q;
	}

	/*
	 *  if this isn't a fragmented packet, accept it
	 *  and get rid of any fragments that might go
	 *  with it.  The fragment header comes out: the header before
	 *  it already names what follows (unfraglen), and left in, its
	 *  eight bytes were read as the start of that.
	 */
	if(offset == 0 && !more) {
		if(f != nil) {
			ipfragfree6(ip, f);
			ip->stats[ReasmFails]++;
		}
		qunlock(&ip->fraglock6);
		memmove(bp->rp + IP6FHDR, bp->rp, uflen);
		bp->rp += IP6FHDR;
		ih = (Ip6hdr *)(bp->rp);
		hnputs(ih->ploadlen, BLEN(bp) - IP6HDR);
		return bp;
	}

	/*
	 *  A fragment has data, in whole 8-byte units unless it is the
	 *  last, and ends inside the largest datagram there is.  One that
	 *  does not is no part of any datagram, and neither is what was
	 *  queued with it.
	 */
	if(!fragok(offset, flen, more)){
Abandon:
		if(f != nil)
			ipfragfree6(ip, f);
		ip->stats[ReasmFails]++;
		qunlock(&ip->fraglock6);
		freeblist(bp);
		return nil;
	}

	if(bp->base+sizeof(Ipfrag) >= bp->rp){
		bp = padblock(bp, sizeof(Ipfrag));
		if(bp == nil){
			qunlock(&ip->fraglock6);
			return nil;
		}
		bp->rp += sizeof(Ipfrag);
	}
	/* ih and fraghdr pointed into the block padblock may have replaced: not used again */

	BKFG(bp)->foff = offset;
	BKFG(bp)->flen = flen;
	BKFG(bp)->ufl = uflen;
	BKFG(bp)->more = more;

	/* First fragment allocates a reassembly queue */
	if(f == nil) {
		f = ipfragallo6(ip);
		f->id = id;
		memmove(f->src, src, IPaddrlen);
		memmove(f->dst, dst, IPaddrlen);

		f->blist = bp;

		qunlock(&ip->fraglock6);
		ip->stats[ReasmReqds]++;
		return nil;
	}

	/*
	 *  find the new fragment's position in the queue
	 */
	n = 0;
	prev = nil;
	l = &f->blist;
	for(bl = f->blist; bl != nil && BKFG(bl)->foff < offset; bl = bl->next){
		prev = bl;
		l = &bl->next;
		n++;
	}

	/* the network may deliver a fragment twice: the second is dropped, the rest kept */
	if(bl != nil && BKFG(bl)->foff == offset && BKFG(bl)->flen == flen){
		qunlock(&ip->fraglock6);
		freeblist(bp);
		return nil;
	}

	/*
	 *  Fragments that overlap are not trimmed to fit: the datagram is
	 *  abandoned (RFC 8200 4.5).  Trimming moved one fragment's
	 *  headers by another's length, and what a datagram says where its
	 *  fragments disagree is the sender's choice of what each reader
	 *  sees.  Nor is a datagram held in more pieces than any needs.
	 */
	fend = offset + flen;
	overlap = (prev != nil && BKFG(prev)->foff + BKFG(prev)->flen > offset)
		|| (bl != nil && fend > BKFG(bl)->foff);
	for(prev = bl; prev != nil; prev = prev->next)
		n++;
	if(overlap || n >= Maxfrags6)
		goto Abandon;

	/* Link onto assembly queue */
	bp->next = bl;
	*l = bp;

	/*
	 *  look for a complete packet: fragments end to end from 0, the
	 *  last of them the one that says it is the last.
	 */
	pktposn = 0;
	for(bl = f->blist; bl; bl = bl->next) {
		if(BKFG(bl)->foff != pktposn)
			break;
		pktposn += BKFG(bl)->flen;
		if(BKFG(bl)->more)
			continue;

		/* data after the last fragment belongs to no datagram */
		if(bl->next != nil){
			ipfragfree6(ip, f);
			ip->stats[ReasmFails]++;
			qunlock(&ip->fraglock6);
			return nil;
		}

		bl = f->blist;
		n = BKFG(bl)->ufl;
		len = (n - IP6HDR) + pktposn;	/* the first fragment's extension headers, and the data */
		if(len > 65535){
			ipfragfree6(ip, f);
			ip->stats[ReasmFails]++;
			qunlock(&ip->fraglock6);
			return nil;
		}

		/* get rid of frag header in first fragment */
		memmove(bl->rp + IP6FHDR, bl->rp, n);
		bl->rp += IP6FHDR;

		/*
		 * Each later fragment gives up its own headers, by its own
		 * length, and what is left is its data.
		 */
		for(prev = bl->next; prev; prev = prev->next)
			prev->rp += BKFG(prev)->ufl + IP6FHDR;

		f->blist = nil;
		ipfragfree6(ip, f);
		ih = (Ip6hdr*)(bl->rp);
		hnputs(ih->ploadlen, len);
		qunlock(&ip->fraglock6);
		ip->stats[ReasmOKs]++;
		return bl;
	}
	qunlock(&ip->fraglock6);
	return nil;
}
