import sys,re,collections,os
root,out,mod,src=sys.argv[1:5]
t=open(root+'/'+src+'.sbl',encoding='latin-1').read().split('\n')
nf=int(t[2]); files=t[3:3+nf]; i=3+nf; n=int(t[i]); i+=1
d=os.path.dirname(root+'/'+src)
fns={}; L={}
def load(f):
    if f in L: return
    q=d+'/'+f if os.path.exists(d+'/'+f) else root+'/module/'+f
    L[f]=ls=open(q,encoding='latin-1').read().split('\n') if os.path.exists(q) else []
    cur='?'; m1={}
    for k,l in enumerate(ls,1):
        m=re.match(r'([A-Za-z_][\w.]*)\(.*\).*[^;]$',l)
        if m: cur=m.group(1)
        m1[k]=cur
    fns[f]=m1
pcs=[]; line=0; fl=0
for k in range(n):
    m=re.match(r'(?:(\d+):)?(?:(\d+)\.)?(\d+),(?:(?:(\d+):)?(\d+)\.)?(\d+) (-?\d+)$',t[i+k])
    if m:
        if m.group(1): fl=int(m.group(1))
        if m.group(2): line=int(m.group(2))
        pcs.append((files[fl],line))
        if m.group(4): fl=int(m.group(4))
        if m.group(5): line=int(m.group(5))
    else: print('?',t[i+k]); pcs.append(('?',0))
h=collections.Counter(); hl=collections.Counter(); on=False; tot=0
for l in open(out,encoding='latin-1'):
    if l.startswith('=='): on=l.split()[1]==mod; continue
    m=re.match(r'(\d+) (\d+)$',l)
    if m and on:
        p,c=int(m.group(1)),int(m.group(2)); tot+=c
        q=pcs[p] if p<len(pcs) else ('?',0)
        load(q[0]); h[q[0]+' '+fns[q[0]].get(q[1],'?')]+=c; hl[q]+=c
print(mod,tot)
for a,c in h.most_common(28): print('%6d %5.1f%% %s'%(c,100*c/tot,a))
print('--')
for (f,a),c in hl.most_common(30): print('%6d %s:%d: %s'%(c,f,a,(L[f][a-1] if a<=len(L[f]) else '').strip()[:110]))
