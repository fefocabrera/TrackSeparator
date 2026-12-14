# HPSS real-time prototype probe

This is a compute/reconstruction probe for a possible low-cost alternative to
the current neural separator. It is not a plug-in and does not capture Spotify
or alter Ableton routing.

## Current result

Compiled with the system C++ compiler using `-O3 -std=c++17` on the Intel
MacBook Pro 15,1. A deterministic 48 kHz synthetic stereo mixture containing
sustained tones and short transients was run through 5,622 frames (1,024-point
FFT, 256-sample hop):

| Measure | Result |
| --- | ---: |
| Audio represented | 30.0 s |
| Compute time | 1.59 s |
| RTF | 0.053 |
| Window latency | 21.33 ms |
| Max error of harmonic + percussive spectral split | 1.6e-14 |

The RTF is a useful CPU headroom signal for this scalar probe. It is **not** a
real-time plug-in qualification: it currently runs frames offline, does not
implement causal overlap-add output scheduling, and was not measured under
Ableton, BlackHole, or Scarlett load. The reconstruction error only confirms
that the two spectral masks sum back to the input; it does not measure
separation quality or audible artifacts.

## What HPSS can control

The method estimates components that remain stable over time (harmonic) and
components that are stable across neighboring frequency bins (percussive).
It cannot identify “voice,” “guitar,” “bass,” or “drums.” A voice or piano note
can remain in the harmonic output along with guitar; drums and other transients
can remain in the percussive output. It is an explicitly approximate practice
tool.

## Experimental VST3 implementation

The VST3 now contains a causal streaming overlap-add HPSS mode with preallocated
buffers, smoothed harmonic/percussive gains, and 1,023 samples of reported
latency. It is separate from the neural mode and processes only the track where
the plug-in is inserted. The x86_64 bundle compiled, was sealed, and passed
strict signature/bundle verification. It has not yet been exercised in Live or
listened to on real music. Keep the original neural mode available and do not
interpret these controls as instrument stems.

Next qualification: use CC0 or generated music and then the user's Spotify
track to measure sustained callback timing, reconstruction, peak level, and
audible quality under Ableton/BlackHole/Scarlett load. The HPSS algorithm
classifies temporal/spectral patterns; it cannot promise removal of voice,
guitar, bass, or drums by identity. See
[`plugin-reference/docs/HPSS-EXPERIMENTAL-TEST.md`](../plugin-reference/docs/HPSS-EXPERIMENTAL-TEST.md)
for the user's first-listening procedure.

## Reproduce

```sh
c++ -O3 -std=c++17 streaming-prototype/hpss_realtime_probe.cpp \
  -o /private/tmp/hpss_realtime_probe
/private/tmp/hpss_realtime_probe
```
