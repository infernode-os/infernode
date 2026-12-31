const TEXT=3, HTMLNS='http://www.w3.org/1999/xhtml', KEY=Symbol();
const TAB=[null], IDS=new WeakMap();
function idof(n){ if(!n) return 0; let i=IDS.get(n); if(!i){ i=TAB.push(n)-1; IDS.set(n,i);} return i; }
const wrap=(i)=>i?TAB[i]:null; idof(document);
let GEN=1; new MutationObserver(()=>0).observe(document,{subtree:true,childList:true,attributes:true,characterData:true});
const n_=(i)=>TAB[i];
const N={attr:(i,k)=>n_(i).getAttribute?n_(i).getAttribute(k):null,data:(i)=>n_(i).data??'',name:(i)=>n_(i).nodeType===1?n_(i).localName:n_(i).nodeName,
 ns:(i)=>{const u=n_(i).namespaceURI;return u===HTMLNS||u==null?0:/svg/.test(u)?1:2;},prev:(i)=>idof(n_(i).previousSibling),parent:(i)=>idof(n_(i).parentNode),
 kind:(i)=>n_(i).nodeType,children:(i)=>[...n_(i).childNodes].map(idof),gen:()=>++GEN,
 descendants:(i,how,t)=>!n_(i).querySelectorAll?[]:[...n_(i).querySelectorAll(t)].map(idof),
 computed:(i,p)=>{const e=n_(i);if(!e.isConnected)return '';const s=getComputedStyle(e);let v=s.getPropertyValue(p);if(p==='white-space'&&!v)v=s.whiteSpace;return v;}};
const SELECTION=getSelection(), str=(x)=>''+x, lowascii=(s)=>s.replace(/[A-Z]/g,(c)=>c.toLowerCase()), connected=(i)=>n_(i).isConnected;
const pointlen=(i)=>{const n=n_(i);return n.nodeType===3||n.nodeType===8?n.data.length:n.nodeType===10?0:n.childNodes.length;};
function pointcmp(a,ao,b,bo){ const p=new Range(),q=new Range(), at=(r,n,o)=>n.nodeType===10?r.setStartBefore(n):r.setStart(n,o); at(p,n_(a),ao); at(q,n_(b),bo); try{return p.compareBoundaryPoints(0,q);}catch(e){return n_(a).getRootNode()===n_(b).getRootNode()?0:1;} }
const LIVE=[]; const oc=document.createRange; document.createRange=function(){const r=oc.call(document);LIVE.push(r);return r;};
const liveranges=()=>{const l=new Set(LIVE.slice(-20)); if(SELECTION.rangeCount)l.add(SELECTION.getRangeAt(0)); return [...l];};
Range.prototype._points=function(){return [idof(this.startContainer),this.startOffset,idof(this.endContainer),this.endOffset];};
const htmlel=(n)=>document.createElementNS(HTMLNS,n);
const cv=document.createElement('canvas').getContext('2d',{willReadFrequently:true});
function ccolour(i,s){ if(!CSS.supports('color',s)) return null; cv.clearRect(0,0,1,1); cv.fillStyle='#000'; cv.fillStyle=s; const f=cv.fillStyle; let m=/^#(..)(..)(..)$/.exec(f); if(m) return [...m.slice(1).map((x)=>parseInt(x,16)),255]; m=/rgba?\(([^)]*)\)/.exec(f); if(m){const p=m[1].split(',').map(Number);return [p[0],p[1],p[2],Math.round((p[3]??1)*255)];} return null; }
const chex=(c)=>'#'+c.map((x)=>x.toString(16).padStart(2,'0')).join('');
let focused=0, focusedctl=0; const istextarea=()=>false,istextfield=()=>false,canedit=()=>false,rawvalue=()=>'',fieldsel=()=>null,fieldedit=()=>0,trusted=false,showctlsel=()=>0,putsel=()=>0,putraw=()=>0,dragstore=()=>0,dispatch=()=>true,ctlsel=null,lowertype=(x)=>x.toLowerCase();
const prevch=(s,i)=>i-1,nextch=(s,i)=>i+1;
const strictly=()=>0,opneeds=()=>0,domerr=(n,m)=>new DOMException(m,n);
const fire=(t,type,o,C)=>t.dispatchEvent(new C(type,o));
Range.prototype._set=function(s,e){const f=(x)=>typeof x==='number'?n_(x):x; this.setStart(f(s[0]),s[1]); this.setEnd(f(e[0]),e[1]);};
