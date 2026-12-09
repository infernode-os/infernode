#
# tetrissim - wm/tetris's rules with no window: a board, the piece to
# place and the one after, and each place the piece can be dropped.
# For programs that play many games quickly.  Arithmetic only.
#
# A board is an array of rows, the top first, each an int with bit x
# set where column x is filled.
#
Tetrissim: module
{
	PATH:	con "/dis/lib/tetrissim.dis";

	W:	con 10;		# wm/tetris's board
	H:	con 22;
	Nshapes:	con 7;

	init:	fn();
	nrots:	fn(shape: int): int;

	# a board as a net's inputs: a grid h+2 by w+2, a 1 for each
	# filled cell, for the walls either side and the floor beneath,
	# and an empty row above.  ninputs is how many values; encode
	# fills x[0:ninputs].
	ninputs:	fn(w, h: int): int;
	encode:	fn(rows: array of int, w, h: int, x: array of real);

	# one place to drop the piece, and the board it leaves
	Move: adt {
		rot:	int;
		x:	int;		# of the piece's box, as wm/tetris counts it
		rows:	array of int;	# the board after, full rows gone
		cleared:	int;		# how many went
	};

	Game: adt {
		w, h:	int;
		rows:	array of int;
		curr:	int;		# the shape to place
		next:	int;		# the shape after it
		nrows:	int;		# rows cleared
		npieces:	int;		# pieces placed
		over:	int;
		rstate:	big;

		# a game on an empty board w by h (4 to 30 wide, 4 high at
		# least); the same seed, the same pieces
		new:	fn(w, h, seed: int): ref Game;
		# every drop of the current piece that stays on the board;
		# none, and the game is over
		moves:	fn(g: self ref Game): array of ref Move;
		# take one of them: the next piece becomes the current
		play:	fn(g: self ref Game, m: ref Move);
		# the board as lines of '#' and '.', then a line of the game
		text:	fn(g: self ref Game): string;
	};
};
