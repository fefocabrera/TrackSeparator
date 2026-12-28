package com.trackseparator.probe;

import android.Manifest;
import android.app.Activity;
import android.app.AlertDialog;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.graphics.Color;
import android.media.projection.MediaProjectionManager;
import android.os.Bundle;
import android.view.Gravity;
import android.widget.Button;
import android.widget.EditText;
import android.widget.LinearLayout;
import android.widget.ArrayAdapter;
import android.widget.AdapterView;
import android.widget.ScrollView;
import android.widget.SeekBar;
import android.widget.Spinner;
import android.widget.Switch;
import android.widget.TextView;

public final class ProbeActivity extends Activity {
    private final android.os.Handler handler = new android.os.Handler(android.os.Looper.getMainLooper());
    private TextView status;
    private TextView route;
    private TextView neuralInfo;
    private Switch useNeural;
    private NeuralPreview neural;
    private TextView chord;
    private TextView lyrics;
    private TextView previousLyric, nextLyric, followingLyric;
    private TextView songHeading;
    private Button start;
    private static final int OPEN_LRC = 3;
    private final Runnable refresh = new Runnable() {
        @Override public void run() {
            status.setText(CaptureService.status);
            route.setText(CaptureService.route);
            neuralInfo.setText(CaptureService.neuralStatus + "\n" + CaptureService.neuralDelay);
            if (useNeural.isChecked() != CaptureService.neuralEnabled) useNeural.setChecked(CaptureService.neuralEnabled);
            chord.setText("Acorde estimado  " + CaptureService.chord);
            TimedLyrics.ContextLines context = CaptureService.lyricContext;
            showLyric(previousLyric, context.previous());
            showLyric(lyrics, context.current().isEmpty() ? CaptureService.lyrics : context.current());
            showLyric(nextLyric, context.next());
            showLyric(followingLyric, context.following());
            songHeading.setText(CaptureService.songHeading);
            start.setEnabled(!CaptureService.running && !neural.busy());
            handler.postDelayed(this, 250);
        }
    };

    @Override public void onCreate(Bundle state) {
        super.onCreate(state);
        getWindow().setDecorFitsSystemWindows(false);
        LinearLayout layout = new LinearLayout(this);
        layout.setOrientation(LinearLayout.VERTICAL);
        layout.setGravity(Gravity.CENTER_VERTICAL);
        layout.setBackgroundColor(0xff151312);
        layout.setOnApplyWindowInsetsListener((v, insets) -> {
            android.graphics.Insets safe = insets.getInsets(android.view.WindowInsets.Type.systemBars());
            int gutter = Math.round(24 * getResources().getDisplayMetrics().density);
            v.setPadding(safe.left + gutter, safe.top + gutter, safe.right + gutter, safe.bottom + gutter);
            return insets;
        });
        ScrollView scroll = new ScrollView(this);
        scroll.setFillViewport(true);
        scroll.addView(layout);
        setContentView(scroll);
        label(layout, "LIVE TRACK SEPARATOR", 14, 0xffe3a171);
        label(layout, "Audio en vivo", 32, Color.WHITE);
        label(layout, "Captura audio permitido de otras apps. Si activás la escucha, Android puede reproducir a la vez el original y la mezcla.", 16, 0xffd6cbc6);
        status = label(layout, CaptureService.status, 20, 0xffe3a171);
        status.setAccessibilityLiveRegion(android.view.View.ACCESSIBILITY_LIVE_REGION_POLITE);
        chord = label(layout, "Acorde estimado  —", 20, Color.WHITE);
        songHeading = label(layout, "", 14, 0xffe3a171);
        previousLyric = label(layout, "", 15, 0xffa99d97);
        lyrics = label(layout, "", 18, Color.WHITE);
        lyrics.setTypeface(null, android.graphics.Typeface.BOLD);
        nextLyric = label(layout, "", 15, 0xffd6cbc6);
        followingLyric = label(layout, "", 15, 0xffd6cbc6);
        Switch monitor = new Switch(this);
        monitor.setText("Escuchar mezcla de prueba");
        monitor.setChecked(CaptureService.monitor);
        monitor.setOnCheckedChangeListener((view, enabled) -> CaptureService.monitor = enabled);
        layout.addView(monitor);
        route = label(layout, CaptureService.route, 14, 0xffd6cbc6);
        neuralInfo = label(layout, CaptureService.neuralStatus, 14, 0xffe3a171);
        useNeural = new Switch(this);
        useNeural.setText("HTDemucs en vivo (experimental; puede haber cortes)");
        useNeural.setEnabled(NeuralEngine.AVAILABLE);
        useNeural.setChecked(CaptureService.neuralEnabled);
        useNeural.setOnCheckedChangeListener((v, checked) -> {
            CaptureService.neuralEnabled = checked;
            if (checked && NeuralEngine.AVAILABLE) BundledModel.prepareInBackground(this);
        });
        layout.addView(useNeural);
        Spinner windows = new Spinner(this);
        windows.setAdapter(new ArrayAdapter<>(this, android.R.layout.simple_spinner_dropdown_item, new String[]{"Ventana 2 s", "Ventana 4 s", "Ventana 6 s"}));
        windows.setSelection((CaptureService.neuralSeconds - 2) / 2);
        windows.setOnItemSelectedListener(new AdapterView.OnItemSelectedListener() {
            public void onNothingSelected(AdapterView<?> parent) {}
            public void onItemSelected(AdapterView<?> parent, android.view.View view, int position, long id) {
                CaptureService.neuralSeconds = 2 + position * 2;
            }
        });
        layout.addView(windows);
        label(layout, "Ventana se aplica al iniciar modo neuronal. No elimina audio original.", 14, 0xffd6cbc6);
        String[] names = {"Bajo", "Voz", "Otros", "Batería"};
        for (int i = 0; i < 4; i++) {
            int index = i;
            android.widget.CheckBox check = new android.widget.CheckBox(this);
            check.setText(names[i]);
            check.setChecked(CaptureService.stems[i]);
            check.setOnCheckedChangeListener((view, checked) -> {
                boolean[] next = CaptureService.stems.clone();
                next[index] = checked;
                CaptureService.stems = next;
            });
            layout.addView(check);
        }
        addMixControls(layout);
        addLyricControls(layout);
        neural = new NeuralPreview(this, layout);
        start = new Button(this);
        start.setText("Iniciar captura");
        start.setOnClickListener(v -> {
            if (checkSelfPermission(Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED) {
                requestPermissions(new String[]{Manifest.permission.RECORD_AUDIO}, 1);
            } else openConsent();
        });
        layout.addView(start);
        Button stop = new Button(this);
        stop.setText("Detener");
        stop.setOnClickListener(v -> stopService(new Intent(this, CaptureService.class)));
        layout.addView(stop);
    }

    private void addLyricControls(LinearLayout layout) {
        Spinner language = new Spinner(this);
        language.setAdapter(new ArrayAdapter<>(this, android.R.layout.simple_spinner_dropdown_item,
                new String[]{"Transcripción desactivada", "Transcribir en español", "Transcribir en inglés"}));
        language.setSelection("es".equals(CaptureService.guideLanguage) ? 1
                : "en".equals(CaptureService.guideLanguage) ? 2 : 0);
        language.setOnItemSelectedListener(new AdapterView.OnItemSelectedListener() {
            @Override public void onNothingSelected(AdapterView<?> parent) {}
            @Override public void onItemSelected(AdapterView<?> parent, android.view.View view,
                                                 int position, long id) {
                CaptureService.guideLanguage = position == 1 ? "es" : position == 2 ? "en" : null;
            }
        });
        layout.addView(language);
        Button load = new Button(this);
        load.setText("Elegir letra LRC");
        load.setOnClickListener(v -> startActivityForResult(new Intent(Intent.ACTION_OPEN_DOCUMENT)
                .addCategory(Intent.CATEGORY_OPENABLE).setType("text/*"), OPEN_LRC));
        layout.addView(load);
        Button sync = new Button(this);
        sync.setText("Marcar inicio de la canción");
        sync.setOnClickListener(v -> CaptureService.resetLyricClock = true);
        layout.addView(sync);
        LinearLayout offsets = new LinearLayout(this);
        for (int seconds : new int[]{-1, 1}) {
            Button step = new Button(this);
            step.setText(seconds < 0 ? "Letra −1 s" : "Letra +1 s");
            step.setOnClickListener(v -> CaptureService.lyricOffset += seconds);
            offsets.addView(step);
        }
        layout.addView(offsets);
        Button catalog = new Button(this);
        catalog.setText("Catálogo autorizado");
        catalog.setOnClickListener(v -> configureCatalog());
        layout.addView(catalog);
    }

    private void configureCatalog() {
        String saved = getSharedPreferences("guide", MODE_PRIVATE).getString("endpoint", "");
        EditText address = new EditText(this);
        address.setSingleLine();
        address.setHint("URL HTTPS del proveedor");
        address.setText(saved == null || saved.isBlank() ? "https://lrclib.net/api/search" : saved);
        new AlertDialog.Builder(this).setTitle("Letra por metadatos")
                .setMessage("Con acceso a notificaciones, TrackSeparator consulta solo el título y artista "
                        + "de la sesión. Usá el catálogo para letras que estés autorizado a mostrar.")
                .setView(address)
                .setPositiveButton("Guardar y autorizar", (dialog, which) -> {
                    String endpoint = address.getText().toString().strip();
                    try {
                        new LyricCatalog(this, endpoint);
                        getSharedPreferences("guide", MODE_PRIVATE).edit().putString("endpoint", endpoint).apply();
                        CaptureService.localLyrics = null;
                        startActivity(new Intent(android.provider.Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS));
                    } catch (IllegalArgumentException error) {
                        CaptureService.status = "Ingresá una URL HTTPS sin parámetros.";
                    }
                })
                .setNeutralButton("Desactivar", (dialog, which) ->
                        getSharedPreferences("guide", MODE_PRIVATE).edit().remove("endpoint").apply())
                .setNegativeButton("Cancelar", null).show();
    }

    private void addMixControls(LinearLayout layout) {
        Spinner selector = new Spinner(this);
        selector.setAdapter(new ArrayAdapter<>(this, android.R.layout.simple_spinner_dropdown_item,
                new String[]{"Audio directo", "DSP: centro y laterales", "DSP: graves, medios y agudos"}));
        layout.addView(selector);
        TextView[] labels = new TextView[3];
        SeekBar[] controls = new SeekBar[3];
        for (int index = 0; index < controls.length; index++) {
            labels[index] = label(layout, "", 16, Color.WHITE);
            SeekBar slider = new SeekBar(this);
            slider.setMax(100);
            slider.setProgress(100);
            controls[index] = slider;
            layout.addView(slider);
        }
        CaptureService.Gains saved = CaptureService.gains;
        controls[0].setProgress(Math.round(saved.first() * 100));
        controls[1].setProgress(Math.round(saved.second() * 100));
        controls[2].setProgress(Math.round(saved.third() * 100));
        for (SeekBar slider : controls) {
            slider.setOnSeekBarChangeListener(new SeekBar.OnSeekBarChangeListener() {
                @Override public void onStartTrackingTouch(SeekBar bar) {}
                @Override public void onStopTrackingTouch(SeekBar bar) {}
                @Override public void onProgressChanged(SeekBar bar, int progress, boolean fromUser) {
                    CaptureService.gains = new CaptureService.Gains(controls[0].getProgress() / 100f,
                            controls[1].getProgress() / 100f, controls[2].getProgress() / 100f);
                }
            });
        }
        selector.setSelection(CaptureService.mode);
        selector.setOnItemSelectedListener(new AdapterView.OnItemSelectedListener() {
            @Override public void onNothingSelected(AdapterView<?> parent) {}
            @Override public void onItemSelected(AdapterView<?> parent, android.view.View view,
                                                 int mode, long id) {
                String[] names = switch (mode) {
                    case LiveMix.STEREO -> new String[]{"Centro", "Laterales"};
                    case LiveMix.BANDS -> new String[]{"Graves", "Medios", "Agudos"};
                    default -> new String[0];
                };
                for (int index = 0; index < controls.length; index++) {
                    int visibility = index < names.length ? android.view.View.VISIBLE : android.view.View.GONE;
                    labels[index].setVisibility(visibility);
                    controls[index].setVisibility(visibility);
                    if (index < names.length) labels[index].setText(names[index]);
                }
                if (CaptureService.mode != mode) {
                    for (SeekBar control : controls) control.setProgress(100);
                    CaptureService.mode = mode;
                }
            }
        });
    }

    private void showLyric(TextView view, String text) {
        view.setText(text);
        view.setVisibility(text.isEmpty() ? android.view.View.GONE : android.view.View.VISIBLE);
    }

    private TextView label(LinearLayout layout, String text, int sp, int color) {
        TextView view = new TextView(this);
        view.setText(text);
        view.setTextColor(color);
        view.setTextSize(sp);
        view.setPadding(0, 0, 0, 18);
        layout.addView(view);
        return view;
    }

    private void openConsent() {
        MediaProjectionManager manager = getSystemService(MediaProjectionManager.class);
        startActivityForResult(manager.createScreenCaptureIntent(), 2);
    }

    @Override public void onRequestPermissionsResult(int request, String[] permissions, int[] grants) {
        super.onRequestPermissionsResult(request, permissions, grants);
        if (request == 1) {
            if (grants.length != 0 && grants[0] == PackageManager.PERMISSION_GRANTED) openConsent();
            else CaptureService.status = "Permiso de audio no concedido";
        }
    }

    @Override protected void onActivityResult(int request, int result, Intent data) {
        super.onActivityResult(request, result, data);
        if (neural.onResult(request, result, data)) return;
        if (request == OPEN_LRC) {
            if (result == RESULT_OK && data != null && data.getData() != null) {
                try (var input = getContentResolver().openInputStream(data.getData())) {
                    if (input == null) throw new java.io.IOException();
                    CaptureService.localLyrics = new TimedLyrics(new String(
                            input.readNBytes(256 * 1024), java.nio.charset.StandardCharsets.UTF_8));
                    CaptureService.lyricOffset = 0;
                    CaptureService.resetLyricClock = true;
                    lyrics.setText("Letra cargada. Marcá el inicio al empezar la canción.");
                } catch (java.io.IOException | IllegalArgumentException error) {
                    lyrics.setText("No se pudo leer la letra LRC.");
                }
            }
            return;
        }
        if (request != 2) return;
        if (result != RESULT_OK || data == null) {
            CaptureService.status = "Captura no autorizada";
            return;
        }
        Intent service = new Intent(this, CaptureService.class).putExtra("consent", data);
        startForegroundService(service);
    }

    @Override protected void onDestroy() { neural.close(); super.onDestroy(); }
    @Override protected void onStart() { super.onStart(); handler.post(refresh); }
    @Override protected void onStop() { handler.removeCallbacks(refresh); super.onStop(); }
}
