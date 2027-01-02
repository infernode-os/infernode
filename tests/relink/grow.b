implement Grow IMPL;

# tests/host/relink_grow_test.sh: what a program holds is of an adt with more
# fields in the next version.  Lines are kept or not by version: #1 those of
# the first alone, #2+ of the second and after it, and so on.

include "sys.m";
	sys: Sys;
#2+	include "relink.m";

Grow: module
{
	init:	fn();
	add:	fn(name: string): int;
	show:	fn(): string;
	fill:	fn(i: int, c: chan of int): int;
	make:	fn(c: chan of int): int;
	loop:	fn(c: chan of int, r: chan of string);
};

Session: adt {
	id:	int;
	name:	string;
	next:	cyclic ref Session;
	got:	int;
	b:	byte;
#2+	flag:	byte;		# in what was padding
#2+	hits:	int;
#2+	tag:	string;
#2+	log:	chan of int;
#3+	peer:	cyclic ref Session;
#3+	act:	ref fn(x: int): int;
};

Other: adt {		# of the same shape, and as it was
	id:	int;
	name:	string;
	next:	cyclic ref Other;
	got:	int;
	b:	byte;
};

all: ref Session;
tab: array of ref Session;
lst: list of ref Session;
q: chan of ref Session;
pair: (int, ref Session);
others: list of ref Other;
bias := 1000;
#2+	oldSession: array of ref Session;

init()
{
	sys = load Sys Sys->PATH;
	tab = array[0] of ref Session;
	q = chan[1] of ref Session;
	for(i := 0; i < 3; i++)
		add("s" + string i);
	pair = (7, tab[1]);
	q <-= tab[2];
	bias = 2000;
}

new(id: int, name: string): ref Session
{
#1	return ref Session(id, name, all, 0, byte 255);
#2	return ref Session(id, name, all, 0, byte 255, byte 1, 0, "new", chan[1] of int);
#3+	return ref Session(id, name, all, 0, byte 255, byte 1, 0, "new", chan[1] of int, nil, add1);
}

#3+ add1(x: int): int { return x+bias; }

add(name: string): int
{
	i := len tab;
	s := new(i, name);
	all = s;
	lst = s :: lst;
	tab = (array[i+1] of ref Session)[0:] = tab;
	tab[i] = s;
	others = ref Other(i, name, nil, i, byte 7) :: others;
	return i;
}

show(): string
{
	r := "";
	n := len tab;
	l := lst;
	a := all;
	for(i := n-1; i >= 0; i--){
		s := tab[i];
		if(s != hd l || s != a)
			return "not the same one";
		l = tl l;
		a = a.next;
		r += sys->sprint("%d,%s,%d,%d", s.id, s.name, s.got, int s.b);
#2+		s.log <-= s.hits;
#2+		r += sys->sprint(",%d,%d,%s,%d", int s.flag, s.hits++, s.tag, <-s.log);
#3+		p := "-";
#3+		if(s.peer != nil)
#3+			p = s.peer.name;
#3+		r += sys->sprint(",%s,%d", p, s.act(s.id));
		r += " ";
	}
	(nil, s) := pair;
	t := <-q;
	q <-= t;
	if(s != tab[1] || t != tab[2])
		return "not the same one, in a tuple or a channel";
	for(o := others; o != nil; o = tl o)
		if((hd o).got != (hd o).id || int (hd o).b != 7)
			return "another adt is not as it was";
	return r;
}

# waits with the place of a field of one for what comes
fill(i: int, c: chan of int): int
{
	s := tab[i];
	s.got = <-c;
	return s.got + s.id*VERSION0;
}

# a call that makes one after it has waited: its own, not by new
make(c: chan of int): int
{
	n := VERSION;
	<-c;
#1	s := ref Session(50, "made", nil, 0, byte n);
#2	s := ref Session(50, "made", nil, 0, byte n, byte 1, 0, "m", chan[1] of int);
#3+	s := ref Session(50, "made", nil, 0, byte n, byte 1, 0, "m", chan[1] of int, nil, add1);
	return s.id + int s.b;
}

# goes on in the version it began in
loop(c: chan of int, r: chan of string)
{
	for(;;){
		<-c;
		r <-= "VERSION: " + show();
	}
}

#2+	relinked()
#2+	{
#2+		sys = load Sys Sys->PATH;
#2+		for(i := 0; i < len oldSession; i++){
#2+			s := oldSession[i];
#2+			if(s.next != nil)
#2+				raise "what it refers to is there, and may be short";
#2			s.flag = byte 9;
#2			s.hits = s.id*100;
#2			s.tag = s.name + "!";
#2			s.log = chan[1] of int;
#3+			s.peer = oldSession[0];
#3+			s.act = add1;
#2+		}
#2+	}
