#!/dis/sh.dis
#
# wm/shell under wm/wm, typed at through /dev/keyboard, for
# tests/host/wm_shell_test.sh (not a test: the runner runs every
# script in tests/inferno).  After each step the transcript, as the
# window serves it for Veltro (#sshell/fs's body, mounted at
# /mnt/shell), is copied to
# /tmp/body.<step>, and the windows (a read of /chan/wmwindows) are
# printed as "R <step> ...".  The processes (/prog/*/status) are
# copied to /tmp/procs.before and procs.after, before the window and
# after its shell exits.
#
load std expr

fn ptr { echo m $1 $2 $3 > /dev/pointer }
fn key { echo -n $* > /dev/keyboard }
# a key by its code, in hex: 4 is ^D, a newline
fn code { unicode -t $1 > /dev/keyboard }
fn line { key $*; code a }
fn snap { sleep 2; cp /mnt/shell/body /tmp/body.$1; echo R $1 `{cat /chan/wmwindows} }

sleep 1
cat /prog/*/status > /tmp/procs.before
@{pctl forkns; wm/shell} &
sleep 4
w=`{cat /chan/wmwindows}
echo R start $w
mount -A '#sshell/fs' /mnt/shell
# a click well inside the window, below the prompt: the caret at the end
x=${expr ${index 2 $w} ${index 4 $w} + 2 /}
y=${expr ${index 3 $w} ${index 5 $w} + 2 /}
ptr $x $y 1
ptr $x $y 0
sleep 1

line echo hello
snap echo

# Backspace with nothing typed takes nothing of the output or the prompt,
# and a command typed after it runs (it deleted the output and the
# prompt, and the command, glued to the output's line, was never sent)
for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 { code 8 }
line echo afterdel
snap backspace

# a line of old output edited in place and run again by the menu's send,
# as in rio and Inferno's wm/sh: a click at the end of the first line
# ("; echo hello") puts the caret there, x is typed there (it went to
# the command line instead, and the old line could not be changed), a
# double-click at its end selects the line, and button 2's menu, moved
# down to its fifth entry, sends it
x1=${expr ${index 4 $w} 30 -}
# the menu is posted with its first entry under the pointer; its
# entries are about 19 pixels apart, so 75 down is the middle of send
menustep=75
y0=${expr ${index 3 $w} 12 +}
ptr $x1 $y0 1
ptr $x1 $y0 0
sleep 1
key x
sleep 1
ptr $x1 $y0 1
ptr $x1 $y0 0
ptr $x1 $y0 1
ptr $x1 $y0 0
sleep 1
ptr $x1 $y0 2
sleep 1
ptr $x1 ${expr $y0 $menustep +} 2
sleep 1
ptr $x1 ${expr $y0 $menustep +} 0
sleep 1
snap editsend

# ^D ends what is typed without a newline, and on its own is end of file
line cat
sleep 1
key abc
code 4
sleep 1
code 4
sleep 1
line echo catdone
snap eof

# ^P brings the last line sent back
code 10
code a
snap history

# ^C discards what is typed and not sent
key echo discarded
code 3
line echo kept
snap discard

# the arrow and other keys move the caret and type nothing: Left, c,
# End, F1, Insert, e makes abcde of abd
key echo abd
code e014
key c
code e011
code e041
code e063
line e
snap arrows

# ESC holds what is typed until ESC again
code 1b
line echo held
snap holding
code 1b
snap released

# raw mode: a key at a time, not echoed, to a program holding consctl
line '{echo rawon >[1=3]; read 1; echo gotraw} >[3] /dev/consctl'
sleep 1
key x
snap raw
line echo cooked
snap cooked

# shctl takes its commands
line 'echo cwd /shctl/dir > /chan/shctl; echo button b b > /chan/shctl; echo clear > /chan/shctl; echo shctl^$status'
snap shctl

# the shell exits, and its window goes
line exit
snap exit
sleep 2
cat /prog/*/status > /tmp/procs.after

# -c: a command run, and the window gone when it is done
@{pctl forkns; wm/shell -c 'sleep 4'} &
sleep 2
echo R cmd-running `{cat /chan/wmwindows}
sleep 5
echo R cmd-done `{cat /chan/wmwindows}

echo R done
echo halt > '#c/sysctl'
