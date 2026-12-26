package com.trackseparator.probe;

/** Low-latency stereo and three-band controls for the live capture test. */
final class LiveMix {
    static final int DIRECT = 0;
    static final int STEREO = 1;
    static final int BANDS = 2;
    private static final float LOW = coefficient(180);
    private static final float HIGH = coefficient(3200);
    private final float[] low = new float[2];
    private final float[] upper = new float[2];
    private float firstGain = 1;
    private float secondGain = 1;
    private float thirdGain = 1;

    private static float coefficient(int frequency) {
        return (float) (1 - Math.exp(-2 * Math.PI * frequency / 48000));
    }

    void process(short[] pcm, int count, int mode, float first, float second, float third) {
        for (int i = 0; i + 1 < count; i += 2) {
            firstGain += (first - firstGain) * .005f;
            secondGain += (second - secondGain) * .005f;
            thirdGain += (third - thirdGain) * .005f;
            float left = pcm[i], right = pcm[i + 1];
            if (mode == STEREO) {
                float mid = (left + right) * .5f * firstGain;
                float side = (left - right) * .5f * secondGain;
                pcm[i] = clip(mid + side);
                pcm[i + 1] = clip(mid - side);
            } else if (mode == BANDS) {
                for (int channel = 0; channel < 2; channel++) {
                    float sample = pcm[i + channel];
                    low[channel] += LOW * (sample - low[channel]);
                    upper[channel] += HIGH * (sample - upper[channel]);
                    pcm[i + channel] = clip(low[channel] * firstGain
                            + (upper[channel] - low[channel]) * secondGain
                            + (sample - upper[channel]) * thirdGain);
                }
            }
        }
    }

    private static short clip(float value) {
        return (short) Math.max(Short.MIN_VALUE, Math.min(Short.MAX_VALUE, Math.round(value)));
    }
}
