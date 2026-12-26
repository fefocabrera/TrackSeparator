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
    private static final int WINDOW = 16000 * 6;
    private final ExecutorService worker = Executors.newSingleThreadExecutor();
    private final AtomicBoolean busy = new AtomicBoolean(true);
    private final String language;
    private float[] buffer = new float[WINDOW];
    private int used, count, sum;
    private long model;
    private volatile boolean closed;
    private volatile boolean ready;
    volatile String text = "Cargando Whisper…";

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
                ready = model != 0;
                text = ready ? "" : "No se pudo cargar Whisper.";
            } catch (Exception | LinkageError error) {
                text = "Whisper no está disponible en este dispositivo.";
            } finally {
                busy.set(false);
            }
        });
    }

    void accept(short[] stereo, int length) {
        if (closed || !ready) return;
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
            worker.execute(() -> {
                try {
                    double power = 0;
                    for (float sample : captured) power += sample * sample;
                    if (power / captured.length < 0.00001) {
                        text = "";
                        return;
                    }
                    byte[] result = run(model, captured, language);
                    text = result == null ? "" : new String(result, StandardCharsets.UTF_8).strip();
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
