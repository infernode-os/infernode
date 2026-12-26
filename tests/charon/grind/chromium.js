// chromium.js css/dir/test.html ...: does the Chromium here pass each,
// pixel for pixel?  Served from $W (tmp/wptmore unless set).  A test
// wpt.fyi's Chromium passes and this one does not is no gap to close.
const {chromium}=require('playwright'),http=require('http'),fs=require('fs'),path=require('path');
const root=process.env.W||process.cwd()+'/tmp/wptmore';const ty={'.html':'text/html','.htm':'text/html','.xht':'application/xhtml+xml','.xhtml':'application/xhtml+xml','.css':'text/css','.svg':'image/svg+xml','.js':'text/javascript','.png':'image/png'};
(async()=>{const s=http.createServer((q,r)=>{let f=path.join(root,decodeURIComponent(q.url.split('?')[0]));if(!fs.existsSync(f)||fs.statSync(f).isDirectory()){r.writeHead(404);return r.end()}r.writeHead(200,{'Content-Type':ty[path.extname(f)]||'application/octet-stream'});r.end(fs.readFileSync(f))}).listen(0,'127.0.0.1');
await new Promise(r=>s.on('listening',r));const base='http://127.0.0.1:'+s.address().port+'/';
const b=await chromium.launch();const p=await b.newPage({viewport:{width:800,height:600}});
for(const t of process.argv.slice(2)){try{await p.goto(base+t);const refs=await p.evaluate(()=>[...document.querySelectorAll('link[rel=match],link[rel=mismatch]')].map(l=>[l.rel,l.href]));
for(let i=0;i<20&&await p.evaluate(()=>document.documentElement.classList.contains('reftest-wait'));i++)await p.waitForTimeout(100);
const a=await p.screenshot();const o=[];for(const [k,h] of refs){await p.goto(h);const c=await p.screenshot();o.push(k+':'+(a.equals(c)?'same':'differs'))}console.log(t,o.join(' '))}catch(e){console.log(t,'error',e.message.split('\n')[0])}}
await b.close();s.close()})()
