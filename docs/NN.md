# Neural networks in InferNode

Small neural networks, made and trained in Limbo, as files and
filters.  This is the guide: what the pieces are, how they go
together, what they cost, and what they are not.  The manual pages
are the reference: nn(1), nn-watch(1), nn(2), nn(6).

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

## Fitting and applying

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
