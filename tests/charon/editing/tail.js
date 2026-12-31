let slow=0;
for (const [k,f] of Object.entries({
 execCommand:(c,u,v)=>{const t0=performance.now();try{return editcmds().exec(lowascii(''+c),v===undefined?'':v===null?'':''+v);}catch(e){if(!window.__s){window.__s=1;console.log('SLOW '+e.stack);}throw e;}finally{const d=performance.now()-t0;if(d>2000)console.log('SLOW',d,c);}},
 queryCommandEnabled:(c)=>{c=lowascii(''+c);return editcmds().supported(c)&&editcmds().enabled(c);},queryCommandIndeterm:(c)=>editcmds().indeterm(lowascii(''+c)),
 queryCommandState:(c)=>editcmds().state(lowascii(''+c)),queryCommandSupported:(c)=>editcmds().supported(lowascii(''+c)),queryCommandValue:(c)=>editcmds().value(lowascii(''+c))}))
 document[k]=f;
