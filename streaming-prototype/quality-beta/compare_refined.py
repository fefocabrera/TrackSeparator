"""Compare stable worker and refined worker on identical deterministic multitrack PCM."""
import argparse
import json
import os
from pathlib import Path
import struct
import subprocess
import sys
import time
import numpy as np

here = Path(__file__).resolve().parent
parser = argparse.ArgumentParser()
parser.add_argument("--windows", type=int, default=12)
parser.add_argument("--guide", action="store_true")
args = parser.parse_args()
rng = np.random.default_rng(73)
rate = 48000
t = np.arange((args.windows+1)*rate)/rate
phase = 2*np.pi*t
bass = .17*np.sin(55*phase)+.06*np.sin(110*phase)
vocal = .12*np.sin(221*phase+.12*np.sin(5*phase))+.035*np.sin(663*phase)
other = sum(.055*np.sin(n*phase) for n in (261.6,329.6,392))
drums = .15*np.exp(-18*(t%.5))*np.sin(70*phase)+.10*rng.normal(size=t.size)*np.exp(-30*(t%.25))
sources = np.stack([bass,vocal,other,drums])
pan = np.array([[1,.97],[.95,1],[.75,1],[1,.8]])
mix = np.ascontiguousarray((sources.T@pan).astype("<f4"))
for refined in [False,True]:
    cmd=[sys.executable,str(here/"separate_hybrid_xumx.py"),"--stream","--seconds","2","--model-dir",str(here.parent/"models")]
    if refined: cmd.append("--refine")
    p=subprocess.Popen(cmd,stdin=subprocess.PIPE,stdout=subprocess.PIPE,stderr=sys.stderr)
    try:
        while True:
            line=p.stdout.readline()
            if line.startswith(b"MODEL_READY"): break
            if not line: raise RuntimeError("Worker failed to initialize")
        elapsed=[]; errors=[[],[]]
        for i in range(args.windows):
            start=i*rate; end=start+2*rate
            stem=[0,3][i%2]; gains=np.ones(4,dtype="<f4"); gains[stem]=0
            window=mix[start:end]
            now=time.perf_counter()
            p.stdin.write(struct.pack("<I",len(window) | ((1 << 31) if args.guide else 0))+gains.tobytes()+window.tobytes()); p.stdin.flush()
            out=np.frombuffer(p.stdout.read(window.nbytes),dtype="<f4").reshape(window.shape)
            if args.guide:
                voice = np.frombuffer(p.stdout.read(len(window)*4), dtype="<f4")
                assert voice.size == len(window) and np.isfinite(voice).all()
            elapsed.append(time.perf_counter()-now)
            target=window-sources[stem,start:end,None]*pan[stem]
            middle=slice(rate//2,-rate//2)
            errors[i%2].append(10*np.log10(np.sum(target[middle]**2)/np.sum((out[middle]-target[middle])**2)))
        print(json.dumps(dict(refined=refined,p95_s=np.percentile(elapsed,95),median_s=np.median(elapsed),synthetic_mute_bass_snr_db=np.mean(errors[0]),synthetic_mute_drums_snr_db=np.mean(errors[1]))),flush=True)
    finally:
        p.stdin.close(); p.wait()
