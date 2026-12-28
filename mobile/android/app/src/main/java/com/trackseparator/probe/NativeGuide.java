package com.trackseparator.probe;

import android.content.Context;
import java.io.File;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.StandardCopyOption;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.atomic.AtomicBoolean;

/** Transcribes the captured mix on-device, outside the capture thread. */
final class NativeGuide implements AutoCloseable {
    record Phrase(long capturedAt, String text) {}
    private static final int WINDOW = 16000 * 6;
    private final ExecutorService worker = Executors.newSingleThreadExecutor();
    private final AtomicBoolean busy = new AtomicBoolean();
    private final String language;
    private float[] buffer = new float[WINDOW];
    private int used, count, sum;
    private long model;
    private volatile boolean closed;
    private volatile boolean unavailable;
    volatile String text = "Cargando Whisper…";
    volatile java.util.List<Phrase> phrases = java.util.List.of();

    NativeGuide(Context context, String language) {
        this.language = language;
        worker.execute(() -> {
            try {
                System.loadLibrary("live_track_guide");
                var file = new File(context.getFilesDir(), "ggml-base-q5_1.bin");
                if (!file.isFile()) {
                    var temporary = File.createTempFile("whisper-", ".tmp", context.getFilesDir());
                    try (var input = context.getAssets().open("ggml-base-q5_1.bin")) {
                        Files.copy(input, temporary.toPath(), StandardCopyOption.REPLACE_EXISTING);
                        Files.move(temporary.toPath(), file.toPath(), StandardCopyOption.REPLACE_EXISTING);
                    } finally {
                        Files.deleteIfExists(temporary.toPath());
                    }
                }
                model = create(file.getAbsolutePath());
                unavailable = model == 0;
                text = unavailable ? "No se pudo cargar Whisper." : "";
            } catch (Exception | LinkageError error) {
                unavailable = true;
                text = "Whisper no está disponible en este dispositivo.";
            }
        });
    }

    void accept(short[] stereo, int length) {
        if (closed || unavailable) return;
        for (int i = 0; i + 1 < length; i += 2) {
            sum += stereo[i] + stereo[i + 1];
            if (++count != 3) continue;
            buffer[used++] = sum / (32768f * 6);
            count = sum = 0;
            if (used != WINDOW) continue;
            used = 0;
            if (!busy.compareAndSet(false, true)) continue;
            float[] captured = buffer;
            buffer = new float[WINDOW];
            long capturedAt = android.os.SystemClock.elapsedRealtime()
                    - (WINDOW * 1000L / 16000) - (length - i - 2) * 1000L / 96000;
            worker.execute(() -> {
                try {
                    if (closed || model == 0) return;
                    double power = 0;
                    for (float sample : captured) power += sample * sample;
                    if (power / captured.length < 0.00001) {
                        text = "";
                        phrases = java.util.List.of();
                        return;
                    }
                    byte[] result = run(model, captured, language);
                    var found = new java.util.ArrayList<Phrase>();
                    if (result != null) {
                        for (String line : new String(result, StandardCharsets.UTF_8).split("\\R")) {
                            String[] parts = line.split("\t", 2);
                            if (parts.length == 2 && !parts[1].isBlank())
                                found.add(new Phrase(capturedAt + Long.parseLong(parts[0]), parts[1].strip()));
                        }
                    }
                    phrases = java.util.List.copyOf(found);
                    text = found.stream().map(Phrase::text).collect(java.util.stream.Collectors.joining(" "));
                } finally {
                    busy.set(false);
                }
            });
        }
    }

    @Override public void close() {
        closed = true;
        worker.execute(() -> { if (model != 0) destroy(model); });
        worker.shutdown();
    }

    private static native long create(String model);
    private static native byte[] run(long model, float[] mono, String language);
    private static native void destroy(long model);
}
