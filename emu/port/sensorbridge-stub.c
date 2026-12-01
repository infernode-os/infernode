/*
 * sensorbridge — hosts with no sensors (desktops).
 *
 * #Θ is there, and says every sensor is absent.  For tests,
 * $INFERNODE_SENSOR_FAKE, read when the emulator starts, gives sensors
 * that report while read:
 *
 *	INFERNODE_SENSOR_FAKE='heading mheading hpa'
 *
 * a compass (degrees true and magnetic, turning a degree a second), a
 * barometer (hPa, a second apart), a phone lying still (gravity alone,
 * ten times a second), and a battery half full.
 */

#include	"dat.h"
#include	"fns.h"
#include	"sensorbridge.h"

static int	hasfake;
static double	fheading, fmheading, fhpa;
static int	gen[Nsensor];	/* each running fake's generation; a stop ends it */

void
sensorbridge_init(void)
{
	char buf[128], *s, *f[3];	/* Flawfinder: ignore — buf filled only after strlen(s) < sizeof buf */
	size_t l;

	s = getenv("INFERNODE_SENSOR_FAKE");	/* Flawfinder: ignore — the user's own setting for tests; length checked, fields parsed by strtod */
	if(s == nil || (l = strlen(s)) >= sizeof buf)	/* Flawfinder: ignore — getenv's string is NUL-terminated */
		return;
	memmove(buf, s, l+1);
	if(getfields(buf, f, nelem(f), 1, " \t") != 3)
		return;
	fheading = strtod(f[0], nil);
	fmheading = strtod(f[1], nil);
	fhpa = strtod(f[2], nil);
	hasfake = 1;
}

int
sensorbridge_present(int s)
{
	USED(s);
	return hasfake;
}

static double
wrap360(double d)
{
	while(d >= 360)
		d -= 360;
	while(d < 0)
		d += 360;
	return d;
}

static double
now(void)
{
	return osusectime() / 1e6;
}

static void
fakeproc(void *a)
{
	int s, g, i;

	s = (int)(uintptr)a >> 16;
	g = (int)(uintptr)a & 0xFFFF;
	for(i = 0; g == gen[s]; i++){
		switch(s){
		case Sheading:
			sensorbridge_post_heading(now(), wrap360(fheading + i), wrap360(fmheading + i), 5);
			osmillisleep(1000);
			break;
		case Spressure:
			sensorbridge_post_pressure(now(), fhpa);
			osmillisleep(1000);
			break;
		case Smotion:
			sensorbridge_post_motion(now(), 0, 0, 9.81, 0, 0, 0);
			osmillisleep(100);
			break;
		}
	}
	pexit("", 0);
}

int
sensorbridge_start(int s, char *err, int errlen)
{
	if(!hasfake){
		snprint(err, errlen, "no sensors on this host");
		return -1;
	}
	gen[s] = (gen[s] + 1) & 0xFFFF;
	kproc("sensorfake", fakeproc, (void*)(uintptr)(s << 16 | gen[s]), 0);
	return 0;
}

void
sensorbridge_stop(int s)
{
	gen[s] = (gen[s] + 1) & 0xFFFF;
}

int
sensorbridge_power(char *buf, int n)
{
	if(!hasfake)
		return -1;
	return snprint(buf, n, "battery=0.50 charging=no thermal=nominal lowpower=no");
}
