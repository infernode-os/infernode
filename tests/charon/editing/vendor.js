(()=>{ const M=new Set(); const exec=(c,v)=>document.execCommand(c,false,v);
 const key=(k)=>{ const e=document.activeElement||document.body; 
  if(!e.dispatchEvent(new KeyboardEvent('keydown',{key:k,bubbles:true,cancelable:true}))) return;
  const ctl=M.has('\uE009')||M.has('\uE03D'), sh=M.has('\uE008'), alt=M.has('\uE00A');
  if(k==='\uE003') exec('delete'); else if(k==='\uE017') exec('forwarddelete'); else if(k==='\uE007'||k==='\uE006') exec(sh?'insertlinebreak':'insertparagraph');
  else if(ctl){ const c={b:'bold',i:'italic',u:'underline',z:sh?'redo':'undo',a:'selectall'}[k.toLowerCase()]; if(c) exec(c); }
  else if(k<'\uE000'||k>'\uF8FF') exec('inserttext',k); };
 const I=window.test_driver_internal; I.in_automation=true;
 I.send_keys=async(el,keys)=>{ if(document.activeElement!==el) el.focus(); for(const k of keys) key(k); };
 I.click=async(el,c)=>{ el.dispatchEvent(new MouseEvent('mousedown',{bubbles:true,cancelable:true}))&&el.focus&&el.focus(); el.dispatchEvent(new MouseEvent('mouseup',{bubbles:true})); el.click(); };
 I.action_sequence=async(acts)=>{ let n=Math.max(...acts.map((a)=>a.actions.length)); for(let i=0;i<n;i++) for(const a of acts){ const x=a.actions[i]; if(!x) continue; if(x.type==='keyDown'){ if('\uE008\uE009\uE00A\uE03D'.includes(x.value)) M.add(x.value); else key(x.value);} else if(x.type==='keyUp') M.delete(x.value); } };
 I.set_permission=async()=>{}; I.bless=async(i,f)=>f&&f(); })();
