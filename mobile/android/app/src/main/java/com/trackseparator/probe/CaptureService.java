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
    static volatile boolean monitor;
    static volatile boolean neuralEnabled;
    static volatile int neuralSeconds = 4;
    static volatile StemMode stemMode = StemMode.FOUR;
    static volatile boolean[] stems = StemMode.allActive();
    static volatile String neuralStatus = "DSP (no neuronal)";
    static volatile String neuralDelay = "";
    static volatile String route = "Sin salida activa";
    static volatile String chord = "—";
    static volatile String lyrics = "";
    static volatile TimedLyrics.ContextLines lyricContext = TimedLyrics.ContextLines.EMPTY;
    static volatile String songHeading = "";
    static volatile TimedLyrics localLyrics;
    static volatile double lyricOffset;
    static volatile boolean resetLyricClock;
    static volatile String guideLanguage;
    private LyricCatalog catalog;
    private java.util.concurrent.ScheduledExecutorService lookup;
    static volatile int mode = LiveMix.DIRECT;
    record Gains(float first, float second, float third) {}
    static volatile Gains gains = new Gains(1, 1, 1);
    private volatile boolean stopRequested;
    private MediaProjection projection;
    private AudioRecord recorder;

    @Override public IBinder onBind(Intent intent) { return null; }

    @Override public int onStartCommand(Intent intent, int flags, int startId) {
        if (running) return START_NOT_STICKY;
        Intent consent = intent == null ? null : intent.getParcelableExtra("consent", Intent.class);
        if (consent == null) { stopSelf(); return START_NOT_STICKY; }
        NotificationManager notifications = getSystemService(NotificationManager.class);
        notifications.createNotificationChannel(new NotificationChannel("capture", "Audio en vivo", NotificationManager.IMPORTANCE_LOW));
        PendingIntent open = PendingIntent.getActivity(this, 0, new Intent(this, ProbeActivity.class),
                PendingIntent.FLAG_IMMUTABLE | PendingIntent.FLAG_UPDATE_CURRENT);
        Notification notification = new Notification.Builder(this, "capture")
                .setContentTitle("Live Track Separator: captura activa")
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
                    .excludeUid(android.os.Process.myUid()).build();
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
            startCatalog();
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
        android.os.Process.setThreadPriority(android.os.Process.THREAD_PRIORITY_AUDIO);
        LiveMix mix = new LiveMix();
        LiveChords chords = new LiveChords();
        short[] samples = new short[4096];
        long lastSignal = -1;
        AudioTrack output = null;
        NeuralLive neural = null;
        StemMode selectedStemMode = stemMode;
        String language = guideLanguage;
        NativeGuide transcription = language == null ? null : new NativeGuide(this, language);
        long captureFrames = 0;
        try {
            while (!stopRequested) {
                if (neural != null && neural.failed) {
                    neuralEnabled = false;
                    monitor = false;
                }
                if (neural != null && neural.closing() && neural.finished()) {
                    neuralStatus = neural.failed ? "HTDemucs falló; salida filtrada detenida" : "DSP (no neuronal)";
                    neuralDelay = "";
                    neural = null;
                }
                boolean neuralMode = monitor && neuralEnabled && NeuralEngine.AVAILABLE;
                if (neuralMode && neural == null) neural = new NeuralLive(this, neuralSeconds, selectedStemMode);
                if (!neuralMode && neural != null) {
                    neural.close();
                    if (neural.finished()) {
                        neural = null;
                        neuralStatus = "DSP (no neuronal)";
                        neuralDelay = "";
                    }
                }
                if (neural != null && output != null) { output.release(); output = null; }
                if (monitor && neural == null && output == null) {
                    output = createOutput();
                    output.play();
                } else if (!monitor && output != null) {
                    output.release();
                    output = null;
                }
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
                chord = chords.accept(samples, count);
                captureFrames += count / 2;
                if (resetLyricClock) {
                    captureFrames = 0;
                    resetLyricClock = false;
                }
                TimedLyrics reference = localLyrics;
                LyricCatalog.Clock clock = catalog == null ? null : catalog.clock;
                LyricCatalog.Song detected = catalog == null ? null : catalog.detected;
                songHeading = detected == null ? "" : detected.title() + " — " + detected.artist();
                if (clock != null && clock.song().equals(detected)) {
                    int seconds = (int)Math.max(0, clock.seconds() +
                            (SystemClock.elapsedRealtime() - clock.capturedAt()) * clock.speed() / 1000);
                    songHeading += String.format(java.util.Locale.ROOT, "  ·  %02d:%02d", seconds / 60, seconds % 60);
                }
                if (transcription != null)
                    transcription.accept(samples, count);
                long now = SystemClock.elapsedRealtime();
                long heardAt = neural != null ? neural.heardCaptureTime : now;
                double localPosition = captureFrames / 48000.0 + lyricOffset - (now - heardAt) / 1000.0;
                if (clock != null && transcription != null)
                    for (var phrase : transcription.phrases)
                        clock.lyrics().observe(phrase.capturedAt(), clock.at(phrase.capturedAt()), phrase.text());
                lyricContext = heardAt <= 0 ? TimedLyrics.ContextLines.EMPTY
                        : reference != null ? reference.contextAt(localPosition)
                        : clock != null ? clock.lyrics().contextAt(clock.at(heardAt))
                        : TimedLyrics.ContextLines.EMPTY;
                lyrics = reference != null || clock != null ? ""
                        : transcription == null ? "" : transcription.text;
                if (neuralMode && neural != null && !neural.closing() && count > 0) {
                    neural.accept(samples, count);
                } else if (output != null && count > 0) {
                    Gains levels = gains;
                    mix.process(samples, count, mode, levels.first(), levels.second(), levels.third());
                    int written = output.write(samples, 0, count, AudioTrack.WRITE_BLOCKING);
                    if (written < 0) throw new IllegalStateException("Salida de audio no disponible");
                    AudioDeviceInfo device = output.getRoutedDevice();
                    route = device == null ? "Android aún no informa la salida" : "Escucha: " + device.getProductName();
                } else if (neural == null) {
                    route = "Sin salida activa";
                }
            }
        } catch (RuntimeException error) {
            if (!stopRequested) {
                status = "Error de audio (" + error.getMessage() + ")";
                stopSelf();
            }
        } finally {
            if (neural != null) neural.close();
            if (transcription != null) transcription.close();
            if (output != null) output.release();
            route = "Sin salida activa";
        }
    }

    private void startCatalog() {
        String endpoint = getSharedPreferences("guide", MODE_PRIVATE).getString("endpoint", "");
        if (endpoint == null || endpoint.isBlank() || localLyrics != null) return;
        try {
            catalog = new LyricCatalog(this, endpoint);
            lookup = java.util.concurrent.Executors.newSingleThreadScheduledExecutor();
            lookup.scheduleWithFixedDelay(catalog::update, 0, 2, java.util.concurrent.TimeUnit.SECONDS);
        } catch (IllegalArgumentException ignored) {}
    }

    static AudioTrack createOutput() {
        int minimum = AudioTrack.getMinBufferSize(48000, AudioFormat.CHANNEL_OUT_STEREO,
                AudioFormat.ENCODING_PCM_16BIT);
        if (minimum <= 0) throw new IllegalStateException("Formato de salida no disponible");
        return new AudioTrack.Builder()
                .setAudioAttributes(new AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_MEDIA)
                        .setAllowedCapturePolicy(AudioAttributes.ALLOW_CAPTURE_BY_NONE).build())
                .setAudioFormat(new AudioFormat.Builder().setSampleRate(48000)
                        .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                        .setChannelMask(AudioFormat.CHANNEL_OUT_STEREO).build())
                .setBufferSizeInBytes(Math.max(minimum, 16384))
                .setTransferMode(AudioTrack.MODE_STREAM).build();
    }

    @Override public void onDestroy() {
        stopRequested = true;
        running = false;
        if (lookup != null) lookup.shutdownNow();
        chord = "—";
        lyrics = "";
        lyricContext = TimedLyrics.ContextLines.EMPTY;
        songHeading = "";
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
