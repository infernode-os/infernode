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
