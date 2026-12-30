#!/usr/bin/env python3
"""Strict named-entity/technical-term exact-match count; intentionally script-sensitive."""
import argparse,json,pathlib
from compare import tokens
def hit(target,hypothesis):
    t,h=tokens(target),tokens(hypothesis)
    return any(h[i:i+len(t)]==t for i in range(len(h)-len(t)+1))
def main():
    parser=argparse.ArgumentParser()
    parser.add_argument('reports',nargs='+',type=pathlib.Path)
    args=parser.parse_args()
    refs={i['id']:i for i in json.loads(pathlib.Path(__file__).with_name('stress.json').read_text())}
    out={}
    for p in args.reports:
        engines=json.loads(p.read_text())['engines']
        if p.name in out:
            raise ValueError('Use distinct report filenames to preserve both configurations')
        out[str(p.name)]={}
        for k,e in engines.items():
            summary={}
            for r in e['records']:
                if r['id'] not in refs:continue
                targets=refs[r['id']]['targets']
                h=r['hypothesis']
                hits=[t for t in targets if hit(t,h)]
                group=summary.setdefault(r['category'],{'matched':0,'total':0,'samples':[]})
                group['matched']+=len(hits);group['total']+=len(targets)
                group['samples'].append(dict(id=r['id'],hits=hits,misses=[t for t in targets if t not in hits],hypothesis=h))
            out[p.name][k]=summary
    print(json.dumps(out,ensure_ascii=False,indent=2))
if __name__=='__main__':main()
