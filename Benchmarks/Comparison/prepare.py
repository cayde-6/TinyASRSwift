#!/usr/bin/env python3
"""Deterministic local fixtures; don't redistribute FLEURS audio or generated voice audio."""
import argparse, hashlib, json, random, pathlib, subprocess, wave
import pyarrow.parquet as pq
P=pathlib.Path
def run(*args): subprocess.run(args,check=True,stdout=subprocess.DEVNULL,stderr=subprocess.PIPE)
def to_pcm(source,dest):
    run("ffmpeg","-nostdin","-hide_banner","-loglevel","error","-y","-i",str(source),"-ar","16000","-ac","1","-c:a","pcm_s16le",str(dest))
def seconds(p):
    with wave.open(str(p)) as w: return w.getnframes()/w.getframerate()
def digest(p):
    return hashlib.sha256(p.read_bytes()).hexdigest()
def entry(dest,**info):
    return dict(info,file=dest.name,duration=seconds(dest),sha256=digest(dest))
def main():
    ap=argparse.ArgumentParser()
    ap.add_argument("parquet",type=P); ap.add_argument("out",type=P); ap.add_argument("--n",type=int,default=32)
    args=ap.parse_args(); args.out.mkdir(parents=True,exist_ok=True)
    file=pq.ParquetFile(args.parquet)
    print(file.schema)
    # Only metadata first. Pick N distinct prompt IDs from the test split, before inference.
    rows=file.read(columns=['id','raw_transcription','num_samples','gender']).to_pylist()
    order=list(range(len(rows))); random.Random(20261230).shuffle(order)
    selected=[]; seen=set()
    for row_index in order:
        r=rows[row_index]
        if r["id"] in seen or not 16000*3 <= r["num_samples"] <= 16000*45: continue
        seen.add(r["id"]);selected.append(row_index)
        if len(selected)==args.n:break
    remaining=set(selected); audio={}
    index=0
    for batch in file.iter_batches(columns=['audio'],batch_size=16):
        for i,r in enumerate(batch.to_pylist()):
            row_index=index+i
            if row_index in remaining:
                data=r['audio']; audio[row_index]=data
                remaining.remove(row_index)
        index+=batch.num_rows
        if not remaining: break
    assert not remaining
    records=[]
    for row_index in selected:
        r=rows[row_index]; id=f"fleurs-{row_index:04d}"
        data=audio[row_index]; path=args.out/(id+'.source')
        path.write_bytes(data['bytes'])
        dest=args.out/(id+'.wav');to_pcm(path,dest);path.unlink()
        records.append(entry(dest,id=id,category='fleurs',reference=r['raw_transcription'],row_index=row_index,prompt_id=r['id'],gender=r['gender']))
    # Long input is a composite of the same real human read-speech fixtures.
    # Include complete utterances until duration is closest to five minutes, with 400ms silence.
    components=[]; length=0
    for r in records:
        new=length+r['duration']+(.4 if components else 0)
        if new > 300 and abs(new-300)>abs(length-300):break
        components.append(r);length=new
        if length>=300:break
    dest=args.out/'fleurs-long.wav'
    with wave.open(str(dest),'wb') as w:
        w.setnchannels(1);w.setsampwidth(2);w.setframerate(16000)
        for i,r in enumerate(components):
            if i:w.writeframes(b'\0'*(6400*2))
            with wave.open(str(args.out/r['file'])) as f:w.writeframes(f.readframes(f.getnframes()))
    records.append(entry(dest,id='fleurs-long',category='long_composite',reference=' '.join(r['reference'] for r in components),components=[r['id'] for r in components],silence_seconds_between=.4))
    for r in json.loads(P(__file__).with_name('stress.json').read_text()):
        p=args.out/(r['id']+'.aiff'); dest=args.out/(r['id']+'.wav')
        run("say","-v","Milena","-r","155","-o",str(p),r['reference']);to_pcm(p,dest);p.unlink()
        records.append(entry(dest,**r,synthetic=True,voice='Milena',words_per_minute=155))
    # Deterministic reference/transcript manifest, includes provenance and hashes.
    (args.out/'manifest.json').write_text(json.dumps(records,ensure_ascii=False,indent=2)+'\n')
    print('Rows in split',len(rows),'selected',len(selected),'real speech seconds',sum(r['duration'] for r in records if r['category']=='fleurs'),'long',length)
if __name__=='__main__':main()
