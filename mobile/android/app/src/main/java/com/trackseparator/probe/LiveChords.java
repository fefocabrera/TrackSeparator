package com.trackseparator.probe;

/** Estimates major/minor triads from a one-second window of the captured mix. */
final class LiveChords {
    private static final int RATE = 3000;
    private static final int DOWNSAMPLE = 16;
    private static final int FIRST_NOTE = 45;
    private static final int LAST_NOTE = 76;
    private static final String[] NAMES = {"C", "C♯", "D", "E♭", "E", "F",
            "F♯", "G", "A♭", "A", "B♭", "B"};
    private final float[] samples = new float[RATE];
    private final double[] window = new double[RATE];
    private final double[] coefficients = new double[LAST_NOTE - FIRST_NOTE + 1];
    private int used;
    private int pending;
    private int sum;
    private String last = "—";

    LiveChords() {
        for (int i = 0; i < RATE; i++)
            window[i] = .5 - .5 * Math.cos(2 * Math.PI * i / (RATE - 1));
        for (int note = FIRST_NOTE; note <= LAST_NOTE; note++) {
            double hz = 440 * Math.pow(2, (note - 69) / 12.0);
            coefficients[note - FIRST_NOTE] = 2 * Math.cos(2 * Math.PI * hz / RATE);
        }
    }

    String accept(short[] stereo, int count) {
        for (int i = 0; i + 1 < count; i += 2) {
            sum += stereo[i] + stereo[i + 1];
            if (++pending == DOWNSAMPLE) {
                samples[used++] = sum / (32768f * 2 * DOWNSAMPLE);
                pending = 0;
                sum = 0;
                if (used == RATE) {
                    last = estimate();
                    used = 0;
                }
            }
        }
        return last;
    }

    private String estimate() {
        double signal = 0;
        for (float sample : samples) signal += sample * sample;
        if (signal / RATE < .00001) return "—";
        double[] chroma = new double[12];
        for (int i = 0; i < coefficients.length; i++) {
            double coefficient = coefficients[i], previous = 0, older = 0;
            for (int frame = 0; frame < RATE; frame++) {
                double next = samples[frame] * window[frame] + coefficient * previous - older;
                older = previous;
                previous = next;
            }
            double power = previous * previous + older * older - coefficient * previous * older;
            chroma[(FIRST_NOTE + i) % 12] += Math.max(0, power);
        }
        double total = 0;
        for (double power : chroma) total += power;
        double best = 0;
        String chord = "—";
        for (int root = 0; root < 12; root++) {
            for (int third : new int[]{4, 3}) {
                double a = chroma[root], b = chroma[(root + third) % 12], c = chroma[(root + 7) % 12];
                if (Math.min(a, Math.min(b, c)) < .04 * total) continue;
                double score = (a + b + c) / total;
                if (score > best) {
                    best = score;
                    chord = NAMES[root] + (third == 3 ? "m" : "");
                }
            }
        }
        return best >= .65 ? chord : "—";
    }
}
