package com.trackseparator.probe;

import java.io.*;
import java.nio.*;

public final class NeuralWavCheck {
    private static byte[] wav(int rate, int frames) {
        var data = ByteBuffer.allocate(44 + frames * 4).order(ByteOrder.LITTLE_ENDIAN);
        data.putInt(0x46464952).putInt(36 + frames * 4).putInt(0x45564157);
        data.putInt(0x20746d66).putInt(16).putShort((short)1).putShort((short)2);
        data.putInt(rate).putInt(rate * 4).putShort((short)4).putShort((short)16);
        data.putInt(0x61746164).putInt(frames * 4);
        for (int i = 0; i < frames; i++) data.putShort((short)i).putShort((short)-i);
        return data.array();
    }

    private static void bad(byte[] bytes) throws Exception {
        try { NeuralEngine.readWav(new ByteArrayInputStream(bytes)); }
        catch (IOException expected) { return; }
        throw new AssertionError("Invalid WAV input accepted");
    }

    public static void main(String[] args) throws Exception {
        short[] sample = NeuralEngine.readWav(new ByteArrayInputStream(wav(48000, 32)));
        if (sample.length != 64 || sample[6] != 3 || sample[7] != -3) throw new AssertionError("Incorrect stereo PCM");
        short[] bounded = NeuralEngine.readWav(new ByteArrayInputStream(wav(48000, 48000 * 8)));
        if (bounded.length != 48000 * 7 * 2) throw new AssertionError("Unbounded clip");
        bad(wav(44100, 10));
        bad(java.util.Arrays.copyOf(wav(48000, 32), 50));
        bad(new byte[20]);
        System.out.println("5 WAV checks passed");
    }
}
