#!/dis/sh.dis
#
# What wm/settings writes for tests/host/settings_save_test.sh, the case
# in $1; not a test (the runner runs every script in tests/inferno).
#	llm	the LLM panel's Apply, /lib/ndb a memfs
#	llmro	the same, /lib/ndb mounted read-only
#	email	Register Email Now, its file a setting a line; what
#		msg9p's ctl is given printed after R
# The screen in /tmp/s.img.
#
load std
sleep 1
fn ptr { echo m $1 $2 $3 > /dev/pointer }
fn click { ptr $1 $2 0; ptr $1 $2 1; ptr $1 $2 0; sleep 1 }

case=$1
if {~ $case llm} {memfs /lib/ndb}
if {~ $case llmro} {
	{pctl forkns; memfs /lib/ndb; post -r settingssave /lib/ndb} &
	sleep 2
	mount -A '#ssettingssave/fs' /lib/ndb
}
if {~ $case email} {
	mkdir -p /mnt/msg
	memfs /mnt/msg
	> /mnt/msg/ctl
	> /mnt/msg/status
	memfs /lib/veltro
	mkdir /lib/veltro/sources
	{echo 'server=imap.example.com'; echo 'smtpserver=smtp.example.com'} > /lib/veltro/sources/email.conf
}
if {~ $case email} {wm/settings -c messaging &} {wm/settings -c llm &}
sleep 5
if {~ $case email} {
	click 250 67
	echo R `{sed 1q /mnt/msg/ctl}
} {
	click 205 317
	echo R `{ls /lib/ndb}
}
scap /tmp/s.img
echo halt > '#c/sysctl'
