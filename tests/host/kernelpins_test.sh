#!/bin/bash
#
# tests/host/kernelpins_test.sh
#
# Bugs that only a board under load shows, held by reading the source.
# Each was hours on the bench (2026-11-01), and each is one line someone
# could tidy back:
#
#   idlehands    core 0 in wfi: ready()'s sev does not end that, so a
#                process needing core 0 waited a clock tick each time:
#                gigabit input at 300 Mbit/s with nothing lost.
#   runproc      back round the run queue lock at splhi with no pause:
#                ready() starved until lock() panicked "lock loop".
#   lock window  a proc preempted between winning a lock and recording it,
#                pinned to a core with a spinner at PriLock: deadlock,
#                "lock loop ... held by pc 0x0", within the hour (#640,
#                closed in master by taking PriLock before the tas).
#   up           a parameter called up: it is a macro, and clang then
#                deleted the rest of the function, loop exit and all.
#   kfs idle     kfs marks itself clean only when idle for longer than a
#                drive's write-back, or the mark can reach the medium
#                ahead of the data it speaks for.
#   ceilings     the pools' ceilings must not add up to more than there
#                is, and no heap may take the kernel's share.
#   ssthresh     after a loss, half the flight (RFC 5681), in a field as
#                wide as cwind: set to one segment, the window grew back
#                a segment a round trip and never doubled; a ushort
#                wraps half a scaled window (2026-11-10).
#   loopback     the loopback queue holds several of TCP's 512K windows:
#                at 128K it dropped 95% of a Pi 4's loopback traffic
#                (2026-11-10).
#   usable       TCP's usable window is unsigned: with more in flight than
#                the window allows, the difference wrapped to 4G and the
#                sender sent past the window, all of it dropped
#                (2026-11-10, devssl over loopback at 1 MB/s).
#   sack         TCP counts an ACK that SACKs new data as a duplicate, and
#                takes a segment for lost once more than three segments
#                above it are SACKed; its record of the highest SACKed
#                starts at snd.una.  A 9P peer sends its ACKs with its next
#                requests and SACKs all that follows a hole in one or two:
#                at 1% loss three in four losses waited for the timer, and
#                with the record left at 0 the rule was off in half the
#                sequence space (2026-11-11).
#   clock        the time of day is tod.c's (the hardware counter), not
#                boot time plus the tick count; the tick is armed before
#                timerintr() arms its deadline, not after; every overdue
#                tick is counted. Each ARM board lost 2.6 to 4.5 s an
#                hour (2026-11-13).
#   unbind       devether's unbind empties the output queue (a hung-up
#                queue still gives what it holds: the writer sent a full
#                queue to a device being reset), and bind waits for the
#                last data path's reader and writer to go (it freed the
#                buffer an old writer was sending from) (2026-11-21).
#
#   runq bit     runproc clears the bit of the queue it took a process
#                from, not of the process's priority now: a proc readied
#                at PriLock whose unlock put its priority back left
#                PriLock's bit set with nothing queued, and every unlock
#                and tick yielded to nothing (#1368, Pi 5, 2026-12).
#   Pi 5 BT UART the DesignWare UART's receive timeout with nothing to
#                read is ended by a read of RBR (a million interrupts a
#                second, one core lost: #1368), a busy detect by a read
#                of USR, and every LCR write is read back until it holds
#                (written while receiving it is ignored, and the divisor
#                went into THR and IER).
#   BT power     BT_ON is switched with the chip's CTS (our RTS and
#                automatic flow control) held off across its rising
#                edge, or the controller comes up in autobaud mode and
#                answers HCI_Reset and then nothing.
#   RP1 EEE      the Pi 5's PHY has Energy Efficient Ethernet turned off
#                (MMD 7.60 cleared): left on, 9P bulk lost a fifth.
#   device modes #G, #I2C, the camera and the fan open to whoever has
#                them in their name space (0666): at 0664/0660 a pin
#                exported to another machine read and did not write.
#   32000        audioctl's rate table has 32000 (HDMI's least) and
#                48000 on the native kernels and the emulator.
#
# Usage: tests/host/kernelpins_test.sh
#

set -u
ROOT="${ROOT:-$(cd "$(dirname "$0")/../.." && pwd)}"
cd "$ROOT" || exit 1
fail=0
ok() { echo "PASS: $1"; }
no() { echo "FAIL: $1"; fail=1; }

idle=$(sed -n '/^idlehands(void)/,/^}/p' os/arm64/main.c | grep -v '^[[:space:]]*\*\|/\*')
if echo "$idle" | grep -q '"wfi' ; then no "idlehands has a wfi: sev will not wake it"
elif echo "$idle" | grep -q '"wfe'; then ok "every core idles in wfe"
else no "idlehands has no wfe"; fi

retry=$(sed -n '/^runproc(void)/,/^}/p' os/port/sched.c | grep -A22 'if(p == 0 || p->mach) {' | grep -v '^[[:space:]]*\*\|/\*')
if echo "$retry" | grep -q 'spllo' && echo "$retry" | grep -q 'microdelay'; then ok "runproc's retry lets go, with interrupts on"
else no "runproc's retry spins on the run queue lock"; fi

l=$(sed -n '/^lock(Lock/,/^}/p' os/port/taslock.c | grep -v '^[[:space:]]*\*\|/\*')
# Closed either way: interrupts off from the test-and-set until the
# priority is raised, or (master's #640) PriLock raised before it, so a
# holder preempted after winning is already in line with the spinner.
tasline=$(echo "$l" | grep -n '_tas(&l->key) == 0' | tail -1 | cut -d: -f1)	# the loop's, not the early no-process path's
priline=$(echo "$l" | grep -n 'up->pri = PriLock' | head -1 | cut -d: -f1)
if echo "$l" | grep -B1 '_tas(&l->key) == 0' | grep -q 'splhi' && echo "$l" | tail -3 | grep -q 'splx'; then ok "a lock is taken and recorded with interrupts off"
elif [ -n "$tasline" ] && [ -n "$priline" ] && [ "$priline" -lt "$tasline" ]; then ok "a lock is taken at PriLock: the holder cannot be passed over by a spinner"
else no "lock() can be preempted between taking a lock and recording it"; fi

bad=$(grep -rnE '\b(int|long|ulong|uint|char\*?|void\*?|Proc\*?|\*)[[:space:]]+\*?up[[:space:]]*[,);]' \
	os/bcm os/bcm2712 os/bcm2711 os/bcm2837 os/arm64 --include='*.c' --include='*.h' 2>/dev/null | grep -v '^\S*:[0-9]*:[[:space:]]*\*\|/\*\|\bProc\s*\*up\b')
if [ -z "$bad" ]; then ok "nothing is called up but up"; else echo "$bad"; no "a variable or parameter called up"; fi

m=$(sed -n '/#ifdef POOLBYNEED/,/#else/p' os/arm64/main.c)
if echo "$m" | grep -q 'mem - mainmax - imagmax' && echo "$m" | grep -q 'heapreserve = mainmax + imagmax'; then ok "the pools fit in memory, and the heaps leave the kernel its share"
else no "POOLBYNEED: the ceilings no longer fit in memory"; fi
if grep -q 'heapreserve != 0' os/port/alloc.c; then ok "poolalloc keeps the reserve"; else no "poolalloc ignores heapreserve"; fi

rx=$(sed -n '/^tcprxmit(Conv \*s)/,/^}/p' os/ip/tcp.c)
if grep -Eq '^[[:space:]]*u32int[[:space:]]+ssthresh;' os/ip/tcp.c && echo "$rx" | grep -q 'ssthresh = flight/2'; then ok "a loss halves ssthresh from the flight, in 32 bits"
else no "tcprxmit's ssthresh is not half the flight in a u32int"; fi
lbq=$(sed -n 's/.*lb->q = qopen(\([0-9*]*\), Qmsg.*/\1/p' os/ip/loopbackmedium.c)
if [ -n "$lbq" ] && [ $(( $lbq )) -ge $(( 4*512*1024 )) ]; then ok "the loopback queue holds four 512K windows ($(( $lbq )) bytes)"
else no "the loopback queue is ${lbq:-not found}: less than four of TCP's 512K windows"; fi
out=$(sed -n '/^tcpoutput(Conv \*s)/,/^}/p' os/ip/tcp.c)
unguarded=$(echo "$out" | grep -B1 'usable -= sent;' | grep -vc -e 'usable -= sent;' -e 'if(usable > sent)' -e '^--$')
if echo "$out" | grep -q 'usable -= sent;' && [ "$unguarded" = 0 ]; then ok "TCP's usable window never wraps below what is in flight"
else no "tcpoutput subtracts what is in flight from an unsigned usable window without a check"; fi
upd=$(sed -n '/^update(Conv \*s, Tcp \*seg)/,/^}/p' os/ip/tcp.c)
if echo "$upd" | grep -q 'newsack ||' && echo "$upd" | grep -q 'sackhigh - tcb->snd.una >' \
   && [ "$(grep -c 'snd.sackhigh = tcb->snd.una;' os/ip/tcp.c)" -ge 2 ] && grep -q 'rsackr\[tcph->nrsack++\]' os/ip/tcp.c
then ok "TCP takes SACKs as duplicates and as loss by bytes, the record starting at snd.una"
else no "TCP's loss detection does not use the peer's SACK blocks (or sackhigh is not started at snd.una)"; fi

idle=$(sed -n 's/^Idlems: con \([0-9]*\);.*/\1/p' appl/cmd/disk/kfs.b)
flush=$(sed -n 's/^[[:space:]]*Flushms[[:space:]]*= \([0-9]*\),.*/\1/p' os/bcm2712/nvme.c)
if [ -n "$idle" ] && [ -n "$flush" ] && [ "$idle" -gt "$flush" ]; then ok "kfs waits $idle ms, the drive flushes every $flush"
else no "kfs's idle mark ($idle ms) must outlast the drive's write-back ($flush ms)"; fi

for f in os/arm64/clockgt.c os/bcm2837/clock.c; do
	ci=$(sed -n '/^clockintr(Ureg/,/^}/p' $f | grep -v '^[[:space:]]*\*\|/\*')
	a=$(echo "$ci" | grep -n 'armtick();' | cut -d: -f1 | xargs)
	t=$(echo "$ci" | grep -n 'timerintr(u, 0);' | cut -d: -f1)
	if [ -n "$t" ] && [ $(echo $a | wc -w) -eq 1 ] && [ "$a" -lt "$t" ]; then ok "$f arms the tick before timerintr's deadline"
	else no "$f: clockintr must call armtick() once, before timerintr(), or the tick runs late and the clock loses it"; fi
done
sec=$(sed -n '/^seconds(void)/,/^}/p' os/port/tod.c)
if echo "$sec" | grep -q 'todget' && ! grep -q 'boottime' os/port/devcons.c os/port/tod.c; then ok "the time of day is the hardware counter's"
else no "seconds() is not todget()'s: the time of day loses every missed tick"; fi
if sed -n '/^timerintr(Ureg/,/^}/p' os/port/portclock.c | grep -q 'm->ticks += callhzclock - 1'; then ok "timerintr counts every overdue tick"
else no "timerintr runs hzclock once however many ticks were due"; fi

# A Prog killed in a USB transfer: waittd's Stop Endpoint goes through
# ctlrcmd, whose wait raised at once for the killed caller (upkilled),
# aborting the command ring; the next pass took that for a dead
# controller and reset the bus (a Wi-Fi adapter's reader killed, Pi 5).
cc=$(sed -n '/^ctlrcmd(Ctlr \*ctlr, u32int c, u32int s, u64int p, u32int \*er)$/,/^}/p' os/port/usbxhci.c | grep -v '^[[:space:]]*\*\|/\*')
if echo "$cc" | grep -q 'up->killing = 1' && echo "$cc" | grep -q 'up->killing = okilling'; then ok "an xHCI command waits under up->killing"
else no "ctlrcmd's wait must be made under up->killing, or a killed caller's Stop Endpoint resets the controller"; fi
wt=$(sed -n '/^waittd(Wait \*w, int tmout)$/,/^}/p' os/port/usbxhci.c)
if echo "$wt" | grep -q 'if(serr == nil){' && echo "$wt" | grep -A3 'if(serr == nil){' | grep -q 'return ccerrstr'; then ok "a transfer stopped for a kill is returned, not waited for again"
else no "waittd must return a transfer its Stop Endpoint finished, or a killed Prog's next wait calls for recovery"; fi
unb=$(sed -n '/^etherunbind(Ether \*e)/,/^}/p' os/port/devether.c)
if echo "$unb" | grep -q 'qhangup(e->oq' && echo "$unb" | grep -q 'qflush(e->oq)'; then ok "devether's unbind hangs up and empties the output queue"
else no "devether's unbind leaves frames in the output queue for the writer to send after it"; fi
gone=$(grep -c 'etherprocgone(e);' os/port/devether.c)
if [ "$gone" -ge 2 ] && grep -q 'e->nproc = 2;' os/port/devether.c && grep -q 'e->nproc > 0)' os/port/devether.c
then ok "devether's bind waits for the last reader and writer to go"
else no "devether's bind can start a data path beside an old writer still sending from the buffer it frees"; fi

# A window on the visible screen freed (memldelete) is flushed at once: a
# client that had it by name (wm/osk, from wm/wm) frees it with no visible
# flush after, and the area under it waited on the screen for whatever
# flushed next (a phone kept the keyboard's keys after it was hidden, the
# screen's memory already the background).  scap reads that memory, so no
# test drawing through SDL's dummy driver can see it.
fd=$(sed -n '/^drawfreedimage(DImage/,/^}/p' port/devdraw.c | grep -v '^[[:space:]]*\*\|/\*')
if echo "$fd" | grep -A3 'drawfreedscreen(ds);' | grep -q 'drawflush();'
then ok "a window freed on the screen is flushed at once (devdraw's drawfreedimage)"
else no "a window freed on the screen waits for some other flush to be shown gone"; fi

# A board's network console session has the connection server and DNS:
# its namespace is a copy of init's, made before the boot's profile
# starts ndb/cs and ndb/dns (posted as #scs and #sdns), so it had no
# /net/cs and a dial of a name went to /net/net/clone (getauthinfo from
# a Pi 4's console).  The bare-metal test's kernel carries no ndb/cs, so
# the session is checked by reading netshell; seen on a Pi 4.
ns=$(sed -n '/^netshell(/,/^}/p' os/init/osinit.b)
if echo "$ns" | grep -q 'sys->bind("#scs", "/net", Sys->MBEFORE)' &&
   echo "$ns" | grep -q 'sys->bind("#sdns", "/net", Sys->MBEFORE)' &&
   [ "$(echo "$ns" | grep -n 'FORKNS' | cut -d: -f1)" -lt "$(echo "$ns" | grep -n '#scs' | head -1 | cut -d: -f1)" ]
then ok "a network console session binds the connection server and DNS (#scs, #sdns) after forking its namespace"
else no "a network console session has no /net/cs: a dial of a name fails from the board's console"; fi

# #1368: the run queue's bit is the queue's, not the process's priority now.
nc() { grep -v '^[[:space:]]*\*\|/\*'; }
rdy=$(sed -n '/^ready(Proc \*p)/,/^}/p' os/port/sched.c | nc)
rp=$(sed -n '/^runproc(void)/,/^}/p' os/port/sched.c | nc)
if echo "$rdy" | grep -q 'pri = p->pri;' && echo "$rdy" | grep -q 'rq = &runq\[pri\];' \
   && echo "$rdy" | grep -q 'occupied |= 1<<pri;' && ! echo "$rdy" | grep -q '1<<p->pri' \
   && echo "$rp" | grep -q 'occupied &= ~(1<<(rq - runq));' && ! echo "$rp" | grep -q 'occupied &= ~(1<<p->pri)'
then ok "a run queue's bit is set and cleared by the queue, p->pri read once (#1368)"
else no "sched: ready() and runproc() must use the queue's bit, not p->pri, or anyhigher() is true for good (#1368)"; fi

# The Pi 5's Bluetooth UART (DesignWare 16550).
ub=os/bcm2712/uartbt.c
bi=$(sed -n '/^interrupt(Ureg\*, void \*arg)/,/^}/p' $ub | nc)
if echo "$bi" | grep -A3 'iir == Iidtimeout && (R(Lsr) & (Ldr|Bi)) == 0' | grep -q '(void)R(Rbr);'
then ok "the Pi 5's BT UART ends an empty receive timeout by reading RBR (#1368)"
else no "$ub: a receive timeout with nothing to read must read RBR, or it is taken a million times a second (#1368)"; fi
if echo "$bi" | grep -A2 'iir == Iidbusy' | grep -q '(void)R(Usr);'
then ok "the Pi 5's BT UART ends a busy detect by reading USR"
else no "$ub: a busy-detect interrupt must read USR, or it is taken again for ever"; fi
lc=$(sed -n '/^lcr(u32int v)/,/^}/p' $ub | nc)
raw=$(grep -v '^lcr\|^[[:space:]]*R(Lcr) = v;' $ub | grep -c 'R(Lcr)[[:space:]]*=[^=]')
if echo "$lc" | grep -q 'if((R(Lcr) & 0xFF) == (v & 0xFF))' && echo "$lc" | grep -q '(void)R(Usr);' && [ "$raw" = 0 ]
then ok "every LCR write on the Pi 5's BT UART is read back until it holds"
else no "$ub: LCR must be written through lcr(), read back, USR read while it does not hold ($raw raw writes)"; fi
bp=$(sed -n '/^btuartpower(int on)/,/^}/p' $ub | nc)
clr=$(echo "$bp" | grep -n 'R(Mcr) = mcr & ~(u32int)(Rts|Afe);' | cut -d: -f1)
pw=$(echo "$bp" | grep -n 'btpower(on);' | cut -d: -f1)
rst=$(echo "$bp" | grep -n 'R(Mcr) = mcr;' | cut -d: -f1)
if [ -n "$clr" ] && [ -n "$pw" ] && [ -n "$rst" ] && [ "$clr" -lt "$pw" ] && [ "$pw" -lt "$rst" ] \
   && grep -q '{ "hci0", &btphysuart, btuartpower }' $ub
then ok "the Pi 5's radio is powered with its CTS held off, and #H's power uses it"
else no "$ub: BT_ON must be switched with RTS and AFE off across it, or the radio comes up autobauding"; fi

# The Pi 5's Ethernet PHY: Energy Efficient Ethernet off.
at=$(sed -n '/^attach(Ether \*edev)/,/^}/p' os/bcm2712/etherrp1.c | nc)
if echo "$at" | grep -q 'mdiow(ctlr, 14, 0x003C);' && echo "$at" | grep -A2 'mdiow(ctlr, 13, 0x4007);' | grep -q 'mdiow(ctlr, 14, 0);'
then ok "the RP1 port's PHY advertises no Energy Efficient Ethernet"
else no "os/bcm2712/etherrp1.c: EEE (MMD 7.60) must be cleared, or 9P bulk loses a fifth"; fi

# Device files a board's name space hands out are open to whoever has them.
modes=$( { grep -n '"fan",' os/bcm/devarch.c; grep -n '"ctl",\|"frame",' os/bcm/devcam.c;
	   grep -n 'devdir(c, q, "ctl"\|devdir(c, q, "level"' os/bcm/devgpio.c; grep -n '"i2c0ctl",\|"i2c0data",' os/bcm/devi2c.c; } )
nm=$(echo "$modes" | grep -c .)
open=$(echo "$modes" | grep -c '066[6]\|0444')
if [ "$nm" -ge 7 ] && [ "$nm" = "$open" ]; then ok "#G, #I2C, the camera and the fan open to whoever has them ($nm files)"
else echo "$modes"; no "a board's device files must be 0666 (0444 to read): a pin exported to another machine could not be written"; fi

# 32000 (HDMI's least rate) and 48000 in audioctl's table, both kernels.
for f in os/port/audio-tbls.h emu/port/audio-tbls.c; do
	if grep -q '{ "32000", 32000 }' $f && grep -q '{ "48000", 48000 }' $f; then ok "$f takes 32000 and 48000"
	else no "$f: audioctl must take 32000 and 48000 ('rate 32000' was a bad argument on every board)"; fi
done

exit $fail
