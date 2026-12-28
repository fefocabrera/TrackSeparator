package com.trackseparator.probe;
import android.content.Context;
import android.media.*;
import android.os.SystemClock;
import java.util.Locale;
import java.util.concurrent.ArrayBlockingQueue;

final class NeuralLive implements AutoCloseable {
    private record Result(float[] stems, long firstMs) {}
    private final NeuralWindows input;
    private final ArrayBlockingQueue<Result> output = new ArrayBlockingQueue<>(1);
    private final Thread compute, player;
    private volatile boolean stopped;
    boolean closing() { return stopped; }
    volatile boolean failed;
    private volatile boolean processing;
    private volatile boolean playing;
    volatile long heardCaptureTime;
    private volatile double rtf;
    private final java.util.concurrent.atomic.AtomicLong outputDrops = new java.util.concurrent.atomic.AtomicLong();
    private final int seconds;

    NeuralLive(Context context, int seconds) {
        this.seconds = seconds;
        input = new NeuralWindows(96000 * seconds);
        compute = new Thread(() -> infer(context.getApplicationContext()), "htdemucs-inference");
        player = new Thread(this::play, "htdemucs-playback");
        compute.start();
        player.start();
    }
    void accept(short[] samples, int count) {
        if (!stopped) input.accept(samples, count, SystemClock.elapsedRealtime());
    }
    boolean finished() { return !compute.isAlive() && !player.isAlive(); }
    private void infer(Context context) {
        long handle = 0;
        boolean locked = false;
        try {
            CaptureService.neuralStatus = "Preparando modelo incluido…";
            NeuralEngine.MODEL_LOCK.lockInterruptibly();
            locked = true;
            handle = NeuralEngine.open(BundledModel.prepare(context));
            while (!stopped) {
                NeuralWindows.Window window = input.take();
                processing = true;
                long start = SystemClock.elapsedRealtime();
                float[] stems = NeuralEngine.run(handle, window.pcm());
                rtf = (SystemClock.elapsedRealtime() - start) / (seconds * 1000.0);
                processing = false;
                if (!stopped && !output.offer(new Result(stems, window.firstMs()),
                        seconds * 1000L, java.util.concurrent.TimeUnit.MILLISECONDS)) outputDrops.incrementAndGet();
                report();
            }
        } catch (InterruptedException ignored) {
        } catch (Throwable error) {
            if (!stopped) {
                failed = true;
                CaptureService.neuralStatus = "Falló HTDemucs; se vuelve a DSP explícitamente";
            }
        } finally { if (handle != 0) NeuralEngine.close(handle); if (locked) NeuralEngine.MODEL_LOCK.unlock(); stopped = true; player.interrupt(); }
    }
    private void report() {
        if (failed || stopped) return;
        long dropped = input.dropped.get() + outputDrops.get();
        CaptureService.neuralStatus = String.format(Locale.US,
                "HTDemucs experimental · RTF %.2f · ventanas omitidas %d%s", rtf, dropped,
                rtf >= 1 || dropped > 0 ? " · no continuo" : " · continuidad por validar");
    }
    private void play() {
        AudioTrack track = null;
        try {
            track = CaptureService.createOutput();
            long submittedFrames = 0;
            while (!stopped) {
                Result result = output.take();
                if (stopped) break;
                playing = true;
                CaptureService.neuralDelay = "Retraso al iniciar ventana: " + (SystemClock.elapsedRealtime() - result.firstMs) + " ms";
                int length = result.stems.length / 4;
                long windowOutputStart = submittedFrames;
                short[] pcm = new short[4096];
                track.play();
                for (int offset = 0; !stopped && offset < length;) {
                    int count = Math.min(pcm.length, length - offset);
                    boolean[] active = CaptureService.stems;
                    for (int i = 0; i < count; i++) {
                        float value = 0;
                        for (int stem = 0; stem < 4; stem++) if (active[stem]) value += result.stems[stem * length + offset + i];
                        pcm[i] = (short)Math.max(-32768, Math.min(32767, Math.round(value * 32768)));
                    }
                    int written = track.write(pcm, 0, count, AudioTrack.WRITE_BLOCKING);
                    if (written <= 0) throw new IllegalStateException("Salida no disponible");
                    offset += written;
                    submittedFrames += written / 2;
                    long played = Integer.toUnsignedLong(track.getPlaybackHeadPosition());
                    if (played >= windowOutputStart) {
                        long withinWindow = Math.min(offset / 2L, played - windowOutputStart);
                        heardCaptureTime = result.firstMs() + withinWindow * 1000 / 48000;
                    }
                    AudioDeviceInfo device = track.getRoutedDevice();
                    CaptureService.route = device == null ? "Salida aún no informada" : "Escucha neuronal: " + device.getProductName();
                }
                playing = false;
            }
        } catch (InterruptedException ignored) {
        } catch (Throwable error) {
            if (!stopped) { failed = true; CaptureService.neuralStatus = "Falló la salida neuronal; fallback DSP"; }
        } finally {
            stopped = true;
            compute.interrupt();
            if (track != null) track.release();
        }
    }
    @Override public void close() {
        stopped = true;
        compute.interrupt();
        player.interrupt();
        input.clear(); output.clear();
    }
}
