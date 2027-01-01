implement Relinkdep;

# what tools/relinkfuzz's modules load: each function's answer is its own,
# so that a call by another's link shows

include "sys.m";
include "relinkfuzz.m";

block(c: chan of int): int
{
	return <-c;
}

call(f: ref fn(w: ref Rfwait): int, w: ref Rfwait): int
{
	return f(w) + 1;
}

da(x: int): int { return x+1000; }
db(x: int): int { return x+2000; }
dc(x: int): int { return x+3000; }
dd(x: int): int { return x+4000; }
de(x: int): int { return x+5000; }
df(x: int): int { return x+6000; }
