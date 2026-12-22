#!/usr/bin/env python3
# What a recorded connection carried, for crypto_wire_test.sh:
#
#   wire.py keyring C2S S2C     Keyring's messages each way: their sizes,
#                               then where the framing ends (records)
#   wire.py tls C2S S2C         the ClientHello's versions, suites, groups,
#                               shares and signature schemes, and the
#                               ServerHello's version, suite and group
#   wire.py has FILE TEXT       whether TEXT is in FILE (exit 0 if so)
import sys

def frames(b):
	out, i = [], 0
	while i + 5 <= len(b):
		h = b[i:i+5]
		if h[4:5] != b"\n":
			break
		if h[:4].isdigit():
			ln = int(h[:4])
		elif h[:1] == b"!" and h[1:4].isdigit():
			ln = int(h[1:4])
			out.append(("err", b[i+5:i+5+ln].decode(errors="replace")))
			i += 5 + ln
			continue
		else:
			break
		out.append(("msg", ln))
		i += 5 + ln
	return out, len(b) - i

def u16(b, i):
	return b[i] << 8 | b[i+1]

def hs(b):
	"""the first handshake message of the records in b"""
	data, i = b"", 0
	while i + 5 <= len(b) and b[i] == 22:
		ln = u16(b, i+3)
		data += b[i+5:i+5+ln]
		i += 5 + ln
		if len(data) >= 4 and len(data) >= 4 + (data[1] << 16 | data[2] << 8 | data[3]):
			break
	return data

def exts(b, i):
	out = {}
	end = i + 2 + u16(b, i)
	i += 2
	while i + 4 <= end:
		t, ln = u16(b, i), u16(b, i+2)
		out[t] = b[i+4:i+4+ln]
		i += 4 + ln
	return out

def ch(b):
	m = hs(b)
	if len(m) < 4 or m[0] != 1:
		return None
	i = 4 + 2 + 32
	i += 1 + m[i]
	ns = u16(m, i)
	suites = [u16(m, i+2+2*k) for k in range(ns // 2)]
	i += 2 + ns
	i += 1 + m[i]
	e = exts(m, i)
	r = {"suites": suites}
	if 43 in e:
		v = e[43]; r["versions"] = [u16(v, 1+2*k) for k in range(v[0] // 2)]
	if 10 in e:
		v = e[10]; r["groups"] = [u16(v, 2+2*k) for k in range(u16(v, 0) // 2)]
	if 13 in e:
		v = e[13]; r["sigs"] = [u16(v, 2+2*k) for k in range(u16(v, 0) // 2)]
	if 51 in e:
		v, j, sh = e[51], 2, []
		while j + 4 <= len(v):
			sh.append((u16(v, j), u16(v, j+2))); j += 4 + u16(v, j+2)
		r["shares"] = sh
	return r

def sh(b):
	m = hs(b)
	if len(m) < 4 or m[0] != 2:
		return None
	i = 4 + 2 + 32
	i += 1 + m[i]
	r = {"suite": u16(m, i)}
	i += 3
	e = exts(m, i)
	if 43 in e:
		r["version"] = u16(e[43], 0)
	if 51 in e:
		r["group"] = u16(e[51], 0)
	return r

def hx(l):
	return " ".join("%04x" % x for x in l)

if sys.argv[1] == "keyring":
	for name, f in (("c2s", sys.argv[2]), ("s2c", sys.argv[3])):
		fr, rest = frames(open(f, "rb").read())
		print(name, " ".join(str(x[1]) if x[0] == "msg" else "ERR[" + x[1] + "]" for x in fr), "then", rest, "bytes")
elif sys.argv[1] == "tls":
	c = ch(open(sys.argv[2], "rb").read())
	s = sh(open(sys.argv[3], "rb").read())
	if c:
		print("client versions", hx(c.get("versions", [])))
		print("client suites", hx(c["suites"]))
		print("client groups", hx(c.get("groups", [])))
		print("client shares", " ".join("%04x:%d" % x for x in c.get("shares", [])))
		print("client sigs", hx(c.get("sigs", [])))
	if s:
		print("server version %04x suite %04x group %04x" % (s.get("version", 0), s["suite"], s.get("group", 0)))
elif sys.argv[1] == "has":
	sys.exit(0 if sys.argv[3].encode() in open(sys.argv[2], "rb").read() else 1)
