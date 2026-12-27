# the gap page by page: where our page ran to its end, never more than what it has that does not pass
import json,gzip,glob,collections,sys,urllib.parse
C=json.load(open(json.load(open('tmp/grind/runs.json'))[0]['file']))
n=collections.Counter(); tot=collections.Counter(); H={}
for f in glob.glob('tools/ref/baseline/wptjs/*.gz'):
    for l in gzip.open(f,'rt',encoding='utf-8',newline='\n'):
        a,_,b=l.rstrip('\n').partition(' ')
        if a=='H': a,_,b=b.partition(' '); H[b.split('\t')[0]]=a; continue
        k=b.split('\t')[0]; tot[k]+=1; n[k]+=a=='PASS'
o=[]; raw=0; newer=0
for k in H:
    c=(C.get('/'+k) or C.get('/'+urllib.parse.unquote(k)) or {}).get('c')
    if not c or c[0]<=n[k]: continue
    g=c[0]-n[k]; raw+=g
    if H[k]=='OK': g=min(g,tot[k]-n[k])
    newer+=c[0]-n[k]-g
    if not g: continue
    try: t=open('tmp/wptsrc/'+k.split('?')[0],encoding='utf-8',errors='replace').read().lower()
    except: t=''
    o.append((g,k,'iframe' in t or 'window.open' in t or 'html5lib_' in k or '.window.html' in k,'testdriver' in t,H[k]))
o.sort(reverse=True)
print('raw',raw,'of a newer copy of the test',newer,'gap',sum(x[0] for x in o))
print('iframe',sum(x[0] for x in o if x[2]),'testdriver only',sum(x[0] for x in o if x[3] and not x[2]),'neither',sum(x[0] for x in o if not x[2] and not x[3]), 'not run to the end',sum(x[0] for x in o if x[4]!='OK' and not x[2]))
d=collections.Counter()
for x in o:
    if not x[2]: d['/'.join(x[1].split('/')[:3])]+=x[0]
print(d.most_common(36))
for x in [x for x in o if not x[2]][:int(sys.argv[1])]: print(x[0],x[4],x[1])
