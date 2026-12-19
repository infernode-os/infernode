# boot.sh — InferNode's boot: the entry every build's launcher names
# (sh -l /lib/lucifer/boot.sh; a phone's boot-mobile.sh and a board's
# boot-baremetal.sh run it too).  The session -- the login screen, the
# services every interface uses, the interface chosen -- is
# lib/sh/session, run here in this shell so that what it starts is this
# session's and the variables set before it ($skiplogon, $interface,
# $osk, $noplumber) reach it.
run /lib/sh/session
