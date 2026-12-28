package com.trackseparator.probe;

import android.app.*;
import android.content.*;
import android.net.Uri;
import android.widget.*;
import java.io.*;
import java.nio.file.*;
import java.security.*;
import java.util.HexFormat;
import java.util.concurrent.*;

final class NeuralPreview implements AutoCloseable {
    static final int MODEL = 30, WAV = 31;
    private static final String HASH = "0531c009533f69d292f71263815d447ce23224062fbf6335db19d3577efb87c7";
    private static final long MODEL_BYTES = 105072000;
    private final ProbeActivity activity;
    private final TextView status;
    private final File model;
    private final ExecutorService worker = Executors.newSingleThreadExecutor();
    private boolean busy;
    private volatile boolean closed;

    NeuralPreview(ProbeActivity activity, LinearLayout layout) {
        this.activity = activity;
        model = new File(activity.getFilesDir(), "htdemucs-42M-v1.0-F16.gguf");
        status = new TextView(activity);
        status.setTextColor(0xffe3a171);
        status.setText(NeuralEngine.AVAILABLE ? "HTDemucs · prueba local del modelo seleccionado" : "HTDemucs no incluido en este APK");
        layout.addView(status);
        if (NeuralEngine.AVAILABLE) {
            button(layout, "Probar HTDemucs con señal sintética", this::synthetic);
            button(layout, "Separar WAV local (primeros 7 s)", () -> {
                pick(WAV, "*/*");
            });
        }
    }

    boolean busy() { return busy; }
    private void synthetic() {
        if (busy || CaptureService.running || activity.modelSelectionBusy()) { status.setText("Detené captura o esperá la preparación del modelo"); return; }
        StemMode mode = CaptureService.stemMode;
        submit("Probando HTDemucs · " + mode.title + " con tono sintético…", () -> {
            short[] signal = new short[96000];
            for (int i = 0; i < signal.length; i += 2) {
                double time = i / 96000.0;
                signal[i] = (short)(4000 * Math.sin(2 * Math.PI * 220 * time));
                signal[i+1] = (short)(4000 * Math.sin(2 * Math.PI * 330 * time));
            }
            long start = android.os.SystemClock.elapsedRealtime();
            float[] separated = NeuralEngine.separate(BundledModel.prepare(activity, mode), mode, signal);
            long elapsed = android.os.SystemClock.elapsedRealtime() - start;
            done("Prueba sintética OK: " + elapsed + " ms para 1 s; incluye carga", () -> chooseMix(separated, mode));
        });
    }
    private void button(LinearLayout layout, String title, Runnable action) {
        Button button = new Button(activity);
        button.setText(title);
        button.setOnClickListener(v -> action.run());
        layout.addView(button);
    }
    private void pick(int request, String type) {
        if (busy || CaptureService.running || activity.modelSelectionBusy()) { status.setText("Detené captura o esperá la preparación del modelo"); return; }
        Intent intent = new Intent(Intent.ACTION_OPEN_DOCUMENT).setType(type).addCategory(Intent.CATEGORY_OPENABLE);
        activity.startActivityForResult(intent, request);
    }

    boolean onResult(int request, int result, Intent data) {
        if (request != MODEL && request != WAV) return false;
        if (result != Activity.RESULT_OK || data == null || data.getData() == null || busy || closed || activity.modelSelectionBusy()) return true;
        Uri uri = data.getData();
        if (request == MODEL) submit("Verificando pesos locales…", () -> {
            importModel(uri);
            done("Pesos HTDemucs verificados", null);
        });
        else {
            StemMode mode = CaptureService.stemMode;
            submit("Separando localmente · " + mode.title + "…", () -> {
                short[] pcm = NeuralEngine.readWav(activity.getContentResolver().openInputStream(uri));
                long start = android.os.SystemClock.elapsedRealtime();
                float[] separated = NeuralEngine.separate(BundledModel.prepare(activity, mode), mode, pcm);
                long elapsed = android.os.SystemClock.elapsedRealtime() - start;
                double seconds = pcm.length / 96000.0;
                double rtf = elapsed / (1000.0 * seconds);
                String measurement = String.format(java.util.Locale.US, "HTDemucs: %.1f s para %.1f s de audio (RTF %.2f)", elapsed / 1000.0, seconds, rtf);
                done(measurement, () -> chooseMix(separated, mode));
            });
        }
        return true;
    }

    private void importModel(Uri uri) throws Exception {
        File temp = File.createTempFile("htdemucs-", ".part", activity.getCacheDir());
        try {
            MessageDigest hash = MessageDigest.getInstance("SHA-256");
            try (InputStream input = activity.getContentResolver().openInputStream(uri);
                 OutputStream output = new FileOutputStream(temp)) {
                if (input == null) throw new IOException("No se pudieron abrir los pesos");
                byte[] buffer = new byte[65536];
                long bytes = 0;
                for (int read; (read = input.read(buffer)) != -1;) {
                    if (Thread.currentThread().isInterrupted()) throw new InterruptedIOException();
                    bytes += read;
                    if (bytes > MODEL_BYTES) throw new IOException("Modelo incompatible");
                    hash.update(buffer, 0, read);
                    output.write(buffer, 0, read);
                }
                if (bytes != MODEL_BYTES || !HASH.equals(HexFormat.of().formatHex(hash.digest())))
                    throw new IOException("No coincide con el modelo HTDemucs F16 de escritorio");
            }
            Files.move(temp.toPath(), model.toPath(), StandardCopyOption.REPLACE_EXISTING, StandardCopyOption.ATOMIC_MOVE);
        } finally { temp.delete(); }
    }

    private void chooseMix(float[] stems, StemMode mode) {
        boolean[] selected = java.util.Arrays.copyOf(StemMode.allActive(), mode.count);
        AlertDialog dialog = new AlertDialog.Builder(activity).setTitle("HTDemucs · " + mode.title)
                .setMultiChoiceItems(mode.labels(), selected,
                        (d, index, checked) -> selected[index] = checked)
                .setPositiveButton("Escuchar", null).setNegativeButton("Cerrar", null).create();
        dialog.setOnShowListener(unused -> dialog.getButton(AlertDialog.BUTTON_POSITIVE).setOnClickListener(v -> {
            if (busy || CaptureService.running || activity.modelSelectionBusy()) return;
            boolean[] snapshot = selected.clone();
            submit("Reproduciendo mezcla local…", () -> {
                NeuralEngine.play(stems, mode, snapshot);
                done("Mezcla local terminada", null);
            });
        }));
        dialog.show();
    }

    private interface Work { void run() throws Exception; }
    private void submit(String description, Work action) {
        busy = true;
        status.setText(description);
        worker.execute(() -> {
            try { action.run(); }
            catch (Exception e) { done(e.getMessage() == null ? "Falló la prueba local" : e.getMessage(), null); }
        });
    }
    private void done(String text, Runnable next) {
        activity.runOnUiThread(() -> {
            if (closed || activity.isFinishing()) return;
            busy = false;
            status.setText(text);
            if (next != null) next.run();
        });
    }
    @Override public void close() {
        closed = true;
        worker.shutdownNow();
    }
}
