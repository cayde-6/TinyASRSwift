#!/usr/bin/env python3
"""Run local recognizers on identical PCM inputs, score exact normalized text."""
import argparse,json,pathlib,re,subprocess,time,unicodedata,statistics,hashlib,sys,os,platform
P=pathlib.Path
def tokens(s):
    s=unicodedata.normalize('NFKC',s).casefold().replace('ё','е')
    return re.findall(r'[^\W_]+',s,flags=re.UNICODE)
def distance(ref,hyp):
    # Tuple (cost, substitutions, deletions, insertions), tie-break deterministic.
    prev=[(i,0,0,i) for i in range(len(hyp)+1)]
    for i,r in enumerate(ref,1):
        curr=[(i,0,i,0)]
        for j,h in enumerate(hyp,1):
            if r==h: curr.append(prev[j-1]); continue
            a,b,c,d=prev[j-1]; sub=(a+1,b+1,c,d)
            a,b,c,d=prev[j]; delete=(a+1,b,c+1,d)
            a,b,c,d=curr[-1]; insert=(a+1,b,c,d+1)
            curr.append(min([sub,delete,insert]))
        prev=curr
    return prev[-1]
def scores(ref,hyp):
    r,h=tokens(ref),tokens(hyp)
    n,s,d,i=distance(r,h)
    rc,hc=''.join(r),''.join(h)
    c,cs,cd,ci=distance(rc,hc)
    return dict(ref_words=len(r),word_errors=n,substitutions=s,deletions=d,insertions=i,ref_chars=len(rc),char_errors=c)
def model_id(path):
    with open(path,'rb') as f: sha=hashlib.file_digest(f,'sha256').hexdigest()
    return dict(file=path.name,bytes=path.stat().st_size,sha256=sha)
def summary(records):
    categories={}
    for r in records: categories.setdefault(r['category'],[]).append(r)
    out={}
    for category,rs in categories.items():
        a={k:sum(r[k] for r in rs) for k in ['ref_words','word_errors','substitutions','deletions','insertions','ref_chars','char_errors','duration','wall_seconds']}
        a.update(n=len(rs),wer=a['word_errors']/a['ref_words'],cer=a['char_errors']/a['ref_chars'],rtf=a['wall_seconds']/a['duration'],speed=a['duration']/a['wall_seconds'],max_rss_bytes=max(r['rss_bytes'] for r in rs),seconds_per_file_median=statistics.median(r['wall_seconds'] for r in rs))
        out[category]=a
    return out
def main():
    a=argparse.ArgumentParser()
    a.add_argument('fixtures',type=P); a.add_argument('out',type=P)
    a.add_argument('--tiny-cli',type=P,required=True);a.add_argument('--tiny-model',type=P,required=True);a.add_argument('--vad',type=P,required=True)
    a.add_argument('--whisper-cli',type=P,required=True);a.add_argument('--whisper',nargs='+',type=P,required=True)
    a.add_argument('--cpu',action='store_true');a.add_argument('--default-whisper',action='store_true',help='Use upstream default beam size, best-of and temperature fallback');a.add_argument('--only',choices=['tinyasr','whisper']);a.add_argument('--threads',type=int,choices=[4],default=4)
    args=a.parse_args()
    args.out.mkdir(parents=True,exist_ok=True);fixtures=json.loads((args.fixtures/'manifest.json').read_text())
    engines=[('tinyasr',args.tiny_model)]+[(m.stem,argsm) for argsm in args.whisper for m in [argsm]]
    cfg={'platform':platform.platform(),'cpu':subprocess.check_output(['sysctl','-n','machdep.cpu.brand_string'],text=True).strip(),'physical_memory_bytes':int(subprocess.check_output(['sysctl','-n','hw.memsize'],text=True)), 'threads':args.threads,'language':'ru','whisper_backend':'CPU' if args.cpu else 'Metal (default, verify logs)','whisper_beam':5 if args.default_whisper else 4,'whisper_best_of':5 if args.default_whisper else 4,'whisper_temperature_fallback':args.default_whisper,'tinyasr_beam':4,'timing':'wall clock fresh process, including model load, audio I/O, decoding, output and exit','vad_model':model_id(args.vad)}
    output={'configuration':cfg,'engines':{}}
    for engine,model in engines:
        if args.only=='tinyasr' and engine!='tinyasr':continue
        if args.only=='whisper' and engine=='tinyasr':continue
        results=[]; logs_dir=args.out/engine;logs_dir.mkdir(exist_ok=True)
        for fixture in fixtures:
            f=args.fixtures/fixture['file']
            if engine=='tinyasr':cmd=[str(args.tiny_cli),str(model),str(args.vad),'ru',str(f)]
            else:
                prefix=logs_dir/fixture['id']
                cmd=[str(args.whisper_cli),'-m',str(model),'-l','ru','-t',str(args.threads),'-f',str(f),'-otxt','-of',str(prefix)]
                if not args.default_whisper:cmd+=['-bs','4','-bo','4','-nf']
                if args.cpu:cmd+=['-ng']
            start=time.perf_counter(); p=subprocess.run(['/usr/bin/time','-l',*cmd],capture_output=True,text=True); elapsed=time.perf_counter()-start
            (logs_dir/(fixture['id']+'.stderr.log')).write_text(p.stderr)
            if p.returncode: raise RuntimeError(f'{engine} {fixture["id"]}: {p.stderr[-600:]}')
            hyp=p.stdout.strip() if engine=='tinyasr' else prefix.with_suffix('.txt').read_text().strip()
            rss=re.search(r'(\d+)\s+maximum resident set size',p.stderr)
            assert rss
            result={**fixture,'hypothesis':hyp,'wall_seconds':elapsed,'rss_bytes':int(rss.group(1)),**scores(fixture['reference'],hyp)}
            results.append(result)
            print(engine,fixture['id'],f'WER {result["word_errors"]}/{result["ref_words"]}, {elapsed:.2f}s',flush=True)
            # Persist useful partials if interrupted, no fabricated aggregate.
            (args.out/(engine+'.partial.json')).write_text(json.dumps(results,ensure_ascii=False,indent=2))
        output['engines'][engine]={'model':model_id(model),'records':results,'summary':summary(results)}
        (args.out/'report.json').write_text(json.dumps(output,ensure_ascii=False,indent=2)+'\n')
        (args.out/(engine+'.partial.json')).unlink()
    print(json.dumps({k:v['summary'] for k,v in output['engines'].items()},indent=2))
if __name__=='__main__':main()
