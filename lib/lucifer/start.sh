# start.sh — the Assistant interface: Lucifer, its UI server, the agent's
# tool server and Lucia's bridge to it.  Run by the session
# (lib/sh/session) after the login and the services every interface
# uses; in the session's shell, so that what it mounts (/mnt/ui, /tool,
# the plumber's /chan) is the session's.  $board, $boardup and
# $noplumber are the session's.
luciuisrv
echo activity create Main > /mnt/ui/ctl
# The messages are activity 0's to hand on: /mnt/msg is the read-only
# summary (status), /mnt/msg/draft the proposal endpoint a task writes a
# draft to (queued for the user, never sent by itself), /mnt/msg/flag where
# a message is marked seen.  nsconstruct keeps each to that.  Without them
# meta.txt's and the message policy's ways to delegate mail were refused.
# git is not in the budget (-b): its worker keeps the name space tools9p
# started in, so what it adds, removes, checks out or pushes is bounded by
# no grant and staged by no overlay (its manifest says so).  A task given
# it could change the user's files unasked.  Give it to an activity by hand
# (budget-add git) where that is wanted; tests/host/default_budget_test.sh
# holds the line.
# The controls the agent uses itself (meta.txt, "simple controls"), each
# where what it is a client of is served.
direct=()
if {ftest -f /mnt/gps/position} {direct=($direct gps)}
if {ftest -f /mnt/alarm/list} {direct=($direct alarm)}
if {ftest -f /mnt/media/volume} {direct=($direct media)}
if {ftest -f /phone/phone} {direct=($direct call)}
/dis/veltro/tools9p -v -m /tool -b read,list,find,search,grep,write,edit,exec,launch,spawn,diff,json,webfetch,say,editor,fractal,memory,todo,plan,websearch,mail,calendar,keyring,present,gap,limbo,sms,dial,contacts,gps,alarm,media -p /dis/wm -p /mnt/msg:ro -p /mnt/msg/draft:rw -p /mnt/msg/flag:rw read list find present say hear task memory gap keyring editor shell limbo sms dial contacts mail calendar $direct
# /tmp is bound by lib/sh/profile; on Windows the bind has hit edge
# cases where it silently failed and the redirect below produced no log
# file (GH #230 sphynkx report). Force /tmp into existence and pre-create
# the log so the background redirect always has a writable target. If
# /tmp truly doesn't exist after this, the mkdir will print to stderr
# instead of being silenced.
mkdir -p /tmp
> /tmp/lucibridge.log
# The Tasks tab first: lucibridge may add a Welcome tab of its own, and
# a sleep between them only made this order likely.
echo 'create id=tasks type=taskboard label=Tasks' > /mnt/ui/activity/0/presentation/ctl
lucibridge -a 0 -v -s >[2] /tmp/lucibridge.log &

# Incoming messages reach the agent only when the user has turned it on
# (Settings, Messaging, which keeps messaging.local; or
# /lib/veltro/messaging.conf watch=on; shipped off).  After luciuisrv and
# activity 0, which msgwatch hands each message to.
watchset=/lib/veltro/messaging.conf
if {ftest -f /lib/veltro/messaging.local} {watchset=/lib/veltro/messaging.local}
if {grep -s '^watch=on' $watchset} {
	/dis/veltro/msgwatch.dis >[2] /tmp/msgwatch.log &
}

# Plumbing — route file-opens to the presentation view.  The stock Inferno
# plumber matches the user's rules (/usr/<user>/lib/plumbing) and then
# /lib/lucifer/plumbing, and forwards to the 'presentation' port; lucipres
# consumes it (plumbreceiver) and opens each file as the right artifact,
# and a web page in Charon.  This is the shared path for every picker: the
# ftree file tree, the context panel, an agent, or the `plumb` command.
# lib/sh/plumbrules starts it, falling back to the defaults alone if the
# user's rules do not parse.
# Run by sh, not by its name: a board's card is FAT, which keeps no
# execute bit, and a script run by its name there is "not executable".
#
# The plumber publishes /chan/plumb.* via file2chan, which needs /chan on
# the srv device (#s); emu leaves /chan as the snarf device (#^).  Bind a
# named srv instance first, exactly as acme/xenith do (bind -bc
# '#splumber' /chan).  This runs in the boot namespace, so lucifer,
# lucipres (the consumer) and ftree (a client) — all forked after this —
# inherit the same /chan and see the same ports.  Start the plumber before
# lucifer so the 'presentation' port exists when lucipres opens it.
# $noplumber=1 skips the plumber (regression-test hook, like $skiplogon):
# tests/host/presentation_fileopen_test.sh uses it to verify the UI still
# comes up — Tasks tab and all — when no plumber is present, since the plumb
# consumer must never gate lucipres's init (see lucipres plumbreceiver).
if {! ~ $noplumber 1} {
	bind -bc '#splumber' /chan
	# and the files the host hands InferNode (/dev/hostopen): one shared
	# to it from another app on a phone (kept in $home/Shared by the
	# app), opened with it, or dropped on its window
	sh /lib/sh/plumbrules start /lib/lucifer/plumbing
}{
	echo 'boot: noplumber=1 — plumber not started (pickers use the /mnt/ui fallback)'
}

# (No auto-spawn of /dis/wm/shell in Activity 0 — the Main agent
#  doesn't have shell authority, so the tab either sits empty or, on
#  mobile, slides a shell in front of a context that shouldn't have
#  it. Users that genuinely want a shell open a fresh task activity
#  for it.)
lucifer
if {~ $board 1} {echo $boardup}
