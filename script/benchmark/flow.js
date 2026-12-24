// The app receives a single loopback URL. The page times its own work and
// submits only synthetic measurements to the same, short-lived HTTP server.
(async () => {
  const phase = location.pathname.slice(1);
  const depth = phase==='child' ? Number(location.search.slice(1)) : 0;
  const later = ms => new Promise(r => setTimeout(r,ms));
  const frame = () => new Promise(r => requestAnimationFrame(r));
  const now = () => performance.timeOrigin + performance.now();
  const post = async (action, fields = {}) => {
    const res = await fetch('/event', {method:'POST', headers:{'Content-Type':'application/json'},
      body:JSON.stringify({action, phase, depth, ...fields})});
    if (!res.ok) throw new Error('Collector unavailable');
    return res.json();
  };
  let hiding = false, child = null, leftAt = 0;
  const visible = () => document.visibilityState === 'visible';
  const env = () => ({width:innerWidth,height:innerHeight,scale:devicePixelRatio,
    visible:visible(), focus:document.hasFocus(), windowWidth:outerWidth, windowHeight:outerHeight,
    userAgent:navigator.userAgent});
  let returned = false;
  const error = async e => {
    await post('error',{message:String(e), env:env()});
  };
  window.addEventListener('unhandledrejection',e=>error(e.reason));
  document.addEventListener('visibilitychange',()=>{if(child && !visible()) hiding=true});
  window.noteLeaving = t => {
    leftAt = t;
    // The browser may deliver the first frame ahead of the visibility event.
    // Wait for a visible animation frame in the revealed parent.
    const check = async () => {
      if(returned) return;
      if(!visible() || !child.closed) {requestAnimationFrame(check);return;}
      returned = true;
      const ms = now()-leftAt;
      await post('returned',{ms,hiding,focused:document.hasFocus()});
      await later(180);
      if (depth) leave(); else await post('done');
    };
    requestAnimationFrame(check);
  };
  function leave() {
    window.opener.noteLeaving(now());
    window.close();
  }
  function nextTab(){
    window.childStart=now();
    child=window.open('/child?'+(depth+1),'_blank');
    if (!child) throw new Error('Child tab did not open');
    if(!visible()) hiding=true;
  }
  try {
    if(document.readyState!=='complete') await new Promise(r=>window.addEventListener('load',r,{once:true}));
    await later(100);
    let paint;
    for(let i=0;i<40;i++){
      paint = performance.getEntriesByName('first-contentful-paint','paint')[0];
      if(paint) break;
      await later(25);
    }
    const nav=performance.getEntriesByType('navigation')[0];
    const assets=performance.getEntriesByType('resource').filter(e=>e.name.includes('/img/'));
    const data={epoch:performance.timeOrigin,fcp:paint?.startTime,load:nav.loadEventEnd,
      ttfb:nav.responseStart, firstImage:assets[0]?.startTime, lastImage:Math.max(...assets.map(a=>a.responseEnd)), images:assets.length, bytes:assets.reduce((n,r)=>n+r.transferSize,0),
      cached:assets.filter(r=>r.transferSize===0).length,env:env()};
    if(!paint || !visible()) {await post('invalid',{...data,problem:'Paint or visibility'}); return;}
    if(depth){
      data.ms=performance.timeOrigin+paint.startTime-window.opener.childStart;
      await post('opened',data);
      await later(depth===4 ? 1600 : 210);
      if(depth<4) nextTab();
      else {
        await post('memory5');
        leave();
      }
    }else if(phase==='start'){
      await post('start',data);
      await later(1300);
      location.replace('/fresh');
    }else if(phase==='fresh'){
      await post('fresh',data);
      await later(1600);
      await post('memory1');
      location.replace('/cached');
    }else{
      await post('cached',data);
      const repeat = Number(sessionStorage.getItem('visits')||0) + 1;
      sessionStorage.setItem('visits',repeat);
      if(repeat<3) {
        await later(120);
        location.replace('/cached?run='+repeat);
        return;
      }
      await later(300);
      await frame();
      const workload=await benchWorkloads();
      await post('workload',{workload,env:env()});
      await later(300);
      nextTab();
    }
  } catch(e) {await error(e)}
})();
