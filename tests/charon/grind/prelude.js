// prelude.js PRELUDE [TEST]: starts the prelude in a bare context over stub natives (prelude.py runs it)
// (idl.js and node.js require it)
const vm = require('vm'), fs = require('fs');
// timer(id, ms): asked for one, to call hooks.timer(id) then
function start(file, timer = () => {}, now = () => 0) {
  const ctx = vm.createContext(vm.constants?.DONT_CONTEXTIFY ?? {}, {});
  const mk = vm.runInContext(`(function(timer,now){
   const nodes=[null,{k:1,n:'#document',c:[],p:0,a:new Map()}];
   const el=(k,n,p)=>{const i=nodes.push({k,n,c:[],p,a:new Map(),d:''})-1; if(p) nodes[p].c.push(i); return i;};
   const h=el(3,'html',1); el(3,'head',h); el(3,'body',h);
   const own={inworker:false,xml:false,quirks:false,dpr:1,
    kind:(i)=>nodes[i]?nodes[i].k:0,name:(i)=>nodes[i]?nodes[i].n:'',ns:()=>0,parent:(i)=>nodes[i]?nodes[i].p:0,
    children:(i,e)=>(nodes[i]?.c??[]).filter((x)=>!e||nodes[x].k===3),first:(i)=>nodes[i]?.c[0]||0,last:(i)=>nodes[i]?.c.at(-1)||0,
    next:(i)=>{const p=nodes[nodes[i].p];return p?p.c[p.c.indexOf(i)+1]||0:0;},prev:(i)=>{const p=nodes[nodes[i].p];return p?p.c[p.c.indexOf(i)-1]||0:0;},
    create:(k,n)=>el(k,n,0),insert:(p,c,b)=>{const q=nodes[nodes[c].p]; if(q)q.c.splice(q.c.indexOf(c),1); const l=nodes[p].c; b?l.splice(l.indexOf(b),0,c):l.push(c); nodes[c].p=p;},
    remove:(c)=>{const q=nodes[nodes[c].p]; if(q)q.c.splice(q.c.indexOf(c),1); nodes[c].p=0;},
    attr:(i,n)=>nodes[i]&&nodes[i].a.has(n)?nodes[i].a.get(n):null,setattr:(i,n,v)=>{nodes[i].a.set(n,v);},delattr:(i,n)=>{nodes[i].a.delete(n);},attrs:(i)=>[...nodes[i].a.keys()],
    data:(i)=>nodes[i].d,setdata:(i,v)=>{nodes[i].d=v;},gen:()=>1,now,timer,url:'http://h/',descendants:()=>[],select:()=>[],matches:()=>false,viewport:()=>[800,600,0,0],textrects:()=>[],box:()=>[1,0,0,10,10],computed:()=>'',log(){}, history:()=>[0,1,''],
    shown(){}};
   return new Proxy(own,{get(t,k){ if(k in t) return t[k]; return t[k]=(...a)=>'';}});
  })`, ctx);
  const hooks = vm.runInContext(fs.readFileSync(file, 'utf8'), ctx, {filename: 'prelude.js'})(mk(timer, now));
  return [ctx, hooks];
}
module.exports = {start};
if (require.main === module)
  try {
    const [ctx, hooks] = start(process.argv[2]);
    console.log('started', Object.keys(hooks).length);
    if (process.argv[3]) console.log(vm.runInContext(fs.readFileSync(process.argv[3], 'utf8'), ctx));
  } catch (e) { console.log(String(e.stack).split('\n').slice(0, 8).join('\n')); }
