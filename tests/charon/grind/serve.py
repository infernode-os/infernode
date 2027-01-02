#!/usr/bin/env python3
"""serve.py: web-platform-tests' own server over tmp/wptsrc, as wptjs.py starts it, until killed; its port is left in tmp/grind/port (page.sh reads it)."""
import os, sys, time
R = os.path.dirname(os.path.abspath(__file__)) + '/../../..'; sys.path.insert(0, R + '/tools/ref')
import wptrun
wptrun.WPTROOT = os.path.abspath(R + '/tmp/wptsrc')
os.makedirs(R + '/tmp/grind', exist_ok=True)
open(R + '/tmp/grind/port', 'w').write(str(wptrun.serve(wptrun.WPTROOT)))
while True: time.sleep(3600)
