#!/dis/sh.dis
#
# Charon network-isolated, in a window under wm/wm, for
# tests/host/charon_isolated_gui_test.sh: the page $dir/pages/iso.html
# in a wm/charon whose name space has no network, no host clipboard
# and no devices; a click on its link to the outside; then the same
# page (ctl.html) in a wm/charon with the network, for comparison.
# Each step is printed "R step windows..." (a read of /chan/wmwindows)
# and the screen saved with scap as $dir/isolated-<step>.img.  Not a
# test: the runner runs every script in tests/inferno, not here.
#
load std file2chan
fn show { echo R $1 `{cat /chan/wmwindows}; scap $dir/isolated-^$1^.img }

# a file of this machine whose reads are seen
mkdir -p $dir/probe
bind '#s' $dir/probe
for r in ctl iso {
	file2chan $dir/probe/$r^-local.gif {rreadone GIF89a; echo $r >> $dir/probe.log} {}
}
ndb/cs
webfs
sleep 1
show start

@{
	pctl forkns
	unmount /net
	unmount /mnt/web
	unmount '#^' /chan
	unmount '#^' /dev
	bind -b '#i' /dev
	pctl nodevs
	ns > $dir/iso.ns
	{ls /chan} > $dir/isochan.txt >[2=1]
	wm/charon -g 900x640 file://$dir/pages/iso.html >[2] $dir/isocharon.err &
	echo $apid > $dir/iso.pid
}
gpid=`{cat $dir/iso.pid}
sleep 12
show iso
(id x0 y0 x1 y1 rest) = `{cat /chan/wmwindows}
# the link fills the page's width, 160 pixels from its top
x = `{echo $x0 + 400 | calc}
y = `{echo $y0 + 230 | calc}
echo R click $x $y
echo m $x $y > /dev/pointer
sleep 1
echo m $x $y 1 > /dev/pointer
echo m $x $y 0 > /dev/pointer
sleep 8
show isoclick
echo killgrp > /prog/$gpid/ctl >[2] /dev/null
sleep 2

@{
	pctl forkns
	wm/charon -g 900x640 file://$dir/pages/ctl.html >[2] $dir/ctlcharon.err &
	echo $apid > $dir/ctl.pid
}
cpid=`{cat $dir/ctl.pid}
sleep 12
show ctl
echo killgrp > /prog/$cpid/ctl >[2] /dev/null
echo R done
echo halt > '#c/sysctl'
