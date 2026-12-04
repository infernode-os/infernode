/*
 * netbridge — iOS: the phone's cellular data as #I1.
 *
 * iOS keeps its cellular interface (pdp_ip0) up beside Wi-Fi while
 * cellular data is on, and a BSD socket may be bound to an interface
 * (IP_BOUND_IF, IPV6_BOUND_IF), so it leaves by that interface
 * whatever the default route is.  devip gives each of #I1's sockets to
 * ipnetbind, which binds it to pdp_ip0; attaching #I1 is refused,
 * saying why, while pdp_ip0 has no address (no SIM, no data plan,
 * cellular data off for the app, no signal).
 */

#include "dat.h"
#include "fns.h"
#include "ip.h"

#include <sys/types.h>
#include <sys/socket.h>
#include <netinet/in.h>
#include <net/if.h>
#include <ifaddrs.h>
#include <string.h>

static char Enocell[] = "cellular: no cellular data network (no SIM, data off, or no signal)";

/* the cellular interface's index, if it is up with an address; else 0 */
static unsigned int
cellindex(void)
{
	struct ifaddrs *ifs, *i;
	unsigned int idx;

	if(getifaddrs(&ifs) < 0)
		return 0;
	idx = 0;
	for(i = ifs; i != nil; i = i->ifa_next){
		if(strncmp(i->ifa_name, "pdp_ip", 6) != 0 || i->ifa_addr == nil)
			continue;
		if((i->ifa_flags & (IFF_UP|IFF_RUNNING)) != (IFF_UP|IFF_RUNNING))
			continue;
		if(i->ifa_addr->sa_family != AF_INET && i->ifa_addr->sa_family != AF_INET6)
			continue;
		/* an IPv6 link-local address alone carries nothing off the link */
		if(i->ifa_addr->sa_family == AF_INET6 &&
		   IN6_IS_ADDR_LINKLOCAL(&((struct sockaddr_in6*)i->ifa_addr)->sin6_addr))
			continue;
		idx = if_nametoindex(i->ifa_name);
		if(idx != 0)
			break;
	}
	freeifaddrs(ifs);
	return idx;
}

/*
 * fd -1: devip's attach of #I1, asking whether there is a cellular
 * network.  Otherwise bind fd to it, at once (devip holds its locks).
 */
static char*
netbind(int fd, int net)
{
	unsigned int idx;

	if(net != 1)
		return "no such network";
	idx = cellindex();
	if(idx == 0)
		return Enocell;
	if(fd < 0)
		return nil;
	/* so_socket makes an IPv6 socket that takes IPv4 too, else an IPv4 one */
	if(setsockopt(fd, IPPROTO_IPV6, IPV6_BOUND_IF, &idx, sizeof idx) < 0 &&
	   setsockopt(fd, IPPROTO_IP, IP_BOUND_IF, &idx, sizeof idx) < 0)
		return "cellular: cannot bind a socket to the cellular interface";
	return nil;
}

void netbridge_init(void) __attribute__((constructor));

/*
 * A constructor alone is not enough: the emulator is a static library
 * (libemu.a) and the linker leaves out a member nothing refers to, so
 * os.c refers to this.
 */
void
netbridge_init(void)
{
	ipnetbind = netbind;
}
