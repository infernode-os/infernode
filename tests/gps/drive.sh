#!/dis/sh.dis
#
# gpsfs driven through its files, for tests/host/gpsfs_test.sh (not a
# test: the runner runs every script in tests/inferno).  $1 is the
# test's directory, holding track.nmea; $2 the port of a fake NMEA feed,
# $3 of a fake gpsd; $4 and $5 are UDP ports a fake marine gateway (NMEA
# and AIS) and a fake ADS-B receiver (GDL 90) send to, and garmin.txt
# is Garmin Aviation output.  What each step gives is written beside it.  A
# write refused ends the shell it is in, so each that may be is made in
# a shell of its own.
#
load std

d=$1
g=/mnt/gps
gpsfs
ls $g > $d/ls
cat $g/status > $d/status.start

# a log read as a source, whole: the last fix, satellites, the command
echo source $d/track.nmea > $g/ctl
sleep 1
cat $g/ctl > $d/ctl.file
cat $g/fix > $d/fix.file
cat $g/position > $d/position.file
cat $g/satellites > $d/satellites.file
cat $g/status > $d/status.file

# replayed at the pace of its times; event and nmea follow it
cat $g/event > $d/events &
cat $g/nmea > $d/nmea &
sleep 1
echo replay $d/track.nmea > $g/ctl
sleep 1
wc -l < $d/events > $d/events.early
sleep 3
wc -l < $d/events > $d/events.late

# a network feed, and gpsd
sh -c 'echo source tcp!127.0.0.1!'^$2^' > '^$g^'/ctl' >[2] $d/err.tcp
sleep 1
cat $g/position > $d/position.tcp
sh -c 'echo source gpsd 127.0.0.1!'^$3^' > '^$g^'/ctl' >[2] $d/err.gpsd
sleep 1
cat $g/position > $d/position.gpsd
cat $g/status > $d/status.gpsd

# a marine gateway's datagrams: a fix, its variation, a heading, a ship
sh -c 'echo source udp!*!'^$4^' > '^$g^'/ctl' >[2] $d/err.udp
sleep 2
cat $g/fix > $d/fix.udp
cat $g/traffic > $d/traffic.udp
cat $g/ctl > $d/ctl.udp

# an ADS-B receiver's GDL 90: own-ship as NMEA, traffic
sh -c 'echo source gdl90 udp!*!'^$5^' > '^$g^'/ctl' >[2] $d/err.gdl90
sleep 2
cat $g/fix > $d/fix.gdl90
cat $g/traffic > $d/traffic.gdl90

# Garmin's Aviation output, read as a file
sh -c 'echo source garmin '^$d^'/garmin.txt > '^$g^'/ctl' >[2] $d/err.garmin
sleep 1
cat $g/fix > $d/fix.garmin

# what anyone can send to a port that is listened to: sentences written
# to end or stop the parser, between two good ones ($6: their port)
sh -c 'echo source udp!*!'^$6^' > '^$g^'/ctl' >[2] $d/err.hostile
sleep 3
cat $g/status > $d/status.hostile
cat $g/fix > $d/fix.hostile
cat $g/traffic > $d/traffic.hostile

# refusals
sh -c 'echo source gdl90 tcp!*!4000 > '^$g^'/ctl' >[2] $d/err.tcplisten
sh -c 'echo source udp!*!4000 9600 > '^$g^'/ctl' >[2] $d/err.netbaud
sh -c 'echo source '^$d^'/track.nmea 4800 > '^$g^'/ctl' >[2] $d/err.baud
sh -c 'echo source /nonexistent > '^$g^'/ctl' >[2] $d/err.missing
sh -c 'echo bogus > '^$g^'/ctl' >[2] $d/err.bogus
sh -c 'echo source x 4k8 > '^$g^'/ctl' >[2] $d/err.badbaud
sh -c 'echo ''$GPRMC,1,A*00'' > '^$g^'/feed' >[2] $d/err.feed

echo stop > $g/ctl
cat $g/ctl > $d/ctl.stop
cat $g/status > $d/status.stop

# fed: a fix lost and found again, as event tells it
cat $g/event > $d/events.feed &
sleep 1
cat $d/feed.nmea > $g/feed
sleep 1
sh -c 'cat '^$g^'/position' > $d/position.lost >[2] $d/err.lost

# the agent's gps tool, in a name space without the mount (waited
# for, up to 20s, as tools9p's start is not quick): tools9p
# mounts the posted #sgps/fs for it
@{pctl forkns; unmount /mnt/gps; path=(/dis/veltro /dis/cmd /dis .); tools9p -m /tool gps &; for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 { ftest -e /tool/gps/ctl || sleep 1 }; echo position > /tool/gps/ctl; cat /tool/gps/ctl > $d/tool.position}

# more opens of event than could be wanted: each has a queue of its own
for i in 0 1 2 3 4 5 6 7 { for j in 0 1 2 3 4 5 6 7 8 { cat $g/event > /dev/null >[2] $d/err.open.$i$j & } }
sleep 2
cat $d/err.open.* > $d/err.opens
cat $g/status > $d/status.opens

gpsfs >[2] $d/again
# a file read in two pieces, the fix changed between them, is one fix
gpsfs -S -m $d/gps3
echo '$GPGGA,090000,3352.0000,S,15112.0000,E,1,08,1.0,10.0,M,,M,,' > $d/gps3/feed
{read 10 > $d/twice; echo '$GPGGA,090001,3353.0000,S,15113.0000,E,1,08,1.0,10.0,M,,M,,' > $d/gps3/feed
 echo '$GPGGA,090002,3353.0000,S,15113.0000,E,1,08,1.0,10.0,M,,M,,' > $d/gps3/feed
 cat >> $d/twice} < $d/gps3/position
cat $d/gps3/position > $d/twice.after

# a source open only while it is wanted, in a gpsfs of its own: what
# reads event and nmea above would hold it open
h=$d/gps2
gpsfs -S -m $h demand 2 source tcp!127.0.0.1!$2
cat $h/ctl > $d/demand.ctl
cat $h/status > $d/demand.before
cat $h/position > $d/demand.position
cat $h/status > $d/demand.open
sleep 4
cat $h/status > $d/demand.rest
cat $h/fix > $d/demand.again
# held by a reader of event past its seconds, and let go
{cat $h/event > $d/demand.events} & epid=$apid
sleep 4
cat $h/status > $d/demand.held
kill $epid
sleep 4
cat $h/status > $d/demand.letgo
# one that cannot be opened: said by the read, and tried again by the next
echo demand 2 source $d/none > $h/ctl
sh -c 'cat '^$h^'/position' >[2] $d/err.demand1
sh -c 'cat '^$h^'/position' >[2] $d/err.demand2
sh -c 'echo demand 0 source x > '^$h^'/ctl' >[2] $d/err.demand0
cat $h/status > $d/demand.fail

echo R done
echo halt > '#c/sysctl'
