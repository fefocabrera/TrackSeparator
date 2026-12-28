package com.trackseparator.probe;

import android.content.Context;
import java.io.*;
import java.nio.file.*;
import java.security.*;
import java.util.HexFormat;

final class BundledModel {
    private static final String NAME = "htdemucs-42M-v1.0-F16.gguf";
    private static final String HASH = "0531c009533f69d292f71263815d447ce23224062fbf6335db19d3577efb87c7";
    private static final java.util.concurrent.atomic.AtomicBoolean PREPARING =
            new java.util.concurrent.atomic.AtomicBoolean();

    static void prepareInBackground(Context context) {
        Context app = context.getApplicationContext();
        if (new File(app.getFilesDir(), NAME).isFile() || !PREPARING.compareAndSet(false, true)) return;
        new Thread(() -> {
            try {
                android.os.Process.setThreadPriority(android.os.Process.THREAD_PRIORITY_BACKGROUND);
                prepare(app, StemMode.FOUR);
            } catch (Exception error) {
                android.util.Log.w("TrackSeparator", "No se pudo preparar el modelo de audio", error);
            } finally {
                PREPARING.set(false);
            }
        }, "htdemucs-prepare").start();
    }
    static boolean sixPresent(Context context) {
        File target = new File(context.getFilesDir(), ModelWeights.SIX_NAME);
        return target.isFile() && target.length() == ModelWeights.SIX_SIZE;
    }
    private static final Object SIX_INSTALL_LOCK = new Object();
    static void installSix(Context context) throws Exception {
        // The optional network transfer must not block preparation of the original offline model.
        synchronized (SIX_INSTALL_LOCK) {
            ModelWeights.fetchSix(new File(context.getFilesDir(), ModelWeights.SIX_NAME));
        }
    }
    static synchronized String prepare(Context context, StemMode mode) throws Exception {
        if (mode == StemMode.SIX) {
            File target = new File(context.getFilesDir(), ModelWeights.SIX_NAME);
            if (!ModelWeights.valid(target, ModelWeights.SIX_SIZE, ModelWeights.SIX_HASH))
                throw new IOException("Pesos de seis pistas ausentes o inválidos: revisá Ajustes");
            return target.getAbsolutePath();
        }
        File target = new File(context.getFilesDir(), NAME);
        if (target.length() == 105072000 && HASH.equals(digest(target))) return target.getAbsolutePath();
        File temp = File.createTempFile("htdemucs-", ".part", context.getCacheDir());
        try (InputStream source = context.getAssets().open(NAME);
             OutputStream output = new FileOutputStream(temp)) {
            byte[] buffer = new byte[65536];
            int count;
            long total = 0;
            while ((count = source.read(buffer)) != -1) {
                if (Thread.currentThread().isInterrupted()) throw new InterruptedIOException();
                total += count;
                if (total > 105072000) throw new IOException("Pesos incompatibles");
                output.write(buffer, 0, count);
            }
        } catch (Exception e) { temp.delete(); throw e; }
        try {
            if (temp.length() != 105072000 || !HASH.equals(digest(temp))) throw new IOException("Pesos HTDemucs inválidos");
            Files.move(temp.toPath(), target.toPath(), StandardCopyOption.REPLACE_EXISTING, StandardCopyOption.ATOMIC_MOVE);
            return target.getAbsolutePath();
        } finally { temp.delete(); }
    }
    private static String digest(File file) throws Exception {
        MessageDigest sha = MessageDigest.getInstance("SHA-256");
        try (InputStream stream = new FileInputStream(file)) {
            byte[] buffer = new byte[65536];
            for (int count; (count = stream.read(buffer)) != -1;) sha.update(buffer, 0, count);
        }
        return HexFormat.of().formatHex(sha.digest());
    }
}
