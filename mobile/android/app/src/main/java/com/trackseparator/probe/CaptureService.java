package com.trackseparator.probe;

import android.app.*;
import android.content.Intent;
import android.content.pm.ServiceInfo;
import android.media.*;
import android.media.projection.*;
import android.os.*;

public final class CaptureService extends Service {
    static volatile String status = "Captura detenida";
    static volatile boolean running;
    private volatile boolean stopRequested;
    private MediaProjection projection;
    private AudioRecord recorder;

    @Override public IBinder onBind(Intent intent) { return null; }

    @Override public int onStartCommand(Intent intent, int flags, int startId) {
        if (running) return START_NOT_STICKY;
        Intent consent = intent == null ? null : intent.getParcelableExtra("consent", Intent.class);
        if (consent == null) { stopSelf(); return START_NOT_STICKY; }
        NotificationManager notifications = getSystemService(NotificationManager.class);
        notifications.createNotificationChannel(new NotificationChannel("capture", "Prueba de audio", NotificationManager.IMPORTANCE_LOW));
        PendingIntent open = PendingIntent.getActivity(this, 0, new Intent(this, ProbeActivity.class),
                PendingIntent.FLAG_IMMUTABLE | PendingIntent.FLAG_UPDATE_CURRENT);
        Notification notification = new Notification.Builder(this, "capture")
                .setContentTitle("Track Separator: captura activa")
                .setContentText("Tocá para volver y detener la captura")
                .setContentIntent(open).setOngoing(true).setSmallIcon(android.R.drawable.ic_btn_speak_now).build();
        try {
            startForeground(1, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION);
            projection = getSystemService(MediaProjectionManager.class).getMediaProjection(Activity.RESULT_OK, consent);
            if (projection == null) throw new IllegalStateException("No hay sesión de captura");
            projection.registerCallback(new MediaProjection.Callback() {
                @Override public void onStop() { stopSelf(); }
            }, new Handler(Looper.getMainLooper()));
            AudioPlaybackCaptureConfiguration capture = new AudioPlaybackCaptureConfiguration.Builder(projection)
                    .addMatchingUsage(AudioAttributes.USAGE_MEDIA)
                    .addMatchingUsage(AudioAttributes.USAGE_GAME)
                    .addMatchingUsage(AudioAttributes.USAGE_UNKNOWN).build();
            int rate = 48000, mask = AudioFormat.CHANNEL_IN_STEREO, encoding = AudioFormat.ENCODING_PCM_16BIT;
            int minimum = AudioRecord.getMinBufferSize(rate, mask, encoding);
            if (minimum <= 0) throw new IllegalStateException("Formato no disponible");
            AudioFormat format = new AudioFormat.Builder().setEncoding(encoding).setChannelMask(mask).setSampleRate(rate).build();
            recorder = new AudioRecord.Builder().setAudioFormat(format).setBufferSizeInBytes(Math.max(minimum, 8192))
                    .setAudioPlaybackCaptureConfig(capture).build();
            if (recorder.getState() != AudioRecord.STATE_INITIALIZED) throw new IllegalStateException("Captura no disponible");
            recorder.startRecording();
            if (recorder.getRecordingState() != AudioRecord.RECORDSTATE_RECORDING) throw new IllegalStateException("No se inició la captura");
            running = true;
            status = "Escuchando… esperando audio permitido";
            final AudioRecord source = recorder;
            new Thread(() -> read(source), "playback-pcm").start();
        } catch (RuntimeException e) {
            status = "No se pudo iniciar la captura (" + e.getClass().getSimpleName() + ")";
            stopSelf();
        }
        return START_NOT_STICKY;
    }

    private void read(AudioRecord source) {
        short[] samples = new short[4096];
        long lastSignal = -1;
        while (!stopRequested) {
            int count = source.read(samples, 0, samples.length, AudioRecord.READ_BLOCKING);
            if (stopRequested) return;
            if (count < 0) {
                status = "Error de captura (" + count + ")";
                stopSelf();
                return;
            }
            for (int i = 0; i < count; i++) {
                if (Math.abs((int) samples[i]) > 32) {
                    lastSignal = SystemClock.elapsedRealtime();
                    break;
                }
            }
            status = lastSignal >= 0 && SystemClock.elapsedRealtime() - lastSignal < 1250
                    ? "Audio detectado" : "Escuchando… sin señal";
        }
    }

    @Override public void onDestroy() {
        stopRequested = true;
        running = false;
        if (recorder != null) {
            try { recorder.stop(); } catch (IllegalStateException ignored) {}
            recorder.release();
        }
        if (projection != null) projection.stop();
        if (!status.startsWith("Error") && !status.startsWith("No se pudo")) status = "Captura detenida";
        stopForeground(STOP_FOREGROUND_REMOVE);
        super.onDestroy();
    }
}
