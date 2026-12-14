"""Train a small major/minor chord classifier on synthetic harmonic profiles."""
import json
import numpy as np
from pathlib import Path

rng = np.random.default_rng(4290)
labels = np.tile(np.arange(24), 300)
x = rng.uniform(0, 0.20, (len(labels), 12))
for row, label in zip(x, labels):
    for interval in (0, 3 if label >= 12 else 4, 7):
        pc = (label + interval) % 12
        amp = rng.uniform(.5, 1.4)
        row[pc] += amp
        row[(pc + 7) % 12] += .2 * amp
    row[rng.integers(12)] += rng.uniform(0, .5)
x /= x.max(axis=1, keepdims=True)
w = rng.normal(0, .02, (12, 24))
b = np.zeros(24)
for i in range(1800):
    idx = rng.choice(len(x), 128)
    scores = x[idx] @ w + b
    probs = np.exp(scores - scores.max(axis=1, keepdims=True))
    probs /= probs.sum(axis=1, keepdims=True)
    probs[np.arange(len(idx)), labels[idx]] -= 1
    w -= .2 * x[idx].T @ probs / len(idx)
    b -= .2 * probs.mean(axis=0)
Path(__file__).with_name("chord_head.json").write_text(json.dumps({"weights":w.tolist(),"bias":b.tolist()}))
