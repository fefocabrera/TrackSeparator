package com.trackseparator.probe;

import java.util.Arrays;

public final class StemModeCheck {
    public static void main(String[] args) {
        check(StemMode.FOUR.count == 4 && StemMode.SIX.count == 6, "counts");
        check(Arrays.equals(StemMode.FOUR.labels(), new String[]{"Bajo", "Voz", "Otros", "Batería"}), "legacy names");
        check(Arrays.equals(StemMode.SIX.labels(), new String[]{"Bajo", "Voz", "Otros", "Batería", "Guitarra", "Piano"}), "six names");
        float[] four = {0.1f, 0.1f, 0.2f, 0.2f, 0.3f, 0.3f, 0.4f, 0.4f};
        float[] six = Arrays.copyOf(four, 12);
        six[8] = six[9] = 0.5f;
        six[10] = six[11] = 0.6f;
        short[] out = new short[2];
        boolean[] all = StemMode.allActive();
        StemMode.FOUR.mix(four, all, 2, 0, out, 2);
        check(out[0] == 32767 && out[1] == 32767, "legacy sum/clamp");
        boolean[] mask = new boolean[6];
        mask[4] = true;
        StemMode.SIX.mix(six, mask, 2, 0, out, 2);
        check(out[0] == 16384 && out[1] == 16384, "guitar alone");
        mask[4] = false; mask[5] = true;
        StemMode.SIX.mix(six, mask, 2, 0, out, 2);
        check(out[0] == Math.round(0.6f * 32768) && out[1] == out[0], "piano alone");
        StemMode.FOUR.mix(four, mask, 2, 0, out, 2);
        check(out[0] == 0 && out[1] == 0, "extra mask never affects four mode");
        mask = new boolean[6]; mask[2] = true;
        StemMode.SIX.mix(six, mask, 2, 0, out, 2);
        check(out[0] == Math.round(0.3f * 32768), "other remains residual");
        try { StemMode.SIX.length(four); throw new AssertionError("wrong shape accepted"); }
        catch (IllegalStateException expected) {}
        try { StemMode.SIX.mix(six, new boolean[4], 2, 0, out, 2); throw new AssertionError("wrong mask accepted"); }
        catch (IllegalArgumentException expected) {}
        System.out.println("10 stem-mode checks passed");
    }
    private static void check(boolean condition, String message) {
        if (!condition) throw new AssertionError(message);
    }
}
