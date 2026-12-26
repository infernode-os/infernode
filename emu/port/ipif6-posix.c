#ifdef sun
#define	uint uxuint
#define	ulong uxulong
#define	ushort uxushort
#endif
#include <sys/types.h>
#include	<sys/time.h>
#include	<sys/socket.h>
#include	<net/if.h>
#ifndef IOS_ARM64
#include	<net/if_arp.h>	/* not shipped in the iOS SDK; only used under #ifdef SIOCGARP (undefined on iOS), so arpadd() falls back to "arp not implemented" */
#endif
#include	<netinet/in.h>
#include	<netinet/tcp.h>
#include	<arpa/inet.h>
#include	<netdb.h>
#include	<sys/ioctl.h>
#include	<fcntl.h>
#include	<errno.h>
#include	<signal.h>
#include	<pthread.h>
#include	<sys/select.h>
#ifdef __linux__
#include	<poll.h>
/* behind _GNU_SOURCE, which makes lib9.h's _XOPEN_SOURCE warn (cf. emu/Linux/os.c) */
extern int ppoll(struct pollfd*, nfds_t, const struct timespec*, const sigset_t*);
#endif
#undef ulong
#undef ushort
#undef uint

#include        "dat.h"
#include        "fns.h"
#include        "ip.h"
#include        "error.h"

/*
 * Some kernels are built without IPv6 (CONFIG_IPV6=n), and some containers /
 * CI sandboxes disable it entirely; on those, socket(AF_INET6, ...) fails with
 * EAFNOSUPPORT and this device — which is otherwise dual-stack via v4-mapped
 * addresses — would have no working transport at all (no 9P/Styx, no mounts,
 * no node-to-node auth).  Detect that once and transparently fall back to a
 * classic AF_INET socket, translating the v4-mapped plan9 addresses to/from
 * sockaddr_in.  On a normal IPv6-capable host noipv6 stays 0 and every path
 * below is byte-for-byte the original AF_INET6 code.
 */
static int noipv6 = 0;

/*
 * Build a host sockaddr from a 16-byte plan9 IP address (v6 form, possibly
 * v4-mapped) plus a host-order port.  Returns the sockaddr length.  When
 * running IPv4-only, a genuine (non-mapped, non-unspecified) IPv6 address
 * cannot be represented and raises an error.
 */
static int
sockaddrfromip(struct sockaddr_storage *sa, uchar *ip, ushort port)
{
	struct sockaddr_in *sin;
	struct sockaddr_in6 *sin6;

	memset(sa, 0, sizeof(*sa));
	if(noipv6){
		sin = (struct sockaddr_in*)sa;
		sin->sin_family = AF_INET;
		hnputs((uchar*)&sin->sin_port, port);
		if(isv4(ip))
			memmove(&sin->sin_addr, ip+IPv4off, IPv4addrlen);
		else if(ipcmp(ip, v6Unspecified) == 0)
			sin->sin_addr.s_addr = INADDR_ANY;
		else
			error("IPv6 address on an IPv4-only host");
		return sizeof(*sin);
	}
	sin6 = (struct sockaddr_in6*)sa;
	sin6->sin6_family = AF_INET6;
	hnputs((uchar*)&sin6->sin6_port, port);
	memmove(&sin6->sin6_addr, ip, IPaddrlen);
	return sizeof(*sin6);
}

/*
 * Inverse of sockaddrfromip: decode a host sockaddr (either family) into a
 * 16-byte plan9 IP address (v4-mapped for AF_INET) and a host-order port.
 */
static void
ipfromsockaddr(struct sockaddr_storage *sa, uchar *ip, ushort *port)
{
	struct sockaddr_in *sin;
	struct sockaddr_in6 *sin6;

	switch(sa->ss_family){
	case AF_INET:
		sin = (struct sockaddr_in*)sa;
		v4tov6(ip, (uchar*)&sin->sin_addr);
		*port = nhgets((uchar*)&sin->sin_port);
		break;
	case AF_INET6:
		sin6 = (struct sockaddr_in6*)sa;
		memmove(ip, &sin6->sin6_addr, IPaddrlen);
		*port = nhgets((uchar*)&sin6->sin6_port);
		break;
	default:
		error("unexpected socket address family");
	}
}

int
so_socket(int type)
{
	int fd, one;
	int v6only;

	switch(type) {
	default:
		error("bad protocol type");
	case S_TCP:
		type = SOCK_STREAM;
		break;
	case S_UDP:
		type = SOCK_DGRAM;
		break;
	}

	fd = -1;
	if(!noipv6){
		fd = socket(AF_INET6, type, 0);
		if(fd < 0 && (errno == EAFNOSUPPORT || errno == EPROTONOSUPPORT))
			noipv6 = 1;	/* IPv4-only for the rest of this process */
	}
	if(fd < 0 && noipv6)
		fd = socket(AF_INET, type, 0);
	if(fd < 0)
		oserror();

	if(!noipv6){
		/* OpenBSD has v6only fixed to 1, so the following will fail */
		v6only = 0;
		if(setsockopt(fd, IPPROTO_IPV6, IPV6_V6ONLY, (void*)&v6only, sizeof v6only) < 0)
			oserror();
	}

	if(type == SOCK_DGRAM){
		one = 1;
		setsockopt(fd, SOL_SOCKET, SO_BROADCAST, (char*)&one, sizeof(one));
	}else{
		one = 1;
		setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, (char*)&one, sizeof(one));
	}
	return fd;
}

/*
 * All of it, unless the proc is killed (swipend) or it fails.  A write
 * the host has begun and a signal interrupts returns what it had sent:
 * emu stopped and continued (^Z, fg), or the profiler's SIGPROF, cut a
 * write to a slow reader short, and the rest was never sent.
 */
static int
sendall(int sock, char *a, int len)
{
	int r, n;

	n = 0;
	do{
		r = write(sock, a+n, len-n);
		if(r > 0)
			n += r;
	}while(n < len && !up->swipend && (r > 0 || (r < 0 && errno == EINTR)));
	return n > 0? n: r;
}

int
so_send(int sock, void *va, int len, void *hdr, int hdrlen)
{
	int r;
	struct sockaddr_storage sa;
	struct sockaddr_in6 *sin6;
	char *h = hdr;

	osenter();
	if(hdr == 0)
		r = sendall(sock, va, len);
	else if(noipv6){
		/* IPv4-only host: decode the header into a v4-mapped addr+port,
		 * then let sockaddrfromip() emit a sockaddr_in. */
		uchar rip[IPaddrlen];
		ushort rport;
		int sl;

		memset(rip, 0, sizeof(rip));
		switch(hdrlen){
		case OUdphdrlenv4:
			v4tov6(rip, (uchar*)h);
			rport = nhgets((uchar*)h+2*IPv4addrlen);
			break;
		case OUdphdrlen:
			memmove(rip, h, IPaddrlen);
			rport = nhgets((uchar*)h+2*IPaddrlen);
			break;
		default:
			memmove(rip, h, IPaddrlen);
			rport = nhgets((uchar*)h+3*IPaddrlen);
			break;
		}
		sl = sockaddrfromip(&sa, rip, rport);
		r = sendto(sock, va, len, 0, (struct sockaddr*)&sa, sl);
	}
	else {
		memset(&sa, 0, sizeof(sa));
		sin6 = (struct sockaddr_in6*)&sa;
		sin6->sin6_family = AF_INET6;
		switch(hdrlen){
		case OUdphdrlenv4:
			v4tov6((uchar*)&sin6->sin6_addr, h);
			memmove(&sin6->sin6_port, h+8, 2);
			break;
		case OUdphdrlen:
			memmove((uchar*)&sin6->sin6_addr, h, IPaddrlen);
			memmove(&sin6->sin6_port, h+2*IPaddrlen, 2);	/* rport */
			break;
		default:
			memmove((uchar*)&sin6->sin6_addr, h, IPaddrlen);
			memmove(&sin6->sin6_port, h+3*IPaddrlen, 2);
			break;
		}
		r = sendto(sock, va, len, 0, (struct sockaddr*)sin6, sizeof(*sin6));
	}
	/* what was sent or read is the caller's, interrupted or not */
	if(r > 0)
		osleavekeep();
	else
		osleave();
	return r;
}

int
so_recv(int sock, void *va, int len, void *hdr, int hdrlen)
{
	int r, l;
	struct sockaddr_storage sa;
	struct sockaddr_in6 *sin6;
	char h[Udphdrlen];

	osenter();
	if(hdr == 0)
		r = read(sock, va, len);
	else if(noipv6){
		/* IPv4-only host: recvfrom into a sockaddr_storage (never hand the
		 * kernel a smaller address buffer), then rebuild the header in the
		 * same v4-mapped layout the AF_INET6 path produces. */
		struct sockaddr_storage lsa;
		uchar rip[IPaddrlen], lip[IPaddrlen];
		ushort rport, lport;

		l = sizeof(sa);
		r = recvfrom(sock, va, len, 0, (struct sockaddr*)&sa, &l);
		if(r >= 0){
			memset(h, 0, sizeof(h));
			ipfromsockaddr(&sa, rip, &rport);
			memset(&lsa, 0, sizeof(lsa));
			l = sizeof(lsa);
			if(getsockname(sock, (struct sockaddr*)&lsa, &l) < 0){
				memset(lip, 0, sizeof(lip));
				lport = 0;
			} else
				ipfromsockaddr(&lsa, lip, &lport);
			switch(hdrlen){
			case OUdphdrlenv4:
				memmove(h, rip+IPv4off, IPv4addrlen);
				hnputs((uchar*)h+2*IPv4addrlen, rport);
				memmove(h+IPv4addrlen, lip+IPv4off, IPv4addrlen);
				hnputs((uchar*)h+2*IPv4addrlen+2, lport);
				break;
			case OUdphdrlen:
				memmove(h, rip, IPaddrlen);
				hnputs((uchar*)h+2*IPaddrlen, rport);
				memmove(h+IPaddrlen, lip, IPaddrlen);
				hnputs((uchar*)h+2*IPaddrlen+2, lport);
				break;
			default:
				memmove(h, rip, IPaddrlen);
				hnputs((uchar*)h+3*IPaddrlen, rport);
				memmove(h+IPaddrlen, lip, IPaddrlen);
				memmove(h+2*IPaddrlen, lip, IPaddrlen);	/* ifcaddr */
				hnputs((uchar*)h+3*IPaddrlen+2, lport);
				break;
			}
			memmove(hdr, h, hdrlen);
		}
	}
	else {
		sin6 = (struct sockaddr_in6*)&sa;
		l = sizeof(sa);
		r = recvfrom(sock, va, len, 0, (struct sockaddr*)&sa, &l);
		if(r >= 0 && sa.ss_family == AF_INET) {
			/*
			 * macOS gives the sender of a datagram to a dual-stack
			 * socket bound to a v4-mapped address (an announce on
			 * udp!127.0.0.1!n) as an AF_INET sockaddr, not the
			 * v4-mapped AF_INET6 one Linux gives.  Read as a
			 * sockaddr_in6 it was another address, and a reply sent
			 * to it was refused (EINVAL): such a server never
			 * answered.  Made the v4-mapped address it is.
			 */
			uchar rip[IPaddrlen];
			ushort rport;

			ipfromsockaddr(&sa, rip, &rport);
			memset(&sa, 0, sizeof(sa));
			sin6->sin6_family = AF_INET6;
			memmove(&sin6->sin6_addr, rip, IPaddrlen);
			hnputs((uchar*)&sin6->sin6_port, rport);
		}
		if(r >= 0) {
			memset(h, 0, sizeof(h));
			switch(hdrlen){
			case OUdphdrlenv4:
				if(v6tov4(h, (uchar*)&sin6->sin6_addr) < 0) {
					osleave();
					error("OUdphdrlenv4 with IPv6 address");
				}
				memmove(h+2*IPv4addrlen, &sin6->sin6_port, 2);
				break;
			case OUdphdrlen:
				memmove(h, (uchar*)&sin6->sin6_addr, IPaddrlen);
				memmove(h+2*IPaddrlen, &sin6->sin6_port, 2);
				break;
			default:
				memmove(h, (uchar*)&sin6->sin6_addr, IPaddrlen);
				memmove(h+3*IPaddrlen, &sin6->sin6_port, 2);
				break;
			}

			/* alas there's no way to get the local addr/port correctly.  Pretend. */
			memset(&sa, 0, sizeof(sa));
			l = sizeof(sa);
			getsockname(sock, (struct sockaddr*)&sa, &l);
			switch(hdrlen){
			case OUdphdrlenv4:
				/*
				 * we get v6Unspecified/noaddr if local address cannot be determined.
				 * that's reasonable for ipv4 too.
				 */
				if(ipcmp(v6Unspecified, (uchar*)&sin6->sin6_addr) != 0
				&& v6tov4(h+IPv4addrlen, (uchar*)&sin6->sin6_addr) < 0) {
					osleave();
					error("OUdphdrlenv4 with IPv6 address");
				}
				memmove(h+2*IPv4addrlen+2, &sin6->sin6_port, 2);
				break;
			case OUdphdrlen:
				memmove(h+IPaddrlen, (uchar*)&sin6->sin6_addr, IPaddrlen);
				memmove(h+2*IPaddrlen+2, &sin6->sin6_port, 2);
				break;
			default:
				memmove(h+IPaddrlen, (uchar*)&sin6->sin6_addr, IPaddrlen);
				memmove(h+2*IPaddrlen, (uchar*)&sin6->sin6_addr, IPaddrlen);	/* ifcaddr */
				memmove(h+3*IPaddrlen+2, &sin6->sin6_port, 2);
				break;
			}
			memmove(hdr, h, hdrlen);
		}
	}
	/* what was sent or read is the caller's, interrupted or not */
	if(r > 0)
		osleavekeep();
	else
		osleave();
	return r;
}

void
so_close(int sock)
{
	close(sock);
}

void
so_connect(int fd, uchar *raddr, ushort rport)
{
	int r, len;
	struct sockaddr_storage sa;

	len = sockaddrfromip(&sa, raddr, rport);

	osenter();
	r = connect(fd, (struct sockaddr*)&sa, len);
	osleave();
	if(r < 0)
		oserror();
}

void
so_getsockname(int fd, uchar *laddr, ushort *lport)
{
	int len;
	struct sockaddr_storage sa;

	len = sizeof(sa);
	if(getsockname(fd, (struct sockaddr*)&sa, &len) < 0)
		oserror();

	ipfromsockaddr(&sa, laddr, lport);
}

void
so_listen(int fd)
{
	int r;

	osenter();
	r = listen(fd, 256);
	osleave();
	if(r < 0)
		oserror();
}

/*
 * Wait for fd to have a connection to accept, or for swiproc's SIGUSR1
 * (after osenter).  Calling accept straight away left a window: the
 * signal could come after osenter but before accept was entered, be
 * handled there, and leave accept blocked with nothing to interrupt
 * it, so a killed listener stayed in the host for good.  SIGUSR1 is
 * blocked while swipend is looked at, and unblocked only inside the
 * wait, atomically, so it either is seen or interrupts the wait.
 * Returns -1 with EINTR when interrupted.
 */
static int
acceptwait(int fd)
{
	sigset_t usr1, old, wait;
	int r;
#ifdef __linux__
	struct pollfd pfd;
#else
	fd_set rd;

	if(fd >= FD_SETSIZE)
		return 0;	/* no wait; accept may block as it did */
#endif

	sigemptyset(&usr1);
	sigaddset(&usr1, SIGUSR1);
	pthread_sigmask(SIG_BLOCK, &usr1, &old);
	if(up->swipend){
		pthread_sigmask(SIG_SETMASK, &old, nil);
		errno = EINTR;
		return -1;
	}
	wait = old;
	sigdelset(&wait, SIGUSR1);
#ifdef __linux__
	pfd.fd = fd;
	pfd.events = POLLIN;
	r = ppoll(&pfd, 1, nil, &wait);
#else
	FD_ZERO(&rd);
	FD_SET(fd, &rd);
	r = pselect(fd+1, &rd, nil, nil, nil, &wait);
#endif
	pthread_sigmask(SIG_SETMASK, &old, nil);
	return r;
}

int
so_accept(int fd, uchar *raddr, ushort *rport)
{
	int nfd, len;
	struct sockaddr_storage sa;

	osenter();
	for(;;){
		nfd = acceptwait(fd);
		if(nfd >= 0){
			len = sizeof(sa);
			memset(&sa, 0, sizeof(sa));
			nfd = accept(fd, (struct sockaddr*)&sa, &len);
		}
		if(nfd < 0){
			if(errno == EINTR && !up->swipend)	/* swipend: swiproc's, osleave raises it */
				continue;
			/*
			 * A call that ended while it waited to be accepted
			 * is no error of the listener's: accept the next.
			 * BSD gives ECONNABORTED for one, or (iOS, below)
			 * the socket with no address.
			 */
			if(errno == ECONNABORTED)
				continue;
			break;
		}
		if(sa.ss_family == AF_INET || sa.ss_family == AF_INET6)
			break;
		/*
		 * No address: the call ended before it was accepted. An
		 * iOS app suspended while the phone is locked resumes with
		 * each call made meanwhile so (len 0, family 0, getpeername
		 * EINVAL, the listener's SO_ERROR 0); listen(1) took it for
		 * its own error and exited, its address then refused.
		 */
		close(nfd);
	}
	osleave();
	if(nfd < 0)
		oserror();

	ipfromsockaddr(&sa, raddr, rport);
	return nfd;
}

void
so_bind(int fd, int su, uchar *addr, ushort port)
{
	int i, one, len;
	struct sockaddr_storage sa;

	one = 1;
	if(setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, (char*)&one, sizeof(one)) < 0) {
		oserrstr(up->genbuf, sizeof(up->genbuf));
		print("setsockopt: %s", up->genbuf);
	}

	if(su) {
		for(i = 600; i < 1024; i++) {
			len = sockaddrfromip(&sa, addr, i);
			if(bind(fd, (struct sockaddr*)&sa, len) >= 0)
				return;
		}
		oserror();
	}

	len = sockaddrfromip(&sa, addr, port);
	if(bind(fd, (struct sockaddr*)&sa, len) < 0)
		oserror();
}

static int
resolve(char *name, char **hostv, int n, int isnumeric)
{
	int i;
	struct addrinfo *res0, *r;
	char buf[5*8];
	uchar addr[IPaddrlen];
	struct addrinfo hints;

	memset(&hints, 0, sizeof hints);
	hints.ai_flags = isnumeric? AI_NUMERICHOST: 0;
	hints.ai_family = PF_UNSPEC;
	hints.ai_socktype = SOCK_STREAM;
	if(getaddrinfo(name, nil, &hints, &res0) < 0)
		return 0;
	i = 0;
	for(r = res0; r != nil && i < n; r = r->ai_next) {
		if(r->ai_family == AF_INET)
			v4tov6(addr, (uchar*)&((struct sockaddr_in*)r->ai_addr)->sin_addr);
		else if(r->ai_family == AF_INET6)
			memmove(addr, &((struct sockaddr_in6*)r->ai_addr)->sin6_addr, IPaddrlen);
		else
			continue;

		snprint(buf, sizeof buf, "%I", addr);
		hostv[i++] = strdup(buf);
	}

	freeaddrinfo(res0);
	return i;
}

int
so_gethostbyname(char *host, char **hostv, int n)
{
	return resolve(host, hostv, n, 0);
}

int
so_gethostbyaddr(char *addr, char **hostv, int n)
{
	return resolve(addr, hostv, n, 1);
}

int
so_getservbyname(char *service, char *net, char *port)
{
	ushort p;
	struct servent *s;

	s = getservbyname(service, net);
	if(s == 0)
		return -1;
	p = s->s_port;
	sprint(port, "%d", nhgets(&p));	
	return 0;
}

int
so_hangup(int fd, int nolinger)
{
	int r;
	static struct linger l = {1, 0};

	osenter();
	if(nolinger)
		setsockopt(fd, SOL_SOCKET, SO_LINGER, (char*)&l, sizeof(l));
	/* shutdown can reject an announced socket with ENOTCONN; close still owns
	 * the actual teardown and must not be skipped. */
	shutdown(fd, 2);
	r = close(fd);
	osleave();
	return r;
}

/*
 * Hang up a socket that other calls may be using, or be about to: they
 * are told as they would be if it were closed, but its number is kept
 * from every other socket until it is closed with so_close.  Returns 1
 * then, or 0 if the number could not be kept and the socket is closed.
 *
 * A dead socket (the other end of its pair closed) takes the place of
 * this one under its number: a call that arrives late reads the end of
 * file there, and does not wait.
 */
int
so_hangheld(int fd)
{
	static Lock l;
	static int dead = -1;
	static struct linger lg = {1, 0};
	int sv[2], r;

	lock(&l);
	if(dead < 0 && socketpair(AF_UNIX, SOCK_STREAM, 0, sv) == 0){
		close(sv[1]);
		fcntl(sv[0], F_SETFD, FD_CLOEXEC);
		dead = sv[0];
	}
	unlock(&l);
	if(dead < 0){
		so_hangup(fd, 1);
		return 0;
	}
	osenter();
	setsockopt(fd, SOL_SOCKET, SO_LINGER, (char*)&lg, sizeof(lg));
	shutdown(fd, 2);
	do
		r = dup2(dead, fd);
	while(r < 0 && errno == EINTR);
	osleave();
	if(r < 0){
		close(fd);
		return 0;
	}
	return 1;
}

void
arpadd(char *ipaddr, char *eaddr, int n)
{
#ifdef SIOCGARP
	enum { Maxarpdel = 16 };
	struct arpreq a;
	struct sockaddr_in pa;
	int s, i;
	uchar addr[IPaddrlen];

	s = socket(AF_INET, SOCK_DGRAM, 0);
	if(s < 0)
		oserror();
	memset(&a, 0, sizeof(a));
	memset(&pa, 0, sizeof(pa));
	pa.sin_family = AF_INET;
	pa.sin_port = 0;
	parseip(addr, ipaddr);
	if(!isv4(addr)){
		close(s);
		error(Ebadarg);
	}
	/*
	 * The address parsed, not the text it was parsed from: the four
	 * bytes were taken from twelve characters into the string, past
	 * the end of a short one, and the entry made was for whatever
	 * address the bytes after it spelled.
	 */
	memmove(&pa.sin_addr, addr+IPv4off, IPv4addrlen);
	memmove(&a.arp_pa, &pa, sizeof(pa));
	/*
	 * Entries for the address are removed first. While one was found
	 * the loop went on, whether or not it could be removed: on a host
	 * where the emulator may read the table and not change it, for
	 * ever, in the kernel, where nothing could stop it.
	 */
	for(i = 0; i < Maxarpdel && ioctl(s, SIOCGARP, &a) != -1; i++) {
		if(ioctl(s, SIOCDARP, &a) == -1)
			break;
		memset(&a.arp_ha, 0, sizeof(a.arp_ha));
	}
	a.arp_ha.sa_family = AF_UNSPEC;
	parsemac((uchar*)a.arp_ha.sa_data, eaddr, 6);
	a.arp_flags = ATF_PERM;
	if(ioctl(s, SIOCSARP, &a) == -1) {
		oserrstr(up->env->errstr, ERRMAX);
		close(s);
		error(up->env->errstr);
	}
	close(s);
#else
	error("arp not implemented");
#endif
}

int
so_mustbind(int restricted, int port)
{
	return restricted || port != 0;
}

void
so_keepalive(int fd, int ms)
{
	int on;

	on = 1;
	setsockopt(fd, SOL_SOCKET, SO_KEEPALIVE, (char*)&on, sizeof(on));
#ifdef TCP_KEEPIDLE
	if(ms <= 120000)
		ms = 120000;
	ms /= 1000;
	setsockopt(fd, IPPROTO_TCP, TCP_KEEPIDLE, (char*)&ms, sizeof(ms));
#endif
}
