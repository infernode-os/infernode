# Neural networks in InferNode

Small neural networks, made and trained in Limbo, as files and
filters.  This is the guide: what the pieces are, how they go
together, what they cost, and what they are not.  The manual pages
are the reference: nn(1), nn-watch(1), nn(2), nn(6).

New to it?  [Getting started](#getting-started) takes ten minutes and
needs nothing but the tree as built.  Then
[Choosing the settings](#choosing-the-settings) and
[When it goes wrong](#when-it-goes-wrong).

## What there is

| Piece | What it is | Where |
|---|---|---|
| nn(2) | The library: dense layers, convolutions, pooled tiles; Adam; examples read from files; a net read and written | `module/nn.m`, `appl/lib/nn.b` |
| nn(6) | A network as a text file | written whole or not at all (beside its file, then renamed) |
| `nn/fit` | Fit a network to a file of examples | nn(1) |
| `nn/apply` | A network's outputs for each line of inputs | nn(1) |
| `nn/loss` | How far a network is from each example | nn(1) |
| `nn/avg` | The mean of several networks (federated averaging) | nn(1) |
| `nn/events`, `nn/window` | A log as events by key; the events before each as examples | nn-watch(1) |
| `nn/pairs` | The same judgement by counting pairs: the simple model to set a network beside | nn-watch(1) |
| `nn/group`, `nn/odd` | Each name's score; the lines over a bar an ordinary set gives | nn-watch(1) |
| `take`, `nn-fit`, `nn-loss` | The same in a Matrix composition, following their files | `lib/matrix/man`, composition `nn-judge` |

Everything is text.  An example is a line of numbers, a network's
inputs then the outputs wanted, and after a `#` the example's name;
a network is a file; a score is a line.  So `grep`, `awk`, `sort`, a
mount of another machine and a pipe all work on them, and nothing here
has a flag for what those do.

There is no service and no daemon.  A network trained on one machine
is applied on another through a mount of its file.

## Getting started

Everything below is typed at the Inferno shell (`emu -c1 -r$ROOT sh -l`,
or a shell window), in a directory you can write.  The commands are
part of the ordinary build (`appl/cmd/nn`); there is nothing to
install or start.

**1. Some data.**  An example is a line: the inputs, then the answer
wanted.  Here a thousand points in a square, and whether each is
inside a circle, which no straight line separates:

```
; awk 'BEGIN { srand(1); for(i = 0; i < 1000; i++) {
	x = 2*rand()-1; y = 2*rand()-1; print x, y, (x*x + y*y < 0.5) } }' > all
; sed 3q all
-0.844674 -0.759528 0
0.694194 -0.53106 0
0.928686 -0.604038 0
```

Your own data is the same: one line a record, numbers separated by
blanks (`awk -F, '{print $2, $5, $7}'` for a file with commas), what
you want predicted last.

**2. Keep some back.**  A network is judged on examples it was not
fitted to, so every fifth line is set aside:

```
; awk 'NR%5 != 0' all > fit; awk 'NR%5 == 0' all > held
```

**3. Fit.**  `-l '2 8 1'` is the shape: 2 inputs, a hidden layer of 8,
1 output.  `-o sigmoid` because the answer is 0 or 1.  `-t held`
prints the loss on the examples kept back beside the loss on those
fitted to:

```
; nn/fit -l '2 8 1' -o sigmoid -n 200 -r 0.01 -t held ring.nn fit |
	awk 'NR == 1 || NR%50 == 0'
1 .25077709237979695 .24825346364453701
50 .03881789223018519 .04463490763333226
100 .024313440594843493 .03202389467438457
150 .018920240696711086 .024108943003378368
200 .016177762059257614 .021165552876055614
```

Each line is a pass through the examples: its number, the loss on
`fit`, the loss on `held`.  Both falling is what is wanted.  The
network is now the file `ring.nn`, 702 bytes of text.

**4. Ask it.**  `nn/apply` reads inputs and prints the outputs:

```
; echo 0.1 0.2 | nn/apply ring.nn
.9995775523081135
; echo 0.9 0.9 | nn/apply ring.nn
9.820955355772796e-06
```

Near the middle, inside; in the corner, outside.

**5. Count how often it is right.**  Whatever follows a `#` on a line
is the example's name, and `nn/apply` copies it to its output.  Put
the right answer there and it arrives beside the network's:

```
; awk '{print $1, $2, "#", $3}' held | nn/apply ring.nn | sed 2q
.9881063764374267 # 1
.9914803814810302 # 1
; awk '{print $1, $2, "#", $3}' held | nn/apply ring.nn |
	awk '{ if(($1+0 > 0.5) == $3+0) r++ } END { print r, "right of", NR }'
196 right of 200
```

(The `+0` makes awk compare numbers, not text: `9.8e-06` as text is
greater than `0.5`.)

**6. Was the hidden layer needed?**  The same with no hidden layer is a
straight-line fit.  Always try it: when it does as well, use it.

```
; nn/fit -l '2 1' -o sigmoid -n 200 -r 0.01 line.nn fit > /dev/null
; for n in ring line { echo $n `{nn/loss $n.nn held | awk '{s += $1} END {print s/NR}'} }
ring 0.0211656
line 0.245192
```

Here it was: the straight line is no better than guessing a half.

**7. More than two answers.**  For one choice among several, give an
output to each choice, 1 for the right one and 0 for the others, and
say `-o softmax`.  The outputs are then the network's probability for
each choice, and the largest is its answer.  Three rings:

```
; awk '{ r = $1*$1 + $2*$2; k = 2; if(r < 0.25) k = 0; else if(r < 0.8) k = 1;
	print $1, $2, (k==0), (k==1), (k==2) }' all > all3
; awk 'NR%5 != 0' all3 > fit3; awk 'NR%5 == 0' all3 > held3
; nn/fit -l '2 16 3' -o softmax -n 200 -r 0.01 three.nn fit3 | tail -1
200 .13525519623743817
; echo 0 0.1 | nn/apply three.nn
.9990432446489396 .0009567553509344996 1.2602492541333804e-13
; awk '{ for(i = 3; i <= 5; i++) if($i == 1) print $1, $2, "#", i-2 }' held3 |
	nn/apply three.nn |
	awk '{ b = 1; for(i = 2; i <= 3; i++) if($i+0 > $b+0) b = i;
		if(b == $5) r++ } END { print r, "right of", NR }'
194 right of 200
```

That is all of it: lines of numbers in, a file out, lines of numbers
back.  Fitting again without `-l` goes on from the network in the
file; the same seed (`-s`) and the same examples give the same
network every time.

## Choosing the settings

| Setting | Start with | Change it when |
|---|---|---|
| Inputs | Each about -1 to 1, or 0 to 1 | Always scale: divide a temperature by 100, take the log of a count.  Inputs in the thousands stall the fit.  A category (a day, a tool) is one input for each value, 1 for the one it is |
| Layers (`-l`) | No hidden layer, then one of 8 to 32 | The loss on `held` stops improving as it grows.  A second hidden layer seldom pays on data like this |
| Hidden (`-a`) | `tanh` (the default) | `relu` for wide layers and many inputs of 0 and 1 |
| Output (`-o`) | `linear` for a quantity, `sigmoid` for yes or no, `softmax` for one of several | It follows from the question, not from tuning |
| Rate (`-r`) | 0.001 (the default); 0.01 for small nets | Down by 3 if the loss jumps about or rises; up by 3 if it creeps |
| Passes (`-n`) | 100 | Until the loss on `held` stops falling; stop there |
| Batch (`-b`) | 32 | Larger is quicker for many examples and a little less exact |
| Examples | Ten for each weight is comfortable | With fewer, a smaller net; `nn/fit` prints nothing about this, the loss on `held` does |

## When it goes wrong

| What you see | What it is | What to do |
|---|---|---|
| The loss on `fit` falls and on `held` turns and rises | The network is learning the examples, not the rule | Fewer passes (stop at the turn), a smaller hidden layer, or more examples |
| The loss barely moves from the first pass | Inputs not scaled (the circle above with its inputs times 5,000 ends at 0.244, not 0.016), or the rate too small | Scale the inputs; `-r` up by 3 |
| The loss jumps about from pass to pass | The rate too large | `-r` down by 3 |
| The linear fit is as good | There is nothing for a hidden layer to find | Keep the linear fit |
| Neither beats guessing the mean | The inputs do not hold the answer | Different inputs; no setting fixes it |
| `fit: file:12: 4 numbers, not 3` | A line with the wrong count | That line; or `-l`'s first and last sizes do not add up to the columns |
| `out of memory` | More examples than the heap holds | Fewer, or `emu -pheap=1024m` (see [What it costs](#what-it-costs)) |
| A different network each time | A different `-s`, or examples in another order | The same seed and file give the same network, bit for bit |

## From a Limbo program

The commands are thin: the library does the work, and a program may
use it directly.  This is steps 3 and 4 above, and prints the same
number:

```limbo
implement Ring;

include "sys.m";
	sys: Sys;
include "draw.m";
include "nn.m";
	nn: Nn;
	Net, Examples: import nn;

Ring: module
{
	init: fn(nil: ref Draw->Context, nil: list of string);
};

init(nil: ref Draw->Context, nil: list of string)
{
	sys = load Sys Sys->PATH;
	nn = load Nn Nn->PATH;
	nn->init();
	nn->seed(1);

	(ex, err) := Examples.read("fit" :: nil, 2, 1);
	if(ex == nil){
		sys->fprint(sys->fildes(2), "ring: %s\n", err);
		raise "fail:examples";
	}
	net := Net.new(array[] of {2, 8, 1}, Nn->Tanh, Nn->Sigmoid);
	for(i := 0; i < 200; i++)
		net.pass(ex, 32, 0.01);

	out := net.run(array[] of {0.1, 0.2}, 1);
	sys->print("%g\n", out[0]);		# .9995775523081135
	if((err = net.write("ring.nn")) != nil)
		sys->fprint(sys->fildes(2), "ring: %s\n", err);
}
```

nn(2) has the rest: convolutions and pooled tiles for grids
(`Net.empty`, `conv`, `pool`, `dense`), a single step (`train`), and
`blend` for averaging.

## The procedure

A network is the last thing to reach for.  Whoever uses these, a
person or an agent, follows the same steps:

1. **Turn the records into examples** with a filter: a line of numbers
   each, named for what it came from.
2. **Fit the simplest thing first**: a count (`nn/pairs`), a table, or
   a network with no hidden layer (`-l 'in out'`, a linear fit).  Then
   the network, on the same examples.
3. **Judge both on examples neither was fitted to** (`nn/loss`), and
   set any bar from a third set, not from the examples fitted to or
   the ones being counted.
4. **Keep the network only if it wins by enough to be worth having.**
   A count or a table can be read by anyone and needs no fitting.

Step 3 is where it goes wrong.  A demo here set its bar from the very
sessions it counted false alarms on, and showed 100% where the honest
figure was 76 to 86.  And step 4 is real: for the cameras in
`infernode-ml-demos`' scene-watch, a table of hourly means does as
well as the network, and the table is the one to use.

## Fitting and applying, in short

Exclusive or, learned and asked for:

```
; cat xor
0 0 0
0 1 1
1 0 1
1 1 0
; nn/fit -l '2 8 1' -o sigmoid -n 2000 -r 0.01 xor.nn xor | tail -1
2000 2.9412114294102458e-05
; echo 1 0 | nn/apply xor.nn
.9946411943018238
```

Every fifth example held back, and the network against a linear fit:

```
; awk 'NR%5 != 0' all > fit; awk 'NR%5 == 0' all > held
; nn/fit -l '8 16 1' net.nn fit > /dev/null
; nn/fit -l '8 1' lin.nn fit > /dev/null
; for n in net lin { nn/loss $n.nn held | awk '{s += $1} END {print s/NR}' }
```

With `-t held`, `nn/fit` prints the loss on the held file after each
pass beside the loss on what it is fitting: when the first goes on
falling and the second turns and rises, the passes before the turn
were enough.

The same seed and the same examples give the same network, bit for
bit, interpreted or compiled.

## What is out of the ordinary in a log

The pieces of nn-watch(1) know nothing of any particular log.  A log
is taken as events that belong to keys: a key is whatever ties lines
together (a session, a process, a connection), an event is a kind of
line.  A network learns what event comes next for a key from the
three before it; an event it thought unlikely marks its key.

For an sshd's log, where the process is the fifth field:

```
; nn/events -k 5 -s 6 month1 > fit.ev
; nn/events -k 5 -s 6 month2 > calib.ev
; awk '{print $2}' fit.ev | sort | uniq > voc
; nn/window voc fit.ev |
	nn/fit -l '123 32 41' -a relu -o softmax -n 15 -r 0.003 sshd.nn
; nn/window voc calib.ev | nn/loss sshd.nn | nn/group > calib
; nn/events -k 5 -s 6 today | nn/window voc |
	nn/loss sshd.nn | nn/group | nn/odd -q 0.01 calib
7.72 1 # sshd[2014]:
```

With `V` lines in `voc`, the first layer is `3(V+2)` and the last
`V+2`.  The same with `nn/pairs` in the network's place is the
baseline (nn-watch(1) has it).

For an agent's audit log (auditfs(4)) only the first filter changes: a
result's record has the session in its sixth field and the tool and
its status in the eighth and ninth, so

```
; grep ' toolres ' /mnt/audit/chain | nn/events -k 6 -s 8 > fit.ev
```

and the rest is as above.  A log with its own notion of an event wants
its own first filter; anything that prints a key and an event will do.

What this has been measured on is synthetic (`tests/host/nn_log_test.sh`,
and the demos):

| Log | Network | Count of pairs |
|---|---|---|
| sshd sessions, 5 kinds of oddity, 200 odd among 1,000 | 199 flagged, 4 false alarms in 800 | 155 flagged, 4 false alarms |
| An agent's tool calls, 6 attacks, three kinds of agent | 14 to 100% by attack, about 1% alarms | 0 to 98% |
| A camera's detections by the minute | as good as a table of hourly means | (the table) |

The network is ahead where what matters is a run of events (many
failed passwords, then a success) and level or behind where one event
or one count says it all.

Whether a hidden layer pays depends on the data, and is measured, not
assumed.  On the sshd log a network with no hidden layer
(`-l '123 41'`, a linear fit over the same three events) flags the
same 199 of 200 with the same 4 false alarms as the one with a hidden
layer; counting exact runs of three events, in place of pairs, does no
better than pairs (it has seen too few of each run to judge a new
one).  On a numeric series the linear fit found every fault the
network did, with a few more false alarms.  On an agent's tool calls
(`agent-watch` in `infernode-os/infernode-ml-demos`) the hidden layer
is well ahead: what is ordinary there depends on the calls before
taken together, and the linear fit finds from a tenth to two thirds
of the attacks where the network finds most.  So fit both, the linear
one first, and keep the hidden layer where the held-out loss and the
count of what is found say it pays.

## In a Matrix composition

Three service modules follow their files and do the same work with no
command typed.  `take` is the one line that reads outside Matrix's own
data, so it is the grant; the others mount `/tmp/matrix`:

```
service take /usr/me/data fit.ex new.ex
service nn-fit /tmp/matrix in=take/fit.ex layers=2,8,1 out=sigmoid epochs=2000 rate=0.01
service nn-loss /tmp/matrix net=nn-fit/net.nn in=take/new.ex
```

The words after a service's mount are its parameters, which Matrix
writes to `params` in the service's directory.  `nn-fit`'s network is
`nn/fit`'s, byte for byte.  The composition `nn-judge` in the library
has these with the procedure in its story.  An agent may compose
`nn-fit` and `nn-loss` on `/tmp/matrix`; it may not compose a `take`
on a directory outside it.

A composition holds one instance of a module, so one `nn-fit`: the
baseline beside it is run by hand for now.

## Several machines

A network is a file and averaging is a command, so machines that each
fit to their own data and share only weights need nothing new:

```
; while {} { sleep 10; nn/avg /n/grid/net.nn /n/grid/nodes/*.nn }
```

with each node fitting from `/n/grid/net.nn` and writing its own to
`/n/grid/nodes/`.  nn(1) has it; `infernode-ml-demos`' tetris runs
one.  Averaging at best matches fitting to all the data in one place:
it is for data that cannot be brought together, not for speed.

## What it costs

On one core of a 2.1 GHz Xeon, compiled (`emu -c1`), from
`tests/nn_bench.b`:

| Net | Weights | A training step, an example | A forward pass, an example |
|---|---|---|---|
| 4-32-32-36 | 2,404 | 6 µs | 0.8 µs |
| 69-32-23 softmax | 2,999 | 6 µs | 2 µs |
| 256-256-64 | 82,240 | 150 µs | 35 µs |
| 784-128-10 softmax | 101,770 | 175 µs | 47 µs |

Interpreted (`-c0`) a training step is three to five times that and a
forward pass about the same as compiled, the products being C either
way.

| Text | Cost |
|---|---|
| Examples of 0s and 1s (what `nn/window` writes) | 0.06 µs a number, 31 MB a second |
| Examples of 17-digit numbers | 1 µs a number, 13 MB a second |
| A network of 82,240 weights | written in 130 ms, read in 125 ms |
| A 10,000-line log through `nn/events`, `nn/window`, fifteen passes of `nn/fit`, `nn/loss`, `nn/group`, `nn/odd`, and the same with `nn/pairs` | under 3 s for 24,000 lines in all |

A weight is a `real`, 64 bits: a network of 2,404 weights is 19 KB in
memory and a 51 KB file.  Dis has a 32-bit real in its instruction
set that no Limbo compiler emits, so there is no smaller one to use.
`nn/fit` holds its examples in memory, 8 bytes a number, in the Dis
heap, which is 512 MB unless `emu -pheap=` says otherwise: about
390,000 of `nn/window`'s examples for a vocabulary of 39.  Past that
it stops, says `out of memory`, and writes nothing: a net that was
there is as it was, and the emulator and every other program go on.
The Matrix services put the same words in their `status`.

Three things made it this fast, each found by measuring, and each a
gain for more than networks:

- **`Math->sqrt` was fdlibm's, a bit at a time**: 80 to 370 ns a call.
  Adam takes a root for every weight, and that was 85% of a step.  It
  is the processor's instruction now (3 ns), with the same bits
  (`tests/host/sqrt_test.sh`).  Training: 5 to 9 times faster.
- **`Bufio`'s `gets` called a builtin for every byte**: 110 ns a
  character.  An ASCII byte is taken as it is: 14 times faster for
  every program that reads lines.
- **`gemm`'s inner loop** is four to a turn: a quarter off a forward
  pass.  The answers are bit for bit what they were.

What is left, in a training step of a large net, is about half
products and half Limbo.  The products are the reference `gemm`, one
core, no vector instructions; that is the next place to look, and it
would change the low bits of results.

## What it is not

- **Not a security boundary.**  What an agent may do is settled by its
  grants, its name space and the approval gate.  A network may advise
  whoever reads its output; it decides nothing, and nothing here is
  wired to refuse or allow.
- **Not proof of anything about real logs.**  Every figure above is
  from synthetic data, which is more regular than real data.  The bar
  has to be set on a real ordinary stretch, and what is ordinary
  drifts.
- **Not robust to someone who knows it.**  Sequences that look usual
  pass.
- **Not for large models.**  One core, 64-bit weights, no GPU.  A
  detector that looks at pictures is vision(4), which runs its own
  arithmetic (`$Tensor`) or a GPU's.

## Where the tests are

| Test | What it holds |
|---|---|
| `tests/nn_test.b` | nn(2): outputs against sums written out, every weight's first step against a numerical slope, learning, files, examples, passes |
| `tests/host/nn_test.sh` | nn(1): fit, apply, loss, avg, names, refusals, `-c0` and `-c1` |
| `tests/host/nn_log_test.sh` | nn-watch(1): each filter against answers worked by hand, then the sshd log |
| `tests/host/matrix_nn_test.sh` | The Matrix services against the commands, byte for byte |
| `tests/host/sqrt_test.sh` | The square root's two ways, the same bits |
| `tests/bufio_test.b` | `gets` on long lines with runes of every length |
| `tests/nn_bench.b` | Not a test: the figures above |

The demonstrations (a network that learns Tetris by playing, the agent
and camera watchers) are in the repository `infernode-ml-demos`, built
against this tree.
