package com.trackseparator.probe;

/** Optional host JNI smoke test. Uses only generated test tones, not music from external services. */
public final class NeuralHostCheck {
    public static void main(String[] args) throws Exception {
        if (args.length != 2 || !NeuralEngine.AVAILABLE)
            throw new AssertionError("Pass verified four- and six-stem GGUF paths with JVM native library configured");
        short[] signal = new short[96000];
        for (int i = 0; i < signal.length; i += 2) {
            double t = i / 96000.0;
            signal[i] = (short)(4000 * Math.sin(2 * Math.PI * 220 * t));
            signal[i+1] = (short)(4000 * Math.sin(2 * Math.PI * 330 * t));
        }
        try {
            long wrong = NeuralEngine.open(args[1], 4);
            NeuralEngine.close(wrong);
            throw new AssertionError("wrong model accepted");
        } catch (IllegalStateException expected) {}
        for (StemMode mode : StemMode.values()) {
            long start = System.nanoTime();
            String path = mode == StemMode.FOUR ? args[0] : args[1];
            float[] stems = NeuralEngine.separate(path, mode, signal);
            if (stems.length != mode.count * signal.length) throw new AssertionError("invalid shape " + mode);
            double[] energy = new double[mode.count];
            for (int j = 0; j < stems.length; j++) {
                float sample = stems[j];
                if (!Float.isFinite(sample)) throw new AssertionError("nonfinite " + mode);
                energy[j / signal.length] += sample * (double)sample;
            }
            if (mode == StemMode.SIX && (energy[4] == energy[5]
                    || energy[4] <= 0 || energy[5] <= 0)) throw new AssertionError("independent stems not present");
            System.out.printf("%s: %d samples, energies=%s, host time %.2fs (load + inference)%n",
                    mode, stems.length, java.util.Arrays.toString(energy), (System.nanoTime() - start) / 1e9);
        }
    }
}
