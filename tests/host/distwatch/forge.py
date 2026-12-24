#!/usr/bin/env python3
# forge.py log message [source] > forged
#
# A signed log with records nobody signed after it, as anyone who has the
# log can make: the chain is a hash and no secret.  The first is  dist
# message ; the last is not a checkpoint, but is one to a reader that takes
# a tab for a blank as well.
import hashlib, sys, time

lines = open(sys.argv[1]).read().splitlines()
last = lines[-1].split(' ')
seq, prev = int(last[0]), bytes.fromhex(last[4])
event, _, msg = sys.argv[2].partition(' ')

def add(source, event, msg):
    global seq, prev
    seq += 1
    t = int(time.time())
    prev = hashlib.sha384(prev + f'{seq} {t} {source} {event} {msg}'.encode()).digest()
    lines.append(f'{seq} {t} {source} {event} {prev.hex()} {msg}')

add('dist', event, msg)
add(sys.argv[3] if len(sys.argv) > 3 else 'x\tcheckpoint', 'e', f'head={prev.hex()} seq={seq} sig=00')
print('\n'.join(lines))
