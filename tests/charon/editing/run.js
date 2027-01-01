// run.js EDIT.js OUT BASEURL PAGE...: see README.md
const {chromium}=require('playwright'); const fs=require('fs'); const [,,edit,out,base,...pages]=process.argv; const D=__dirname;
const inj='(()=>{ if(window.__e) return; window.__e=1;\n'+fs.readFileSync(D+'/shim.js','utf8')+fs.readFileSync(edit,'utf8')+fs.readFileSync(D+'/tail.js','utf8')+'})();';
(async()=>{ let b=await chromium.launch(); const o=fs.createWriteStream(out);
 for(const p of pages){ const c=await b.newContext({viewport:{width:800,height:600}}); const g=await c.newPage(); const errs=[]; g.on('pageerror',(e)=>errs.push(String(e.stack||e).slice(0,300))); g.on('console',(m)=>{if(/SLOW/.test(m.text()))errs.push(m.text());});
  if(edit!=='/dev/null') await g.addInitScript(inj);
  if(edit==='/dev/null') { await g.exposeFunction('__press',(h,k)=>g.keyboard[h](k)); await g.exposeFunction('__point',(h,x,y)=>h==='move'||h==='click'?g.mouse[h](x,y):g.mouse[h]()); }
  await g.route('**/resources/testdriver-vendor.js',(r)=>r.fulfill({contentType:'text/javascript',body:fs.readFileSync(D+(edit==='/dev/null'?'/keys.js':'/vendor.js'),'utf8')}));
  await g.route('**/resources/testharnessreport.js',(r)=>r.fulfill({contentType:'text/javascript',body:"setup({output:false});add_completion_callback((t,s)=>{window.__r=[s.status,t.map((x)=>[x.status,x.name,x.message])];});"}));
  const t0=Date.now(); let r=null; try{ await g.goto(base+p,{waitUntil:'commit',timeout:20000}); await g.waitForFunction(()=>window.__r,null,{timeout:+(process.env.T||90000)}); r=await g.evaluate(()=>window.__r);}catch(e){errs.push(String(e).slice(0,200));}
  let ok=0; if(r) for(const [s,n,m] of r[1]){ if(s===0) ok++; o.write((s===0?'PASS':'FAIL')+' '+p.slice(1)+'\t'+n.replace(/\n/g,'\\n')+'\t'+(m||'').replace(/\n/g,'\\n').slice(0,900)+'\n'); }
  console.log(p,r?`${ok} of ${r[1].length} status ${r[0]}`:'NORESULT',((Date.now()-t0)/1000).toFixed(1)+'s',errs.slice(0,3).join(' | ')); await c.close().catch(()=>{}); if(!b.isConnected()) b=await chromium.launch(); }
 await b.close(); o.end(); })();
