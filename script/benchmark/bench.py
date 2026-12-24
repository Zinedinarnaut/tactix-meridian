#!/usr/bin/env python3
"""Paired, loopback-only Mac trials against installed browser releases."""
import uuid
import argparse, ctypes, datetime, http.server, json, os, pathlib, plistlib, random, signal, statistics, struct, subprocess, sys, tempfile, threading, time, zlib

HERE=pathlib.Path(__file__).resolve().parent
ROOT=HERE.parent.parent
WORK=ROOT/'.private'/'bench'
APPS={'Atlas':WORK/'Benchmark Atlas.app', 'Chrome':pathlib.Path('/Applications/Google Chrome.app')}
libproc=ctypes.CDLL('/usr/lib/libproc.dylib')
def command(*args):
    return subprocess.check_output(args,text=True).strip()

def image(seed):
    # Fixed, generated PNG test payloads. Never read any personal files.
    def chunk(key,content):
        return struct.pack('>I',len(content))+key+content+struct.pack('>I',zlib.crc32(key+content))
    rand=random.Random(seed)
    w,h=260,154
    pixels=bytearray()
    for y in range(h):
        pixels.append(0)
        for x in range(w):
            pixels.extend((min(255, v+rand.randrange(12)) for v in
                           (25+(x+seed*21)%190,50+y,110+((x+y+seed*17)//3)%117)))
    return (b'\x89PNG\r\n\x1a\n'+chunk(b'IHDR',struct.pack('>IIBBBBB',w,h,8,2,0,0,0))
            +chunk(b'IDAT',zlib.compress(pixels,1))+chunk(b'IEND',b''))

def assets():
    data={'/img/%d.png'%n:('image/png',image(n)) for n in range(12)}
    data['/flow.js']=('text/javascript',(HERE/'flow.js').read_bytes())
    data['/workloads.js']=('text/javascript',(HERE/'workloads.js').read_bytes())
    html="""<!doctype html><html lang=en><meta charset=utf-8><link rel=icon href="data:,">
<title>Local browser benchmark</title>
<style>
*{box-sizing:border-box}html{background:#f6f6f3;color:#202b36;font:14px -apple-system,system-ui}body{width:914px;margin:18px auto}
header{display:flex;align-items:center;justify-content:space-between;margin:12px 7px 21px}header strong{font-size:19px;letter-spacing:-.6px}
header small{font-size:12px;color:#41605e}main{display:grid;grid-template-columns:repeat(4,1fr);gap:14px;margin:0 7px}
article{background:white;border:1px solid #d8ddda;border-radius:10px;overflow:hidden}
img{width:100%;height:92px;display:block;object-fit:cover}h2{font-size:14px;font-weight:600;margin:9px 12px}p{font-size:11px;margin:8px 12px;color:#536863}
#stage{position:relative;overflow:hidden;width:900px;height:432px;margin:auto}#stage:empty{display:none}body:has(#stage:not(:empty)) main{display:none}
</style><header><strong>Browser performance test</strong><small>Local test page &nbsp; / &nbsp; Temporary profile</small></header><div id=stage></div>
<main>"""
    html+=''.join('<article><img src="/img/%d.png" width="260" height="154"><h2>Color study %02d</h2><p>Generated sample · %d × %d</p></article>'%(i,i+1,260,154) for i in range(12))
    html+='</main><script src="/workloads.js"></script><script src="/flow.js"></script></html>'
    for path in ['/fresh','/cached','/child']:
        data[path]=('text/html; charset=utf-8',html.encode())
    data['/start']=('text/html; charset=utf-8',b"""<!doctype html><meta charset=utf-8><link rel=icon href="data:,">
<title>Local browser benchmark</title><body style="font:18px system-ui;margin:32px;background:#f6f6f3;color:#203446">
<strong>Browser performance test</strong><p>Preparing the local sample page...</p><script src="/flow.js"></script>""")
    return data

def processes():
    out=command('/bin/ps','-axo','pid=,ppid=,comm=')
    return {int(p):(int(pp),cmd) for p,pp,cmd in (row.strip().split(None,2) for row in out.splitlines() if len(row.split(None,2))==3)}

def footprint(pid):
    procs=processes()
    if pid not in procs: raise RuntimeError('Browser exited early')
    wanted={pid}
    # The XPC service is launched by macOS, not a child of the UI process.
    # Include only the service embedded in this precise benchmark bundle.
    if procs[pid][1] == str(APPS['Atlas']/'Contents/MacOS/Atlas'):
        service = str(APPS['Atlas']/'Contents/XPCServices/AtlasHost.xpc/Contents/MacOS/AtlasHost')
        wanted.update(p for p, (_, path) in procs.items() if path == service)
    while True:
        children={p for p,(pp,_) in procs.items() if pp in wanted}-wanted
        if not children: break
        wanted.update(children)
    total=0
    for p in wanted:
        buf=ctypes.create_string_buffer(4096)
        if libproc.proc_pid_rusage(p,4,buf)!=0: return None
        # rusage_info_v4: 16-byte uuid then seven uint64 fields before ri_phys_footprint.
        total+=struct.unpack_from('=Q',buf,72)[0]
    return {'mib':total/1048576,'count':len(wanted)}

class Server(http.server.ThreadingHTTPServer):
    request_queue_size=64

class Collector(http.server.BaseHTTPRequestHandler):
    protocol_version='HTTP/1.1'
    disable_nagle_algorithm=True
    def log_message(self,*args): pass
    def valid(self):
        return self.headers.get('Host')==self.server.host
    def send(self,data,kind='application/json',cache=False):
        self.send_response(200)
        self.send_header('Content-Type',kind)
        self.send_header('Content-Length',str(len(data)))
        self.send_header('Cache-Control','public,max-age=3600,immutable' if cache else 'no-store')
        self.end_headers()
        self.wfile.write(data)
    def do_GET(self):
        key=self.path.split('?')[0]
        if self.server.debug and key in ('/start','/fresh','/cached','/child'):print(time.strftime('%T'),'navigation',key,flush=True)
        if not self.valid() or key not in self.server.pages: self.send_error(404); return
        kind,data=self.server.pages[key]
        self.send(data,kind,cache=not kind.startswith('text/html'))
    def do_POST(self):
        n=int(self.headers.get('Content-Length','0'))
        if not self.valid() or self.path!='/event' or self.headers.get('Origin')!='http://'+self.server.host or not 0<n<8192:
            self.send_error(403); return
        event=json.loads(self.rfile.read(n))
        run=self.server
        name=event['action']
        if name in ['memory1','memory5']:
            run.launched.wait(4)
            samples=[]
            for _ in range(3):
                s=footprint(run.pid)
                if s:samples.append(s)
                time.sleep(.1)
            event['samples']=samples
        run.events.append(event)
        if run.debug and (name not in ('opened','returned') or event['depth']==2):
            print(name,str(event)[:370],flush=True)
        self.send(b'{}')
        if name in ['done','invalid','error']:run.done.set()

def trial(browser,pair,pages,launcher,debug,expected_load=None,collector=None):
    with tempfile.TemporaryDirectory(dir=WORK,prefix='pair-'+browser+'-') as home:
        home=pathlib.Path(home).resolve()
        (home/'.trial').touch()
        profile=home/'chromium'
        if browser=='Atlas':
            version('Atlas')
            manifest=plistlib.loads((APPS['Atlas']/'Contents/Info.plist').read_bytes())
            if manifest.get('AtlasBrowserProcess')=='XPC':
                token=manifest['AtlasTestRun']
                if str(uuid.UUID(token)) != token: raise RuntimeError('Invalid test run identifier')
                profile=pathlib.Path(tempfile.gettempdir())/('atlas-test-'+token)
                if profile.exists() or profile.is_symlink():
                    raise RuntimeError('The previous disposable benchmark profile is still in use')
        with Server(('127.0.0.1',0),Collector) as run:
            run.host='127.0.0.1:'+str(run.server_port)
            run.pages=pages;run.done=threading.Event();run.launched=threading.Event()
            run.pid=None;run.debug=debug;run.events=[]
            server=threading.Thread(target=run.serve_forever,args=(.05,),daemon=True)
            server.start()
            old=processes()
            try:
                result=command(str(launcher),browser,str(APPS[browser]),str(home),'http://'+run.host+'/start').split()
                pid,epoch=int(result[0]),float(result[1])
                path=str(APPS[browser]/'Contents/MacOS'/('Atlas' if browser=='Atlas' else 'Google Chrome'))
                if pid in old or processes().get(pid,(0,None))[1]!=path:
                    raise RuntimeError('Launch did not return a distinct browser instance')
                run.pid=pid;run.launched.set()
                if debug: print(browser,pid,'isolated launch',flush=True)
                for _ in range(75):
                    if run.done.wait(.4): break
                    if competing()!=expected_load:
                        raise RuntimeError("Background workload changed")
                finished=run.done.is_set()
                profile_ok=(profile/'Default').exists()
                if browser=='Atlas':
                    profile_ok=profile_ok and (home/'Library/Application Support/NativeAtlas/Encrypted/browser-session.ctvault').is_file()
                if debug and browser=='Atlas':print('Synthetic encrypted records:',len(list(home.rglob('*.ctvault'))))
                if not profile_ok: raise RuntimeError('Disposable profile was not created')
                if not finished:raise RuntimeError('Timed out after '+str([e['action'] for e in run.events]))
                return (collector or summarize)(browser,pair,epoch,run.events)
            finally:
                if run.pid and processes().get(run.pid,(0,None))[1]==path:
                    os.kill(run.pid,signal.SIGTERM)
                    for _ in range(90):
                        if run.pid not in processes():break
                        time.sleep(.1)
                    else:raise RuntimeError('Test process did not exit normally')
                if profile != home/'chromium' and run.pid and profile.is_dir() and not profile.is_symlink():
                    service=str(APPS['Atlas']/'Contents/XPCServices/AtlasHost.xpc/')+'/'
                    for _ in range(60):
                        if not any(exe.startswith(service) for _,exe in processes().values()):break
                        time.sleep(.1)
                    else:raise RuntimeError('Benchmark service did not exit normally')
                    profile.rename(home/'chromium')
                run.shutdown();server.join()

def competing():
    return next((pid for pid,(_,cmd) in processes().items() if cmd.endswith('/SolMetalCompatibilityHost')),None)

def summarize(browser,pair,epoch,events):
    def rows(key):return [e for e in events if e['action']==key]
    def values(key,field):return [e[field] for e in rows(key)]
    def med(key,field):return statistics.median(values(key,field))
    for key,n in [('start',1),('fresh',1),('cached',3),('workload',1),('memory1',1),('opened',4),('memory5',1),('returned',4),('done',1)]:
        if len(rows(key))!=n:
            raise RuntimeError('Incomplete '+key+' test: '+str(events[-1]['action'] if events else 'no page'))
    if not all(e['env']['visible'] and e['env']['scale']==2 for e in events if 'env' in e):
        raise RuntimeError('Visibility or scale changed')
    if any(e['images']!=12 or e['cached']!=0 or e['bytes']<1000000 for e in rows('fresh')):
        raise RuntimeError('Invalid first load')
    if any(e['images']!=12 or e['cached']!=12 or e['bytes']!=0 for e in rows('cached')+rows('opened')):
        raise RuntimeError('Incomplete HTTP asset cache')
    if not all(values('returned','hiding')):raise RuntimeError('Tab activation not observed')
    metrics={'startup_ms':med('start','epoch')+med('start','fcp')-epoch}
    for phase in ['fresh','cached']:
        for field in ['load','fcp']:
            metrics[phase+'_'+field+'_ms']=med(phase,field)
    metrics.update(rows('workload')[0]['workload'])
    for n in [1,5]:
        samples=rows('memory'+str(n))[0]['samples']
        if not samples:raise RuntimeError('No physical memory samples')
        metrics['memory_%d_mib'%n]=statistics.median(s['mib'] for s in samples)
    metrics.update(tab_open_ms=med('opened','ms'),tab_return_ms=med('returned','ms'))
    if any(v<0 for v in metrics.values()) or metrics['scroll_frames']!=60:
        raise RuntimeError('Invalid time or frame count')
    return dict(browser=browser,pair=pair,metrics={k:round(v,4) for k,v in metrics.items()},
                env=rows('workload')[0]['env'],launch_epoch_ms=epoch,events=events)

def version(browser):
    with (APPS[browser]/'Contents/Info.plist').open('rb') as f:
        info=plistlib.load(f)
    expected='test.local.atlas.benchmark' if browser=='Atlas' else 'com.google.Chrome'
    if info['CFBundleIdentifier']!=expected:
        raise RuntimeError('Unexpected application identity')
    return info['CFBundleShortVersionString']

def meta():
    import re
    cef=re.search(r'chromium-([\d.]+)',(ROOT/'.cef/current/include/cef_version.h').read_text()).group(1)
    return dict(product="TACTIX Meridian", date=datetime.date.today().strftime('%d %B %Y'),
        machine=command('sysctl','-n','machdep.cpu.brand_string')+' · '+str(int(command('sysctl','-n','hw.memsize'))//2**30)+' GB',
        os='macOS '+command('sw_vers','-productVersion'),atlas=version('Atlas'),chrome=version('Chrome'),cef=cef,
        notes=[
            'TACTIX Meridian used an optimized release build from the same source and the release Chromium bridge. The test copy uses a temporary in-memory key for encrypted records and has no account or update endpoint. Chrome used its installed release. Startup timings exclude personal Keychain prompts.',
            'Each launch gets a fresh profile. Both browsers use the same macOS launch API with first-run and background networking switches, temporary Chromium key storage and scripted tab opening enabled. The operating system and its file cache stay warm. An existing browser session stayed open outside both test profiles.',
            'Startup ends when a small local welcome page first paints. The browser then navigates to a separate gallery containing twelve generated PNG files, about 1.3 MB total. The HTML is always fetched from a local server. Three repeat navigations per launch reuse every image from cache. Asset timings are validated each time. Internet latency, DNS and remote sites are outside this test.',
            'Each processing task uses two warmups and five measured samples per launch. Scripted scrolling covers 60 animation intervals on the same 900 × 432 CSS pixel surface at 2× scale.',
            'Tab tests open four same-origin pages in succession and close them in reverse order. Returning measures from a scripted close to the previous visible page’s first animation callback. It does not time a mouse click or the end of a native tab animation.',
            'Memory is the summed macOS physical footprint of each new browser process, its bundled XPC service where present, and their descendants. Up to three samples are collected about 1.6 seconds after one and five gallery tabs load. Five same-site tabs can share a renderer. Memory can change with extensions, unrelated sites and longer use.'
        ])

def main():
    parser=argparse.ArgumentParser()
    parser.add_argument('output',type=pathlib.Path)
    parser.add_argument('--pairs',type=int,default=8)
    parser.add_argument('--debug',action='store_true')
    parser.add_argument('--loaded',action='store_true',help='Only while the same background graphics process stays active')
    args=parser.parse_args()
    if args.pairs<1: parser.error('At least one pair is required')
    out=args.output.resolve()
    out.parent.mkdir(parents=True,exist_ok=True)
    info=meta()
    info['condition']='loaded' if args.loaded else 'standard'
    if args.loaded:
        info['notes'].insert(0,'Separate multitasking test. A concurrent graphics workload ran during every accepted pair. Its intensity varied, so this comparison is more sensitive to background activity.')
    else:
        info['notes'].insert(0,'The separate graphics benchmark was absent during all accepted pairs. Normal background apps were left running.')
    if out.exists():
        group=json.loads(out.read_text())
        if any(group['meta'][key]!=info[key] for key in ['date','machine','os','atlas','chrome','cef','condition']):
            raise RuntimeError('Cannot combine mismatched systems or browser versions')
    else: group={'meta':info,'runs':[],'excluded':[]}
    def write():
        temp=out.with_suffix('.part')
        temp.write_text(json.dumps(group,indent=2,ensure_ascii=False,allow_nan=False))
        temp.replace(out)
    pages=assets()
    first=len(group['runs'])//2+1
    for pair in range(first,args.pairs+1):
        order=['Atlas','Chrome'] if pair%2 else ['Chrome','Atlas']
        errors=0
        while True:
            expected_load=competing() if args.loaded else None
            if args.loaded and not expected_load:
                print('Background workload ended, finishing supplemental set')
                return
            if not args.loaded and competing():
                print('Waiting for the concurrent graphics workload to finish',flush=True)
                while competing(): time.sleep(3)
                time.sleep(6)
                continue
            trials=[]
            try:
                for b in order:
                    if competing()!=expected_load: raise RuntimeError('Background workload changed')
                    print(time.strftime('%T'),pair,b,flush=True)
                    result=trial(b,pair,pages,WORK/'launch',args.debug,expected_load)
                    print(result['metrics'],flush=True)
                    trials.append(result)
                    time.sleep(.45)
            except RuntimeError as e:
                print('Excluded pair',pair,str(e),flush=True)
                group['excluded'].append(dict(pair=pair,reason=str(e),browser=b))
                write()
                if 'Background workload' not in str(e): errors+=1
                if errors>=2:raise
                if args.loaded and expected_load!=competing():return
                continue
            sizes = {(e['env']['width'], e['env']['height'], e['env']['scale'])
                     for r in group['runs'] + trials for e in r['events'] if 'env' in e}
            if len(sizes) != 1:
                raise RuntimeError(f'Page sizes differ: {sorted(sizes)}. Calibrate the window sizes before comparing.')
            group['runs'].extend(trials)
            write()
            break
    print('Finished',len(group['runs'])//2,'pairs',flush=True)

if __name__=='__main__':
    main()
