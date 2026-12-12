# freeport [N]: the first of N consecutive TCP ports (1 if none given)
# that nothing has bound, for a test's own servers.
#
# Chosen below the system's ephemeral range (32768 up on Linux, 49152 up
# on macOS), at random.  A port in that range can be taken at any moment
# by any connection the host makes, so one that was free when a test
# chose it was not free when its server announced: the server could not
# listen there and the test failed on something else (registry_test and
# httpd_auth_test in CI, "Address already in use").  Below it only a
# program that binds the port itself can take it, and each port is
# bound here, all N at once, before it is given.  Asking the system for
# port 0 is no answer: that is a port of the ephemeral range.
freeport() {
    if ! command -v python3 >/dev/null 2>&1; then
        echo $((20000 + $$ % 12000))
        return
    fi
    python3 - "${1:-1}" <<'PY'
import random, socket, sys
n = int(sys.argv[1])
lo, hi = 20000, 32767
try:
    with open("/proc/sys/net/ipv4/ip_local_port_range") as f:
        hi = min(hi, int(f.read().split()[0]) - 1)
except OSError:
    pass
for _ in range(500):
    p = random.randrange(lo, hi - n + 2)
    held = []
    try:
        for q in range(p, p + n):
            s = socket.socket()
            held.append(s)
            s.bind(("0.0.0.0", q))
    except OSError:
        continue
    finally:
        for s in held:
            s.close()
    print(p)
    sys.exit(0)
sys.exit("freeport: no %d free ports in %d-%d" % (n, lo, hi))
PY
}

# hostserve FN READY FAILED LOG [PORT]: a server the host runs, on a port
# that is its own.  freeport's port was free when it was chosen, and
# anything can bind it before the server does; the server's own bind is
# the only check nothing can overtake.  FN is run in the background with
# the port as its argument and its output in LOG, until LOG has a line
# matching READY (the server has bound the port: openssl s_server's
# ACCEPT).  A line matching FAILED (its bind refused), or FN ending
# first, and it is killed and run again on another port, up to 20
# times.  Sets SERVE_PORT, and SERVE_PID for the test to kill.  (A
# server in an emulator: tests/inferno/serveon.rc.)
hostserve() {
    _hs_fn=$1 _hs_ready=$2 _hs_failed=$3 _hs_log=$4
    _hs_port=${5:-$(freeport)}
    _hs_try=0
    while [ $_hs_try -lt 20 ]; do
        _hs_try=$((_hs_try + 1))
        : > "$_hs_log"
        "$_hs_fn" "$_hs_port" > "$_hs_log" 2>&1 &
        SERVE_PID=$!
        _hs_n=0
        while [ $_hs_n -lt 300 ]; do
            if grep -Eq -- "$_hs_ready" "$_hs_log"; then
                SERVE_PORT=$_hs_port
                return 0
            fi
            grep -Eq -- "$_hs_failed" "$_hs_log" && break
            kill -0 $SERVE_PID 2>/dev/null || break
            sleep 0.1
            _hs_n=$((_hs_n + 1))
        done
        kill $SERVE_PID 2>/dev/null
        _hs_port=$(freeport)
    done
    echo "hostserve: no port of 20 could be bound for $_hs_fn" >&2
    return 1
}
