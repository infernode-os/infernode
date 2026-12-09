implement Tetrissim;

#
# The rules are appl/wm/tetris.b's: its seven shapes and their
# rotations, a piece entering above the board, and the game over when
# a piece comes to rest with a block above the top.  A piece is
# dropped straight down from above the board, where it can be turned
# and moved freely: the places wm/tetris reaches by sliding a piece
# under an overhang are not found.
#

include "sys.m";
	sys: Sys;

include "tetrissim.m";

# shapes[shape][rot] is four (x, y) pairs
shapes := array[] of {
	array[] of {
		array[] of {0,1, 1,1, 2,1, 3,1},
		array[] of {1,0, 1,1, 1,2, 1,3},
	},
	array[] of {
		array[] of {0,0, 0,1, 1,0, 1,1},
	},
	array[] of {
		array[] of {1,0, 0,1, 1,1, 2,1},
		array[] of {1,0, 1,1, 2,1, 1,2},
		array[] of {0,1, 1,1, 2,1, 1,2},
		array[] of {1,0, 0,1, 1,1, 1,2},
	},
	array[] of {
		array[] of {0,0, 1,0, 1,1, 2,1},
		array[] of {1,0, 0,1, 1,1, 0,2},
	},
	array[] of {
		array[] of {1,0, 2,0, 0,1, 1,1},
		array[] of {0,0, 0,1, 1,1, 1,2},
	},
	array[] of {
		array[] of {2,0, 0,1, 1,1, 2,1},
		array[] of {0,0, 0,1, 0,2, 1,2},
		array[] of {0,0, 1,0, 2,0, 0,1},
		array[] of {0,0, 1,0, 1,1, 1,2},
	},
	array[] of {
		array[] of {0,0, 1,0, 2,0, 2,1},
		array[] of {1,0, 1,1, 0,2, 1,2},
		array[] of {0,0, 0,1, 1,1, 2,1},
		array[] of {0,0, 1,0, 0,1, 0,2},
	},
};

init()
{
	sys = load Sys Sys->PATH;
}

nrots(shape: int): int
{
	if(shape < 0 || shape >= len shapes)
		return 0;
	return len shapes[shape];
}

ninputs(w, h: int): int
{
	return (w+2)*(h+2);
}

encode(rows: array of int, w, h: int, x: array of real)
{
	k := 0;
	x[k++] = 1.0;
	for(i := 0; i < w; i++)
		x[k++] = 0.0;
	x[k++] = 1.0;
	for(y := 0; y < h; y++){
		r := rows[y];
		x[k++] = 1.0;
		for(i = 0; i < w; i++)
			x[k++] = real ((r>>i) & 1);
		x[k++] = 1.0;
	}
	for(i = 0; i < w+2; i++)
		x[k++] = 1.0;
}

rnd(g: ref Game, n: int): int
{
	x := g.rstate;
	x ^= x << 13;
	x ^= (x >> 7) & big 16r01ffffffffffffff;
	x ^= x << 17;
	g.rstate = x;
	return int ((x >> 16) & big 16r7fffffff) % n;
}

Game.new(w, h, seed: int): ref Game
{
	if(w < 4 || w > 30 || h < 4)
		raise "tetrissim: bad board size";
	g := ref Game;
	g.w = w;
	g.h = h;
	g.rows = array[h] of {* => 0};
	g.nrows = 0;
	g.npieces = 0;
	g.over = 0;
	g.rstate = (big seed << 20) ^ big 16r2545f4914f6cdd1d;
	if(g.rstate == big 0)
		g.rstate = big 1;
	for(i := 0; i < 8; i++)
		rnd(g, 2);
	g.curr = rnd(g, Nshapes);
	g.next = rnd(g, Nshapes);
	return g;
}

fits(g: ref Game, c: array of int, x, y: int): int
{
	for(i := 0; i < 8; i += 2){
		qx := x + c[i];
		qy := y + c[i+1];
		if(qx < 0 || qx >= g.w || qy >= g.h)
			return 0;
		if(qy >= 0 && (g.rows[qy] & (1<<qx)))
			return 0;
	}
	return 1;
}

Game.moves(g: self ref Game): array of ref Move
{
	if(g.over)
		return nil;
	all := array[4*(g.w+3)] of ref Move;
	n := 0;
	full := (1<<g.w) - 1;
	rots := shapes[g.curr];
	for(r := 0; r < len rots; r++){
		c := rots[r];
		for(x := -3; x < g.w; x++){
			y := -4;
			if(!fits(g, c, x, y))
				continue;
			while(fits(g, c, x, y+1))
				y++;
			above := 0;
			for(i := 0; i < 8; i += 2)
				if(y + c[i+1] < 0)
					above = 1;
			if(above)
				continue;
			rows := array[g.h] of int;
			rows[0:] = g.rows;
			for(i = 0; i < 8; i += 2)
				rows[y + c[i+1]] |= 1 << (x + c[i]);
			cleared := 0;
			j := g.h - 1;
			for(i = g.h - 1; i >= 0; i--){
				if(rows[i] == full)
					cleared++;
				else
					rows[j--] = rows[i];
			}
			for(; j >= 0; j--)
				rows[j] = 0;
			all[n++] = ref Move(r, x, rows, cleared);
		}
	}
	return all[0:n];
}

Game.play(g: self ref Game, m: ref Move)
{
	if(g.over)
		return;
	if(m == nil){
		g.over = 1;
		return;
	}
	g.rows = m.rows;
	g.nrows += m.cleared;
	g.npieces++;
	g.curr = g.next;
	g.next = rnd(g, Nshapes);
}

Game.text(g: self ref Game): string
{
	s := "";
	for(y := 0; y < g.h; y++){
		for(x := 0; x < g.w; x++)
			if(g.rows[y] & (1<<x))
				s[len s] = '#';
			else
				s[len s] = '.';
		s[len s] = '\n';
	}
	s += sys->sprint("pieces %d rows %d", g.npieces, g.nrows);
	if(g.over)
		s += " over";
	return s + "\n";
}
