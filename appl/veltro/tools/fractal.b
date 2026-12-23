implement ToolFractal;

#
# fractal - Veltro tool for controlling the Mandelbrot/Julia viewer
#
# Provides AI control over the fractal viewer through its served files
# (#sfractal/fs, mounted at /mnt/fractal by tools9p for this tool
# alone).  The viewer must be running (launch fractals).  A command is
# done when it returns; one the viewer refuses is an error.
#
# Commands:
#   state                          Read fractal state (type, coords, depth)
#   view                           Read view description (AI-friendly)
#   zoomin <x1> <y1> <x2> <y2>    Zoom to fractal coordinate region
#   center <re> <im> <radius>     Zoom to center point with radius
#   zoomout                        Go back one zoom level
#   julia <re> <im>               Show Julia set for c = re + im*i
#   mandelbrot                     Switch back to Mandelbrot set
#   depth <n>                      Set depth multiplier (1=default)
#   fill on|off                    Toggle boundary-trace fill mode
#   restart                        Restart current computation
#

include "sys.m";
	sys: Sys;

include "draw.m";

include "../tool.m";

ToolFractal: module {
	init: fn(): string;
	name: fn(): string;
	doc:  fn(): string;
	exec: fn(args: string): string;
	schema: fn(): string;
};

FRACT_ROOT: con "/mnt/fractal";

init(): string
{
	sys = load Sys Sys->PATH;
	if(sys == nil)
		return "cannot load Sys";
	return nil;
}

name(): string
{
	return "fractal";
}

doc(): string
{
	return "Fractal - AI control for the Mandelbrot/Julia fractal viewer\n\n" +
		"Commands:\n" +
		"  state                          Read fractal state\n" +
		"  view                           Read AI-friendly view description\n" +
		"  zoomin <x1> <y1> <x2> <y2>    Zoom to fractal coordinates\n" +
		"  center <re> <im> <radius>     Zoom centered on point\n" +
		"  zoomout                        Go back one zoom level\n" +
		"  julia <re> <im>               Show Julia set for c\n" +
		"  mandelbrot                     Return to Mandelbrot set\n" +
		"  depth <n>                      Set depth multiplier\n" +
		"  fill on|off                    Toggle fill mode\n" +
		"  restart                        Restart computation\n\n" +
		"The fractal viewer must be running. Use 'launch fractals' to start it.\n" +
		"A command is done when the tool returns (the image may still be\n" +
		"computing: state says 'computing 1'); a bad one is an error.\n\n" +
		"Coordinates are in the complex plane (clamped to ±4):\n" +
		"  Full Mandelbrot: x=[-2, 1] y=[-1.5, 1.5]\n" +
		"  Interesting spots:\n" +
		"    Seahorse valley: center -0.75 0.1 0.05\n" +
		"    Elephant valley: center 0.28 0.008 0.01\n" +
		"    Mini-Mandelbrot: center -1.768 0.002 0.01\n\n" +
		"Examples:\n" +
		"  fractal view                            See current state\n" +
		"  fractal zoomin -0.8 0.05 -0.7 0.15      Zoom into seahorse valley\n" +
		"  fractal center -0.75 0.1 0.02           Zoom centered (aspect-corrected)\n" +
		"  fractal julia -0.4 0.6                  Show Julia set\n" +
		"  fractal depth 3                          Increase detail\n" +
		"  fractal zoomout                          Go back\n";
}

schema(): string
{
	return "{" +
		"\"name\":\"fractal\"," +
		"\"description\":\"Control the running Mandelbrot/Julia fractal viewer (launch with 'launch fractals' first). Coordinates are in the complex plane, clamped to \\u00b14.\"," +
		"\"parameters\":{" +
			"\"type\":\"object\"," +
			"\"properties\":{" +
				"\"command\":{\"type\":\"string\",\"description\":\"One of: state, view, zoomin, center, zoomout, julia, mandelbrot, depth, fill, restart.\"}," +
				"\"args\":{\"type\":\"string\",\"description\":\"For zoomin: x1 y1 x2 y2. For center: re im radius. For julia: re im. For depth: n. For fill: on|off. Omit for state/view/zoomout/mandelbrot/restart.\"}" +
			"}," +
			"\"required\":[\"command\"]" +
		"}" +
	"}";
}

exec(args: string): string
{
	if(sys == nil)
		init();

	args = strip(args);
	if(args == "")
		return "error: no command. Use: state, view, zoomin, center, zoomout, julia, mandelbrot, depth, fill, restart";

	(cmd, rest) := splitfirst(args);

	case cmd {
	"state" =>
		return readfile(FRACT_ROOT + "/state");
	"view" =>
		return readfile(FRACT_ROOT + "/view");
	"zoomin" =>
		if(countwords(rest) != 4)
			return "error: zoomin requires 4 args: zoomin <x1> <y1> <x2> <y2>";
		if(!saferealargs(rest, 4))
			return "error: unsafe fractal arguments";
		return sendctl("zoomin " + rest);
	"center" =>
		if(countwords(rest) != 3)
			return "error: center requires 3 args: center <re> <im> <radius>";
		if(!saferealargs(rest, 3))
			return "error: unsafe fractal arguments";
		return sendctl("center " + rest);
	"zoomout" =>
		return sendctl("zoomout");
	"julia" =>
		if(countwords(rest) != 2)
			return "error: julia requires 2 args: julia <re> <im> (e.g. julia -0.4 0.6)";
		if(!saferealargs(rest, 2))
			return "error: unsafe fractal arguments";
		return sendctl("julia " + rest);
	"mandelbrot" =>
		return sendctl("mandelbrot");
	"depth" =>
		if(rest == "")
			return "error: depth requires 1 arg: depth <n> (1=default, higher=more detail)";
		if(countwords(rest) != 1 || !safeint(rest))
			return "error: unsafe fractal depth";
		return sendctl("depth " + rest);
	"fill" =>
		if(rest == "")
			return "error: fill requires 1 arg: fill on|off";
		if(countwords(rest) != 1 || (rest != "on" && rest != "off" && rest != "1" && rest != "0"))
			return "error: unsafe fractal fill";
		return sendctl("fill " + rest);
	"restart" =>
		return sendctl("restart");
	* =>
		return sys->sprint("error: unknown command '%s'", cmd);
	}
}

sendctl(cmd: string): string
{
	if(cmd == "")
		return "error: empty command";
	err := writefile(FRACT_ROOT + "/ctl", cmd);
	if(err != nil)
		return err;
	return "ok";
}

# --- I/O helpers ---

readfile(path: string): string
{
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return notrunning(path);

	result := "";
	buf := array[8192] of byte;
	part := 0;	# bytes of a character that a read's end cut
	for(;;) {
		n := sys->read(fd, buf[part:], len buf - part);
		if(n <= 0)
			break;
		whole := sys->utfbytes(buf, part + n);
		result += string buf[0:whole];
		buf[0:] = buf[whole:part + n];
		part += n - whole;
	}
	fd = nil;
	return result;
}

writefile(path, data: string): string
{
	fd := sys->open(path, Sys->OWRITE);
	if(fd == nil)
		return notrunning(path);

	b := array of byte data;
	n := sys->write(fd, b, len b);
	fd = nil;

	if(n != len b)
		return sys->sprint("error: %r");

	return nil;
}

# The viewer's files are there only while it runs.
notrunning(path: string): string
{
	(ok, nil) := sys->stat(FRACT_ROOT + "/ctl");
	if(ok < 0)
		return "error: fractals is not running (start it with 'launch fractals')";
	return sys->sprint("error: cannot open %s: %r", path);
}

# --- String helpers ---

strip(s: string): string
{
	i := 0;
	while(i < len s && (s[i] == ' ' || s[i] == '\t' || s[i] == '\n'))
		i++;
	j := len s;
	while(j > i && (s[j-1] == ' ' || s[j-1] == '\t' || s[j-1] == '\n'))
		j--;
	if(i >= j)
		return "";
	return s[i:j];
}

countwords(s: string): int
{
	s = strip(s);
	if(s == "")
		return 0;
	n := 0;
	inword := 0;
	for(i := 0; i < len s; i++) {
		if(s[i] == ' ' || s[i] == '\t') {
			inword = 0;
		} else if(!inword) {
			inword = 1;
			n++;
		}
	}
	return n;
}

saferealargs(s: string, want: int): int
{
	if(hascontrol(s))
		return 0;
	(n, toks) := sys->tokenize(s, " \t");
	if(n != want)
		return 0;
	for(; toks != nil; toks = tl toks)
		if(!safereal(hd toks))
			return 0;
	return 1;
}

safereal(s: string): int
{
	if(s == "" || len s > 40)
		return 0;
	i := 0;
	if(s[i] == '-' || s[i] == '+')
		i++;
	digits := 0;
	dot := 0;
	exp := 0;
	for(; i < len s; i++) {
		c := s[i];
		if(c >= '0' && c <= '9') {
			digits++;
			continue;
		}
		if(c == '.' && !dot && !exp) {
			dot = 1;
			continue;
		}
		if((c == 'e' || c == 'E') && !exp && digits > 0) {
			exp = 1;
			digits = 0;
			if(i + 1 < len s && (s[i + 1] == '-' || s[i + 1] == '+'))
				i++;
			continue;
		}
		return 0;
	}
	return digits > 0;
}

safeint(s: string): int
{
	if(hascontrol(s))
		return 0;
	s = strip(s);
	if(s == "" || len s > 3)
		return 0;
	for(i := 0; i < len s; i++) {
		c := s[i];
		if(c < '0' || c > '9')
			return 0;
	}
	return 1;
}

hascontrol(s: string): int
{
	for(i := 0; i < len s; i++)
		if(s[i] == '\n' || s[i] == '\r' || s[i] < ' ')
			return 1;
	return 0;
}

splitfirst(s: string): (string, string)
{
	s = strip(s);
	for(i := 0; i < len s; i++) {
		if(s[i] == ' ' || s[i] == '\t')
			return (s[0:i], strip(s[i:]));
	}
	return (s, "");
}
