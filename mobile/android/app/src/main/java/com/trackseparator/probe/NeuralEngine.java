package com.trackseparator.probe;

import android.media.*;
import java.io.*;

final class NeuralEngine {
    static final boolean AVAILABLE;
    static {
        boolean loaded;
        try { System.loadLibrary("track_stem_probe"); loaded = true; }
        catch (UnsatisfiedLinkError ignored) { loaded = false; }
        AVAILABLE = loaded;
    }
    static native long open(String model);
    static native float[] run(long handle, short[] pcm);
    static native void close(long handle);
    static final java.util.concurrent.locks.ReentrantLock MODEL_LOCK = new java.util.concurrent.locks.ReentrantLock();
    static float[] separate(String model, short[] pcm) throws InterruptedException {
        MODEL_LOCK.lockInterruptibly();
        long handle = 0;
        try { handle = open(model); return run(handle, pcm); }
        finally { if (handle != 0) close(handle); MODEL_LOCK.unlock(); }
    }
    private static final int LIMIT = 7 * 48000 * 2;

    // Accept a deliberately narrow format, import at most seven seconds, and never decode off-device.
    static short[] readWav(InputStream source) throws IOException {
        if (source == null) throw new IOException("No se pudo abrir el WAV");
        try (DataInputStream stream = new DataInputStream(new BufferedInputStream(source))) {
            if (stream.readInt() != 0x52494646) throw new IOException("El archivo no es RIFF");
            int remaining = Integer.reverseBytes(stream.readInt());
            if (stream.readInt() != 0x57415645 || remaining < 36) throw new IOException("WAV inválido");
            remaining -= 4;
            boolean format = false;
            int scanned = 0;
            while (remaining >= 8 && scanned < 1024 * 1024) {
                int tag = stream.readInt(), count = Integer.reverseBytes(stream.readInt());
                if (count < 0 || count > remaining - 8) throw new IOException("Tamaño WAV inválido");
                if (tag == 0x64617461) {
                    if (!format || count < 4 || count % 4 != 0) throw new IOException("Datos PCM inválidos");
                    short[] pcm = new short[Math.min(LIMIT, count / 2)];
                    for (int i = 0; i < pcm.length; ++i) pcm[i] = Short.reverseBytes(stream.readShort());
                    return pcm;
                }
                if (tag == 0x666d7420) {
                    if (count < 16) throw new IOException("Encabezado WAV incompleto");
                    int kind = Short.reverseBytes(stream.readShort());
                    int channels = Short.reverseBytes(stream.readShort());
                    int rate = Integer.reverseBytes(stream.readInt());
                    int bytesPerSecond = Integer.reverseBytes(stream.readInt());
                    int frameBytes = Short.reverseBytes(stream.readShort());
                    int bits = Short.reverseBytes(stream.readShort());
                    if (kind != 1 || channels != 2 || rate != 48000 || bytesPerSecond != 192000 || frameBytes != 4 || bits != 16)
                        throw new IOException("Usá WAV PCM, estéreo, 48 kHz y 16 bits");
                    format = true;
                    stream.skipNBytes(count - 16L);
                } else {
                    if (count > 1024 * 1024 - scanned) throw new IOException("Metadatos WAV excesivos");
                    stream.skipNBytes(count);
                }
                if ((count & 1) != 0) stream.skipNBytes(1);
                remaining -= 8 + count + (count & 1);
                scanned += 8 + count + (count & 1);
            }
            throw new IOException("No se encontró un bloque PCM");
        }
    }

    static void play(float[] stems, boolean[] active) {
        int length = stems.length / 4;
        android.media.AudioTrack track = new AudioTrack.Builder()
                .setAudioAttributes(new AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_MEDIA)
                        .setAllowedCapturePolicy(AudioAttributes.ALLOW_CAPTURE_BY_NONE).build())
                .setAudioFormat(new AudioFormat.Builder().setSampleRate(48000).setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                        .setChannelMask(AudioFormat.CHANNEL_OUT_STEREO).build())
                .setBufferSizeInBytes(Math.max(16384, AudioTrack.getMinBufferSize(48000,
                        AudioFormat.CHANNEL_OUT_STEREO, AudioFormat.ENCODING_PCM_16BIT)))
                .setTransferMode(AudioTrack.MODE_STREAM).build();
        try {
            short[] mixed = new short[4096];
            track.play();
            for (int at = 0; at < length && !Thread.currentThread().isInterrupted();) {
                int count = Math.min(mixed.length, length - at);
                for (int i = 0; i < count; ++i) {
                    float sum = 0;
                    for (int stem = 0; stem < 4; ++stem)
                        if (active[stem]) sum += stems[stem * length + at + i];
                    mixed[i] = (short) Math.max(-32768, Math.min(32767, Math.round(sum * 32768)));
                }
                int written = track.write(mixed, 0, count, AudioTrack.WRITE_BLOCKING);
                if (written <= 0) throw new IllegalStateException("No se pudo reproducir la mezcla");
                at += written;
            }
            // Stream mode returns after enqueueing; stop() drains pending playback rather than dropping the tail.
            track.stop();
        } finally {
            track.release();
        }
    }
}
