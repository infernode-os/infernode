#!/usr/bin/env python3
# stream.py ROOT MODE DIR PORT: tests/host/relink_test.sh's video stream.
# A 9P client of its own reads frames from vid9p, 30 a second, each one
# compared; the vulnerable styx is attacked, replaced while the stream
# runs (relink(1)), and attacked again.
#
# stream.py ROOT MODE DIR PORT LOG: the same of a machine that runs, LOG what
# it prints (tests/host/distwatch_test.sh): DIR/ready is made when it is to have
# a release, and the module is to be replaced with nobody telling it.
#
# stream.py ROOT MODE DIR HOST:PORT LOG WxH@FPS GAP: another machine, a board,
# LOG its console, no frame to wait GAP seconds; the clip it is to serve
# there is made by stream.py clip FILE WxH@FPS.
import glob, socket,struct,sys,time,subprocess,threading,os,random
def video(size):
    global W,H,FPS,N,FSZ,frames
    W,H,FPS=[int(x) for x in size.replace('@','x').split('x')]
    N,FSZ=90,W*H*3//2
    random.seed(1); frames=[random.randbytes(FSZ) for _ in range(N)]
def clip(name):
    with open(name,'wb') as f:
        f.write(b'YUV4MPEG2 W%d H%d F%d:1 Ip A1:1 C420jpeg\n'%(W,H,FPS))
        for x in frames: f.write(b'FRAME\n'+x)
if sys.argv[1]=='clip':
    video(sys.argv[3]); clip(sys.argv[2]); sys.exit(0)
R=sys.argv[1]; c=sys.argv[2]; T=sys.argv[3]	# root, -c mode, the test's directory in the root
host,port=(['127.0.0.1']+sys.argv[4].split(':'))[-2:]; port=int(port)
live=sys.argv[5] if len(sys.argv)>5 else None
board=len(sys.argv)>6
video(sys.argv[6] if board else '320x240@30'); GAP=float(sys.argv[7]) if board else 0.5
board or clip(R+T+'/clip.y4m')
D=T+'/cur'; os.makedirs(R+D,exist_ok=True); live or os.system('cp %s%s/old/styx.dis %s%s/styx.dis; rm -f %s%s/go'%(R,T,R,D,R,D))
sh=f'''load std
bind {D}/styx.dis /dis/lib/styx.dis
ndb/cs
listen -A tcp!127.0.0.1!{port} {{vid9p -w 5 -r {T}/clip.y4m}}
{{
	while {{! ftest -e {D}/go}} {{sleep 1}}
	cp {T}/new/styx.dis {D}/styx.dis
	echo /dis/lib/styx.dis {T}/old/styx.dis
	sleep 60
}} | relink
'''
live or open(R+T+'/s.sh','w').write(sh)

log=open(live,'r') if live else open(R+T+'/emu.log','w')
p=None if live else subprocess.Popen([os.environ.get('EMU') or glob.glob(R+'/emu/*/o.emu')[0],'-c'+c,'-r'+R,'/dis/sh.dis',T+'/s.sh'],stdout=log,stderr=log,stdin=subprocess.DEVNULL)
msg=lambda t,tag,b: struct.pack('<IBH',7+len(b),t,tag)+b
s=lambda x: struct.pack('<H',len(x))+x.encode()
def rd(so):
    h=b''
    while len(h)<4:
        x=so.recv(4-len(h))
        if not x: raise EOFError
        h+=x
    n=struct.unpack('<I',h)[0]-4; b=b''
    while len(b)<n:
        x=so.recv(n-len(b))
        if not x: raise EOFError
        b+=x
    return b
def conn(path):
    for i in range(100):
        try: so=socket.create_connection((host,port)); break
        except OSError: time.sleep(.1)
    so.settimeout(60 if board else 10)
    for m in (msg(100,0xffff,struct.pack('<I',65536)+s('9P2000')),msg(104,1,struct.pack('<II',0,0xffffffff)+s('none')+s('')),
      msg(110,2,struct.pack('<IIH',0,1,len(path))+b''.join(s(q) for q in path)),msg(112,3,struct.pack('<IB',1,0))):
        so.sendall(m); r=rd(so)
        assert r[0]!=107,r
    return so
def attack(so):
    so.sendall(struct.pack('<IBH',7+16,118,9)+struct.pack('<IQI',1,0,0xffffffff))
    try: return 'answered '+str(rd(so)[:40])
    except Exception as e: return 'connection ended '+type(e).__name__
def said(what): return [l for l in open(log.name,errors='replace').read().split('\n') if what in l]
time.sleep(0 if live else 1)
broken=len(said('Broken'))
st=conn(['0','frame']); victim=conn(['0','fmt']); held=conn(['0','fmt'])
stats=dict(frames=0,bad=0,err='',gap=0,first=None,last=None); stop=False
def stream():
    off=0; last=time.time()
    try:
        while not stop:
            f=b''
            while len(f)<FSZ:
                st.sendall(msg(116,5,struct.pack('<IQI',1,off+len(f),min(60000,FSZ-len(f))))); r=rd(st)
                if r[0]==107: stats['err']=r[5:]; return
                x=r[7:]
                if not x: stats['err']='eof'; return
                f+=x
            n=off//FSZ
            if f!=frames[n%N]: stats['bad']+=1
            now=time.time(); stats['gap']=max(stats['gap'],now-last); last=now
            stats['frames']+=1; off+=FSZ
    except Exception as e: stats['err']=repr(e)
ok=True
def ck(c,m):
    global ok
    print(('PASS: ' if c else 'FAIL: ')+'-c%s: '%c0+m)
    ok=ok and c
c0=c
t=threading.Thread(target=stream); t.start(); time.sleep(2.5)
n0=stats['frames']; ck(n0>FPS and stats['bad']==0, 'the stream runs, every frame right (%d)'%n0)
a1=attack(victim); time.sleep(.5); live or log.flush()
b0=len(said('Broken'))
ck(b0==broken+1, 'the attack on the old module ends the server of its connection (%s)'%a1)
before=len(said('styx.dis: replaced'))
if live:
    open(R+T+'/ready','w')
    for i in range(36000 if board else 1500):
        if os.path.exists(R+T+'/patched'): break
        time.sleep(.1)
else:
    open(R+D+'/go','w'); time.sleep(4)
live or log.flush()
new=said('styx.dis: replaced')[before:]
ck(len(new)==1 and 'left in the old 0;' in new[0] and (board or 'replaced 1,' in new[0] and 'of another version 0' in new[0]), 'the module replaced under the servers: %s'%new)
a2=attack(held); time.sleep(.5); live or log.flush()
ck(len(said('Broken'))==b0, 'the same attack on a server that was waiting since before: nothing broken (%s)'%a2)
n1=stats['frames']; time.sleep(2); stop=True; t.join()
ck(stats['frames']>n1 and stats['bad']==0 and stats['err']=='', 'the stream went on through it, every frame right: %d frames, longest wait %.0f ms %s'%(stats['frames'],stats['gap']*1000,stats['err']))
ck(stats['gap']<GAP, 'no frame waited %g s'%GAP)
if p: p.kill()
if not ok and not live: print(open(log.name).read())
sys.exit(0 if ok else 1)
