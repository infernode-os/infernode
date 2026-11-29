# plumb.sh -- a plumber of its own with one rule (dst xbench to the port
# xbench), and a message there and back.  The plumber prints two lines for
# every message (plumber(8), -v or not): its output goes to /dev/null so
# that what is timed is the routing.
load std
bind -b '#s' /chan
echo 'dst is xbench
plumb to xbench' > /tmp/xb/rules
plumber /tmp/xb/rules > /dev/null &
sleep 2
/tmp/xb/crossbench.dis plumb xbench
echo plumbdone
