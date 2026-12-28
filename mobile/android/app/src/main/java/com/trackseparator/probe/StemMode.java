package com.trackseparator.probe;

import java.util.Arrays;

/** Canonical Java/JNI order. The first four indices retain the existing mixer contract. */
enum StemMode {
    FOUR(4, "4 pistas"),
    SIX(6, "6 pistas");

    static final String[] NAMES = {"Bajo", "Voz", "Otros", "Batería", "Guitarra", "Piano"};
    final int count;
    final String title;

    StemMode(int count, String title) { this.count = count; this.title = title; }

    static boolean[] allActive() {
        boolean[] active = new boolean[NAMES.length];
        Arrays.fill(active, true);
        return active;
    }

    String[] labels() { return Arrays.copyOf(NAMES, count); }

    int length(float[] stems) {
        if (stems.length == 0 || stems.length % (count * 2) != 0)
            throw new IllegalStateException("Formato de pistas inválido");
        return stems.length / count;
    }

    /** Identical sum/clamp in four-stem mode; six adds independently controllable sources. */
    void mix(float[] stems, boolean[] active, int length, int offset, short[] output, int samples) {
        if (active.length < count || length != length(stems) || offset < 0
                || samples < 0 || samples > output.length || offset > length - samples)
            throw new IllegalArgumentException("Mezcla de pistas inválida");
        for (int i = 0; i < samples; i++) {
            float value = 0;
            for (int stem = 0; stem < count; stem++)
                if (active[stem]) value += stems[stem * length + offset + i];
            output[i] = (short)Math.max(-32768, Math.min(32767, Math.round(value * 32768)));
        }
    }
}
