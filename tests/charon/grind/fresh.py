# the gap page by page from a partial run's messages (tmp/wjs/messages.txt or the file named):
# fresh.py N [messages]; pages with an iframe left out
import collections,json,sys
C=json.load(open(json.load(open('tmp/grind/runs.json'))[0]['file']))
n=collections.Counter()
for l in open(sys.argv[2] if len(sys.argv)>2 else 'tmp/wjs/messages.txt',encoding='utf-8',errors='replace'):
    a=l.split('\t')
    if len(a)>1: n[a[0]]+=1
o=[]
for k,v in n.items():
    c=(C.get('/'+k) or {}).get('c')
    if not c or len(c)<2: continue
    g=v-(c[1]-c[0])
    if g<=0: continue
    try: t=open('tmp/wptsrc/'+k.split('?')[0],errors='replace').read()
    except OSError: continue
    if 'iframe' not in t: o.append((g,v,k))
o.sort(reverse=True)
print(sum(x[0] for x in o),'checks on',len(o),'pages')
for x in o[:int(sys.argv[1])]: print(*x)
