#!/usr/bin/env python3
# A synthetic sshd log, for tests/host/nn_log_test.sh: sessions of
# several kinds interleaved, a line each event, as syslog writes them.
# With "odd", a session in five has something unusual in it, and its
# process id and kind go to the labels file.
#	gen_log.py sessions seed log [labels]
import random, sys

USERS = ["alice", "bob", "carol", "dave", "erin"]

def ordinary(r, user):
    ev = ["Connection from 10.0.%d.%d port %d on 10.0.0.1 port 22" % (r.randint(0, 9), r.randint(2, 250), r.randint(30000, 60000))]
    if r.random() < .85:
        ev.append("Accepted publickey for %s from 10.0.0.%d port %d ssh2: ED25519 SHA256:%032x" % (user, r.randint(2, 250), r.randint(30000, 60000), r.getrandbits(128)))
    else:
        if r.random() < .3:
            ev.append("Failed password for %s from 10.0.0.%d port %d ssh2" % (user, r.randint(2, 250), r.randint(30000, 60000)))
        ev.append("Accepted password for %s from 10.0.0.%d port %d ssh2" % (user, r.randint(2, 250), r.randint(30000, 60000)))
    ev.append("pam_unix(sshd:session): session opened for user %s(uid=%d) by (uid=0)" % (user, 1000 + USERS.index(user)))
    kind = r.random()
    if kind < .5:
        ev.append("Starting session: shell on pts/%d for %s from 10.0.0.%d port %d id 0" % (r.randint(0, 9), user, r.randint(2, 250), r.randint(30000, 60000)))
    elif kind < .8:
        ev.append("Starting session: subsystem 'sftp' for %s from 10.0.0.%d port %d id 0" % (user, r.randint(2, 250), r.randint(30000, 60000)))
        for _ in range(r.randint(1, 4)):
            ev.append("subsystem request for sftp by user %s" % user)
    else:
        ev.append("Starting session: command for %s from 10.0.0.%d port %d id 0" % (user, r.randint(2, 250), r.randint(30000, 60000)))
    ev.append("Received disconnect from 10.0.0.%d port %d:11: disconnected by user" % (r.randint(2, 250), r.randint(30000, 60000)))
    ev.append("pam_unix(sshd:session): session closed for user %s" % user)
    return ev

def odd(r, user, kind):
    ev = ordinary(r, user)
    if kind == "bruteforce":	# many failures, then in
        fails = ["Failed password for %s from 10.9.9.%d port %d ssh2" % (user, r.randint(2, 250), r.randint(30000, 60000)) for _ in range(r.randint(5, 9))]
        ev = ev[:1] + fails + ["Accepted password for %s from 10.9.9.9 port 4000 ssh2" % user] + ev[2:]
    elif kind == "root":	# a root login, which this machine never has
        ev = [e.replace(user, "root").replace("uid=%d" % (1000 + USERS.index(user)), "uid=0") for e in ev]
    elif kind == "forward":	# port forwards asked for in a session
        at = r.randint(4, len(ev) - 2)
        ev = ev[:at] + ["channel %d: open failed: administratively prohibited: open failed" % r.randint(1, 9) for _ in range(3)] + ev[at:]
    elif kind == "order":	# ordinary lines in an order they never come in
        ev = ev[:1] + [ev[-1]] + ev[1:-1]
    elif kind == "nologin":	# a session with no authentication before it
        ev = ev[:1] + ev[2:]
    return ev

KINDS = ["bruteforce", "root", "forward", "order", "nologin"]

def main():
    n, seed, out = int(sys.argv[1]), int(sys.argv[2]), sys.argv[3]
    lab = open(sys.argv[4], "w") if len(sys.argv) > 4 else None
    r = random.Random(seed)
    sessions = []
    t = 0
    for i in range(n):
        pid = 2000 + i
        user = r.choice(USERS)
        if lab and i % 5 == 4:
            kind = KINDS[(i // 5) % len(KINDS)]
            ev = odd(r, user, kind)
            lab.write("sshd[%d]: %s\n" % (pid, kind))
        else:
            ev = ordinary(r, user)
        t += r.randint(1, 30)
        at = t
        for e in ev:
            sessions.append((at, pid, e))
            at += r.randint(0, 20)
    sessions.sort(key=lambda x: x[0])	# stable: a session's lines stay in order
    with open(out, "w") as f:
        for at, pid, e in sessions:
            f.write("Dec %2d %02d:%02d:%02d host sshd[%d]: %s\n" % (1 + at // 86400 % 28, at // 3600 % 24, at // 60 % 60, at % 60, pid, e))

main()
