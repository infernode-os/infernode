// node.js PRELUDE WPTDIR page.any.js|page.html...: testharness.js tests that need no document, on the prelude over stub natives
const vm=require('vm'),fs=require('fs'),path=require('path'); const [,,pre,W,...pages]=process.argv;
let P=0,F=0; const one=(p)=>new Promise((done)=>{
 const [ctx,hooks]=require('./prelude.js').start(pre,(id,ms)=>{setTimeout(()=>hooks.timer(id),ms)},()=>performance.now()); let src=fs.readFileSync(W+'/'+p,'utf8'),l=[];
 const res=(u)=>{ try { return fs.readFileSync(u[0]==='/'?W+u:path.join(W,path.dirname(p),u),'utf8'); } catch (e) { return ''; } };
 if(p.endsWith('.js')){ for(const m of src.matchAll(/^\/\/ META: script=(.*)$/gm)) l.push(res(m[1].trim())); l.push(src); }
 else for(const m of src.matchAll(/<script([^>]*)>([^]*?)<\/script>/g)){ const s=/src=["']?([^"' >]+)/.exec(m[1]); if(s){ if(!/testharness(report)?\.js/.test(s[1])) l.push(res(s[1])); } else l.push(m[2]); }
 let over=false; ctx.__done=(tests)=>{ over=true; for(const t of tests){ if(t.status===0) P++; else { F++; console.log('FAIL',p,'|',t.name,'|',String(t.message).slice(0,process.env.L||260)); } } done(); };
 const th=fs.readFileSync(W+'/resources/testharness.js','utf8').replace(/^\}\)\(self\);/m,'})(__g);');
 ctx.__st=(f,n)=>setTimeout(f,n); try{ vm.runInContext('var __g={setTimeout:(f,n)=>{__st(f,n)},clearTimeout:()=>{},Promise,location:undefined,GLOBAL:{isWindow:()=>true,isWorker:()=>false,isShadowRealm:()=>false}};globalThis.GLOBAL=__g.GLOBAL;if(typeof importScripts==="undefined") globalThis.importScripts=()=>{};__g.self=__g;'+th+';for(const k of Object.getOwnPropertyNames(__g)) if(!/^(setTimeout|clearTimeout|Promise|location|self|GLOBAL)$/.test(k)) globalThis[k]=__g[k]; setup({explicit_done:true,output:false}); add_completion_callback((t)=>__done(t));',ctx);
  for(const s of l) vm.runInContext(s,ctx,{filename:p}); vm.runInContext('done()',ctx);
 }catch(e){ console.log('ERROR',p,String(e.stack).split('\n').slice(0,3).join(' ')); over=true; done(); }
 setTimeout(()=>{ if(!over) console.log('TIMEOUT',p); done(); },4000);
});
process.on('uncaughtException',(e)=>console.log('UNC',String(e).slice(0,200))); process.on('unhandledRejection',(e)=>console.log('UNH',e&&e.stack||e)); (async()=>{ for(const p of pages) await one(p); console.log('pass',P,'fail',F); process.exit(0); })();
