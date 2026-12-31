#!/bin/sh
# prof.sh URL [module:source ...]: where the time of a page goes, by
# module, function and line (prof(3)'s sampler; compiled code too).
#	prof.sh file:///tmp/page.html Style:web/style Js:js/js
# B: seconds before the sampling begins (3); D: how long it is (6).
# The modules' .sbl files are the ones mk leaves beside their sources.
R=$(cd "$(dirname "$0")/../../.." && pwd); cd "$R"
url=${1:?usage: prof.sh URL [module:source ...]}; shift
o=$(mktemp); trap 'rm -f $o' EXIT
mkdir -p tmp; Linux/amd64/bin/limbo -I module -o tmp/histo.dis tests/charon/prof/histo.b || exit 1
SDL_VIDEODRIVER=dummy timeout $((${B:-3}+${D:-6}+60)) emu/Linux/o.emu -c${C:-1} -pheap=1024m -pmain=1024m -pimage=512m -g800x600 -r"$R" /dis/sh.dis -c "bind '#K' /prof; ndb/cs; webfs /mnt/web; echo module > /prof/ctl; echo interval 1 > /prof/ctl; {sleep ${B:-3}; echo start > /prof/ctl; sleep ${D:-6}; echo stop > /prof/ctl; /tmp/histo.dis; echo halt > '#c/sysctl'}& /dis/tests/js/jspage.dis -w $(((${B:-3}+${D:-6}+30)*1000)) $url" >$o 2>&1
awk '/^==/ {m = $2; next} /^[0-9]+ [0-9]+$/ {n[m] += $2; t += $2} END {for(m in n) printf "%6d %5.1f%% %s\n", n[m], 100*n[m]/t, m}' $o | sort -rn | head -12
for m; do python3 tests/charon/prof/show.py "$R" $o ${m%%:*} appl/lib/${m#*:}; done
