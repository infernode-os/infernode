#!/dis/sh.dis
#
# Tools the name space offers tools9p, for
# tests/host/tools9p_found_test.sh (not a test: the runner runs every
# script in tests/inferno).  Copies of /dis/tests/foundtool.dis are
# bound into /dis/veltro/tools under names of their own, each with an
# authority manifest of its own or none, and each step's result is
# written under /tmp for the host test to check.
#
load std

path=(/dis/veltro /dis/cmd /dis .)
f=/tmp/ft
mkdir -p $f/dis $f/auth $f/docs $f/lib/ftdata $f/lib/ftsecret $f/late
echo granted > $f/lib/ftdata/x
echo secret > $f/lib/ftsecret/x
bind -a $f/lib /lib

fn tool {
	cp /dis/tests/foundtool.dis $f/dis/$1.dis
}
fn manifest {
	echo 'tool='^$1 > $f/auth/$2
	echo '	description=''a test tool''' >> $f/auth/$2
	echo '	authorities='''^$3^'''' >> $f/auth/$2
	if {! ~ $#* 3} {
		echo '	paths='''^$4^'''' >> $f/auth/$2
	}
}

# offered: a manifest naming it, its paths= granted to its calls
tool probe
manifest probe probe reads_fs /lib/ftdata
echo 'probe - a tool bound in' > $f/docs/probe.txt
# offered, not named at start: taken from the directory
tool scanned
manifest scanned scanned reads_fs
# the model service, for a tool that says it sends_llm
tool asker
manifest asker asker 'reads_fs sends_llm' /mnt/llm
# not offered: no manifest; one naming another tool; a path no agent is
# granted; the model service without sends_llm
tool nomanifest
tool wrongname
manifest other wrongname reads_fs
tool badpath
manifest badpath badpath reads_fs /mnt/factotum
tool llmquiet
manifest llmquiet llmquiet reads_fs /mnt/llm

bind -a $f/dis /dis/veltro/tools
bind -a $f/auth /lib/veltro/nsaudit/authorities
bind -a $f/docs /lib/veltro/tools

mkdir -p /tmp/llm /tmp/mntx/llm
bind -b /tmp/mntx /mnt
/dis/tests/spawnfake.dis llm /tmp/llm /tmp/llm.log &
sleep 1
bind /tmp/llm /mnt/llm
tools9p read probe nomanifest wrongname badpath llmquiet asker >[2] /tmp/r.err &
sleep 3

cat /tool/tools > /tmp/r.tools
cat /tool/probe/doc > /tmp/r.doc
echo hello > /tool/probe/ctl
cat /tool/probe/ctl > /tmp/r.probe
echo hi > /tool/asker/ctl
cat /tool/asker/ctl > /tmp/r.asker

# one the directory held at start, added by name
echo add scanned > /mnt/toolctl/ctl
# one bound in after the server started
tool late
manifest late late reads_fs
echo add late > /mnt/toolctl/ctl
# what is withheld or has no manifest is not added
sh -c 'echo add http > /mnt/toolctl/ctl' >[2] /tmp/r.err.http
sh -c 'echo add nomanifest > /mnt/toolctl/ctl' >[2] /tmp/r.err.nomanifest
cat /tool/tools > /tmp/r.tools2
echo there > /tool/late/ctl
cat /tool/late/ctl > /tmp/r.late

echo R done
echo halt > '#c/sysctl'
