#!/usr/bin/env python3
"""Recompute all launch metrics from the local collector events, offline."""
from pathlib import Path
from statistics import median
import sys,json
import bench

def verify(data):
    runs=data['runs']
    assert len(runs)%2==0 and len(runs)>0
    expected=['Atlas','Chrome']
    geometry = (runs[0]['env']['width'], runs[0]['env']['height'], runs[0]['env']['scale'])
    for i,run in enumerate(runs):
        pair=i//2+1
        browser=expected[(i%2+i//2)%2]
        assert (pair,browser)==(run['pair'],run['browser'])
        reported=bench.summarize(browser,pair,run['launch_epoch_ms'],run['events'])
        assert reported['metrics']==run['metrics']
        assert reported['env']==run['env']
        major=data['meta']['cef' if browser=='Atlas' else 'chrome'].split('.')[0]
        assert 'Chrome/'+major+'.' in run['env']['userAgent']
        assert run['env']['height']>=500 and run['env']['width']>=920
        assert all((env['width'], env['height'], env['scale']) == geometry
                   for env in (e['env'] for e in run['events'] if 'env' in e))
        opens = [e for e in run['events'] if e['action'] == 'opened']
        assert [e['depth'] for e in opens] == [1, 2, 3, 4]
        assert [e['depth'] for e in run['events'] if e['action'] == 'returned'] == [3, 2, 1, 0]
        assert all(0 <= e['ttfb'] <= e['fcp'] <= e['ms'] for e in opens)
        assert all(e['samples'] and all(t['mib']>0 and t['count']>=3 for t in e['samples'])
                   for e in run['events'] if e['action'].startswith('memory'))
    print('Recomputed',len(runs),'launches;',len(data.get('excluded',[])),'excluded pairs')
    print('Viewports:',sorted(set((r['browser'],r['env']['width'],r['env']['height'],r['env']['scale']) for r in runs)))
    label = "Meridian" if data['meta'].get('product') == "TACTIX Meridian" else "Atlas"
    print(f'{"Metric":<20} {label:>9} {"Chrome":>9} {"A/C/ties":>10} {"Gap":>7}')
    for key in runs[0]['metrics']:
        samples=[[r['metrics'][key] for r in runs if r['browser']==name] for name in expected]
        a,c=map(median,samples)
        wins=sum(i<j for i,j in zip(*samples))
        loses=sum(i>j for i,j in zip(*samples))
        equal=len(runs)//2-wins-loses
        print(f'{key:<20} {a:9.2f} {c:9.2f} {wins:2}/{loses:2}/{equal:2} {abs(a-c)/(max(a,c) or 1):8.1%}')

if __name__=='__main__':
    verify(json.loads(Path(sys.argv[1]).read_text()))
