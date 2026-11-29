# What a composition's crossings cost

`tests/crossbench.b` (built by `tests/mkfile` to `/dis/tests/crossbench.dis`)
measures each crossing a composition is built from: a channel, a system call,
a pipe, a file2chan file, a 9P server in Limbo, export(2) over a pipe and over
TCP, a module load, a command, a bind, a FORKNS spawn, a host program through
`os`, the plumber, and 9P over sdg(2); the same on one core and from another
Dis VM where it can be. The figures measured so far, and the machines, are in
its header comment.

The scripts here set up the cases `crossbench run` cannot make alone: other
machines, encryption, sdg and the plumber. Each is an Inferno shell script,
run inside InferNode, working in `/tmp/xb` and expecting the benchmark there:

```
cp /dis/tests/crossbench.dis /tmp/xb/crossbench.dis
```

| Script | What it measures |
|---|---|
| (none) `crossbench.dis run /tmp/xb` | every local crossing, same VM and VM 0 to VM 1 |
| `keys.sh` | makes the keys the authenticated mounts use (once; copy `/tmp/xb/keys/default` to the other machines) |
| `loop.sh` | 9P over TCP on the loopback, plain and AES-256-GCM |
| `serve.sh PLAIN ENC` + `client.sh HOST PLAIN ENC LABEL` | 9P between two machines, plain and AES-256-GCM |
| `sdg.sh` | 9P over sdg (UDP) on the loopback |
| `sdgserve.sh PORT` + `crossbench.dis sdg KEYDIR udp!HOST!PORT MNT LABEL` | 9P over sdg between two machines |
| `plumb.sh` | a message through the plumber and back |
| `jit.sh` | jitbench v1 and v2, three JIT runs and one interpreted (native kernel) |
| `native.sh [DIS LIB]` | all of the above that one board can do alone, in one run on a native kernel, with another `dis` and `lib` (copied beside the card's) bound over `/dis` and `/lib` first; the kernel's sha1 in `versions.txt` |

`remote` and `sdg` report a read, an open-read-close and bulk 8K writes
through the mount, so every transport is measured by the same code with the
mount made outside it.

## On a board

The board's network console takes shell lines; `ncsend.py` copies a file to it
(as uuencode, through `uudecode`). From a machine on its network:

```sh
export PIHOST=192.168.1.100           # the board
python3 tests/bench/crossings/ncsend.py dis/tests/crossbench.dis /tmp/xb/crossbench.dis
python3 tests/bench/crossings/ncsend.py tests/bench/crossings/loop.sh /tmp/xb/loop.sh
python3 ~/pitools/netcons.py 'sh /tmp/xb/loop.sh > /tmp/xb/loop.txt >[2=1] &'
python3 ~/pitools/netcons.py 'cat /tmp/xb/loop.txt'      # until it says loopdone
```

The board must be idle (no soak; see docs/arm64-jit's board files), and what
the scripts start must be stopped after: `crossbench run` kills its own roles,
but listeners and sdgsrv are in process group 1 with the system, so kill them
by pid, one `echo kill > /prog/N/ctl` each, never `killgrp`. `/n` is not
writable on the boards, hence `/tmp/xb`.

## Hosted

```sh
./emu/Linux/o.emu -c1 -r$PWD sh -l -c 'cp /dis/tests/crossbench.dis /tmp/xb/; /tmp/xb/crossbench.dis run /tmp/xb'
```

and the scripts the same way (`sh -l /tmp/xb/loop.sh`). `#C` is there, so
`run` adds the host-program crossing. Repeat under `-c0` for the interpreter.

## Between machines, as measured on 2026-11-29

The Pi 5 served (`serve.sh 17471 17472`, `sdgserve.sh 17482`) and minipc's
hosted emulator was the client, both wired on one switch; ping between them
0.21 ms at best, 0.32 ms on average. A host firewall that refuses inbound
connections (minipc's ufw) decides which machine can serve: the reverse, the
Pi as client, needs the port opened there first.
