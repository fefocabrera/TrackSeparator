package com.trackseparator.probe;

import android.Manifest;
import android.app.Activity;
import android.app.AlertDialog;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.graphics.Color;
import android.graphics.Typeface;
import android.graphics.drawable.GradientDrawable;

import android.view.View;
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
    private TextView mixState;
    private TextView guidance;
    private Spinner language;
    private final Button[] stemButtons = new Button[StemMode.NAMES.length];
    private final View[] stemRows = new View[StemMode.NAMES.length];
    private Button modelChoice;
    private TextView modelStatus;
    private final java.util.concurrent.ExecutorService modelWorker = java.util.concurrent.Executors.newSingleThreadExecutor();
    private boolean modelPreparing;
    private boolean destroyed;
    private StemMode lastStemMode;
    private boolean requesting;
    private boolean syncingNeural;
    private boolean lastStemAvailable;
    private boolean[] lastStems;
    private boolean preferNeural = true;
    private static final int BG = 0xff151312, PANEL = 0xff211e1c,
            TEXT = 0xfff5f0ec, MUTED = 0xffbcb2ac, ACCENT = 0xffe3a171, BORDER = 0xff423a35;
    private static final String[] STEM_NAMES = StemMode.NAMES;
    private static final int[] STEM_ACCENTS = {0xffcd997b, 0xffe3a171, 0xffb8a298, 0xffd4895d, 0xffd6a287, 0xffc79172};
    private static final int OPEN_LRC = 3;
    private final Runnable refresh = new Runnable() {
        @Override public void run() {
            renderState();
            handler.postDelayed(this, 250);
        }
    };

    @Override public void onCreate(Bundle state) {
        super.onCreate(state);
        getWindow().setDecorFitsSystemWindows(false);
        getWindow().setStatusBarColor(BG);
        getWindow().setNavigationBarColor(BG);
        getWindow().getDecorView().setSystemUiVisibility(0);
        preferNeural = getPreferences(MODE_PRIVATE).getBoolean("neural", true);
        if (!CaptureService.running) {
            CaptureService.neuralEnabled = preferNeural && NeuralEngine.AVAILABLE;
            CaptureService.stemMode = getPreferences(MODE_PRIVATE).getBoolean("sixStems", false)
                    && BundledModel.sixPresent(this) ? StemMode.SIX : StemMode.FOUR;
            CaptureService.guideLanguage = getPreferences(MODE_PRIVATE).getString("language", null);
        }

        ScrollView scroll = new ScrollView(this);
        scroll.setFillViewport(true);
        scroll.setBackgroundColor(BG);
        scroll.setClipToPadding(false);
        scroll.setOnApplyWindowInsetsListener((v, insets) -> {
            android.graphics.Insets safe = insets.getInsets(android.view.WindowInsets.Type.systemBars());
            scroll.setPadding(safe.left + dp(16), safe.top + dp(12),
                    safe.right + dp(16), safe.bottom + dp(16));
            return insets;
        });
        LinearLayout layout = column();
        scroll.addView(layout, new ScrollView.LayoutParams(-1, -2));
        setContentView(scroll);
        scroll.requestApplyInsets();

        // Same dark studio-mixer hierarchy as the desktop application.
        TextView brand = label(layout, "▥  TRACK SEPARATOR", 13, ACCENT);
        brand.setTypeface(null, Typeface.BOLD);
        brand.setLetterSpacing(0.10f);
        label(layout, "Mezcla en vivo", 29, TEXT).setTypeface(null, Typeface.BOLD);

        LinearLayout capture = panel(layout);
        status = label(capture, "Listo para empezar", 18, TEXT);
        status.setTypeface(null, Typeface.BOLD);
        status.setAccessibilityLiveRegion(View.ACCESSIBILITY_LIVE_REGION_POLITE);
        guidance = label(capture, "", 14, MUTED);
        start = actionButton(capture, "Iniciar mezcla", true);
        start.setOnClickListener(v -> {
            if (CaptureService.running) {
                stopService(new Intent(this, CaptureService.class));
                return;
            }
            if (requesting || neural.busy() || modelPreparing) return;
            requesting = true;
            renderState();
            if (checkSelfPermission(Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED) {
                requestPermissions(new String[]{Manifest.permission.RECORD_AUDIO}, 1);
            } else openConsent();
        });
        label(capture, "Android puede mantener audible el original junto a la mezcla. Usá audio propio o autorizado.", 12, MUTED);

        LinearLayout mixer = panel(layout);
        section(mixer, "PISTAS");
        mixState = label(mixer, "", 13, MUTED);
        // The current engine supports mute/unmute rather than independent gain.
        // Four remains the default; extra controls appear only for the six-source model.
        int[] order = {1, 3, 0, 4, 5, 2};
        for (int index : order) {
            LinearLayout row = new LinearLayout(this);
            row.setOrientation(LinearLayout.HORIZONTAL);
            row.setGravity(Gravity.CENTER_VERTICAL);
            row.setPadding(dp(2), dp(5), 0, dp(5));
            View marker = new View(this);
            marker.setBackground(background(STEM_ACCENTS[index], 0, 3));
            row.addView(marker, new LinearLayout.LayoutParams(dp(4), dp(32)));
            TextView name = new TextView(this);
            name.setText(STEM_NAMES[index]);
            name.setTextColor(TEXT);
            name.setTextSize(17);
            name.setTypeface(null, Typeface.BOLD);
            name.setPadding(dp(12), 0, dp(8), 0);
            row.addView(name, new LinearLayout.LayoutParams(0, -2, 1));
            Button toggle = new Button(this);
            toggle.setAllCaps(false);
            toggle.setTextSize(14);
            toggle.setMinHeight(dp(48));
            toggle.setMinimumHeight(dp(48));
            toggle.setPadding(dp(12), 0, dp(12), 0);
            toggle.setOnClickListener(v -> {
                boolean[] next = CaptureService.stems.clone();
                next[index] = !next[index];
                CaptureService.stems = next;
                renderStems();
            });
            stemButtons[index] = toggle;
            stemRows[index] = row;
            row.addView(toggle, new LinearLayout.LayoutParams(dp(116), dp(48)));
            mixer.addView(row, new LinearLayout.LayoutParams(-1, -2));
        }
        Button reset = actionButton(mixer, "Restaurar pistas", false);
        reset.setOnClickListener(v -> {
            CaptureService.stems = StemMode.allActive();
            renderStems();
        });

        LinearLayout guide = panel(layout);
        section(guide, "LETRA Y ACORDES");
        chord = label(guide, "—", 30, ACCENT);
        chord.setTypeface(null, Typeface.BOLD);
        label(guide, "Acorde estimado", 12, MUTED);
        songHeading = label(guide, "", 14, ACCENT);
        previousLyric = label(guide, "", 15, MUTED);
        lyrics = label(guide, "", 18, TEXT);
        lyrics.setTypeface(null, Typeface.BOLD);
        nextLyric = label(guide, "", 15, MUTED);
        followingLyric = label(guide, "", 15, MUTED);
        addLanguage(guide);

        Button more = actionButton(layout, "Ajustes y diagnóstico ▾", false);
        LinearLayout advanced = panel(layout);
        advanced.setVisibility(View.GONE);
        more.setOnClickListener(v -> {
            boolean expanded = advanced.getVisibility() != View.VISIBLE;
            advanced.setVisibility(expanded ? View.VISIBLE : View.GONE);
            more.setText(expanded ? "Ajustes y diagnóstico ▴" : "Ajustes y diagnóstico ▾");
        });
        section(advanced, "MOTOR DE AUDIO");
        route = label(advanced, CaptureService.route, 14, MUTED);
        neuralInfo = label(advanced, CaptureService.neuralStatus, 14, ACCENT);
        useNeural = new Switch(this);
        useNeural.setText("Separación neuronal (experimental)");
        useNeural.setTextColor(TEXT);
        useNeural.setMinHeight(dp(48));
        useNeural.setEnabled(NeuralEngine.AVAILABLE);
        useNeural.setChecked(CaptureService.neuralEnabled);
        useNeural.setOnCheckedChangeListener((v, checked) -> {
            if (syncingNeural) return;
            preferNeural = checked;
            getPreferences(MODE_PRIVATE).edit().putBoolean("neural", checked).apply();
            CaptureService.neuralEnabled = checked;
            if (checked && CaptureService.stemMode == StemMode.FOUR) BundledModel.prepareInBackground(this);
            if (CaptureService.running) CaptureService.monitor = checked || CaptureService.mode != LiveMix.DIRECT;
            renderStems();
        });
        advanced.addView(useNeural);
        modelChoice = actionButton(advanced, "", false);
        modelChoice.setOnClickListener(v -> chooseModel());
        modelStatus = label(advanced, "", 12, MUTED);
        modelStatus.setText("Cuatro pistas es el modo original. Seis añade guitarra y piano.");
        Spinner windows = new Spinner(this);
        windows.setAdapter(new ArrayAdapter<>(this, android.R.layout.simple_spinner_dropdown_item,
                new String[]{"Ventana 2 s", "Ventana 4 s", "Ventana 6 s"}));
        windows.setSelection((CaptureService.neuralSeconds - 2) / 2);
        windows.setOnItemSelectedListener(new AdapterView.OnItemSelectedListener() {
            public void onNothingSelected(AdapterView<?> parent) {}
            public void onItemSelected(AdapterView<?> parent, View view, int position, long id) {
                CaptureService.neuralSeconds = 2 + position * 2;
            }
        });
        advanced.addView(windows);
        label(advanced, "Los cambios de ventana se aplican al reiniciar la mezcla.", 12, MUTED);
        addMixControls(advanced);
        Switch monitor = new Switch(this);
        monitor.setText("Escuchar mezcla DSP");
        monitor.setTextColor(TEXT);
        monitor.setMinHeight(dp(48));
        monitor.setChecked(CaptureService.monitor && !CaptureService.neuralEnabled);
        monitor.setOnCheckedChangeListener((v, checked) -> {
            if (!CaptureService.neuralEnabled) CaptureService.monitor = checked;
        });
        advanced.addView(monitor);
        section(advanced, "LETRA");
        addLyricControls(advanced);
        section(advanced, "PRUEBAS LOCALES");
        neural = new NeuralPreview(this, advanced);
        if (CaptureService.neuralEnabled && CaptureService.stemMode == StemMode.FOUR)
            BundledModel.prepareInBackground(this);
        renderState();
    }

    private void renderState() {
        boolean running = CaptureService.running;
        boolean detected = "Audio detectado".equals(CaptureService.status);
        boolean neuralSelected = CaptureService.neuralEnabled && NeuralEngine.AVAILABLE;
        updateText(status, StudioState.captureText(requesting, running, detected, CaptureService.status));
        status.setTextColor(detected ? ACCENT : TEXT);
        updateText(guidance, requesting ? "Aceptá el permiso de captura de Android." : running
                ? (detected ? "Ajustá las pistas mientras se reproduce el audio."
                : "Reproducí una fuente que permita la captura. Si no hay señal, probá otra fuente autorizada.")
                : "Iniciá la mezcla y reproducí audio en una app compatible.");
        updateText(start, running ? "Detener mezcla" : requesting ? "Conectando…" : "Iniciar mezcla");
        start.setEnabled(running || (!requesting && !neural.busy() && !modelPreparing && !"Iniciando captura…".equals(CaptureService.status)));
        updateText(modelChoice, "Modelo: " + CaptureService.stemMode.title + " · Cambiar");
        modelChoice.setEnabled(NeuralEngine.AVAILABLE && !modelSelectionBusy() && !neural.busy());
        updateText(mixState, StudioState.mixText(neuralSelected, running, CaptureService.monitor,
                CaptureService.neuralStatus));
        if (useNeural.isChecked() != neuralSelected) {
            syncingNeural = true;
            useNeural.setChecked(neuralSelected);
            syncingNeural = false;
        }
        updateText(route, CaptureService.route);
        updateText(neuralInfo, CaptureService.neuralStatus + "\n" + CaptureService.neuralDelay);
        updateText(chord, CaptureService.chord);
        TimedLyrics.ContextLines context = CaptureService.lyricContext;
        String line = context.current().isEmpty() ? CaptureService.lyrics : context.current();
        showLyric(songHeading, CaptureService.songHeading);
        showLyric(previousLyric, context.previous());
        showLyric(nextLyric, context.next());
        showLyric(followingLyric, context.following());
        String emptyGuide = CaptureService.localLyrics != null
                ? "Letra cargada. Marcá el inicio desde Ajustes."
                : CaptureService.guideLanguage != null
                ? "Esperando transcripción del audio."
                : "Elegí el idioma para transcribir.";
        updateText(lyrics, line.isBlank() ? emptyGuide : line);
        language.setEnabled(!running);
        renderStems();
    }

    private void updateText(TextView view, String value) {
        if (!value.contentEquals(view.getText())) view.setText(value);
    }

    private void renderStems() {
        boolean available = CaptureService.neuralEnabled && NeuralEngine.AVAILABLE;
        StemMode mode = CaptureService.stemMode;
        boolean[] snapshot = CaptureService.stems;
        if (lastStemMode == mode && lastStemAvailable == available && java.util.Arrays.equals(lastStems, snapshot)) return;
        lastStemMode = mode;
        lastStemAvailable = available;
        lastStems = snapshot.clone();
        for (int index = 0; index < stemButtons.length; index++) {
            Button button = stemButtons[index];
            if (button == null) continue;
            stemRows[index].setVisibility(index < mode.count ? View.VISIBLE : View.GONE);
            boolean active = snapshot[index];
            button.setText(active ? "Activa" : "Silenciada");
            button.setEnabled(available);
            button.setTextColor(active ? BG : MUTED);
            button.setBackground(background(active ? STEM_ACCENTS[index] : BG, BORDER, 8));
            button.setContentDescription(STEM_NAMES[index] + (active ? ", activa. Silenciar" : ", silenciada. Activar"));
        }
    }

    boolean modelSelectionBusy() {
        return modelPreparing || requesting || CaptureService.running
                || "Iniciando captura…".equals(CaptureService.status);
    }

    private void chooseModel() {
        if (modelSelectionBusy() || neural.busy() || !NeuralEngine.AVAILABLE) return;
        if (CaptureService.stemMode == StemMode.SIX) {
            applyStemMode(StemMode.FOUR);
            modelStatus.setText("Cuatro pistas: motor original restaurado.");
            return;
        }
        new AlertDialog.Builder(this)
                .setTitle("Activar seis pistas")
                .setMessage("Guitarra y piano se separan de Otros. Se descargan solo los pesos del modelo (74 MB) una vez, se comprueba su integridad y se guardan en el teléfono. El audio se sigue procesando localmente. Podés volver al modo de cuatro pistas cuando quieras.")
                .setNegativeButton("Cancelar", null)
                .setPositiveButton("Preparar modelo", (dialog, which) -> prepareSix())
                .show();
    }

    private void prepareSix() {
        if (modelSelectionBusy() || neural.busy() || destroyed) return;
        modelPreparing = true;
        modelStatus.setText("Preparando y verificando pesos de seis pistas…");
        renderState();
        modelWorker.submit(() -> {
            String error = null;
            try { BundledModel.installSix(getApplicationContext()); }
            catch (Exception failed) { error = "No se pudo preparar el modelo. Revisá conexión/espacio y reintentá."; }
            String failure = error;
            runOnUiThread(() -> {
                if (destroyed || isFinishing()) return;
                modelPreparing = false;
                if (failure == null) {
                    applyStemMode(StemMode.SIX);
                    modelStatus.setText("Seis pistas listas. Guitarra y piano independientes.");
                } else {
                    modelStatus.setText(failure + " Se mantiene el modo original.");
                }
                renderState();
            });
        });
    }

    private void applyStemMode(StemMode mode) {
        CaptureService.stemMode = mode;
        CaptureService.stems = StemMode.allActive();
        getPreferences(MODE_PRIVATE).edit().putBoolean("sixStems", mode == StemMode.SIX).apply();
        renderState();
    }

    private void addLanguage(LinearLayout layout) {
        language = new Spinner(this);
        language.setAdapter(new ArrayAdapter<>(this, android.R.layout.simple_spinner_dropdown_item,
                new String[]{"Letra: desactivada", "Letra: español", "Letra: inglés"}));
        language.setSelection("es".equals(CaptureService.guideLanguage) ? 1
                : "en".equals(CaptureService.guideLanguage) ? 2 : 0);
        language.setMinimumHeight(dp(48));
        language.setOnItemSelectedListener(new AdapterView.OnItemSelectedListener() {
            @Override public void onNothingSelected(AdapterView<?> parent) {}
            @Override public void onItemSelected(AdapterView<?> parent, View view, int position, long id) {
                if (CaptureService.running) return;
                CaptureService.guideLanguage = position == 1 ? "es" : position == 2 ? "en" : null;
                getPreferences(MODE_PRIVATE).edit().putString("language", CaptureService.guideLanguage).apply();
            }
        });
        layout.addView(language);
    }

    private int dp(int value) { return Math.round(value * getResources().getDisplayMetrics().density); }

    private LinearLayout column() {
        LinearLayout result = new LinearLayout(this);
        result.setOrientation(LinearLayout.VERTICAL);
        return result;
    }

    private GradientDrawable background(int fill, int stroke, int radius) {
        GradientDrawable shape = new GradientDrawable();
        shape.setColor(fill);
        shape.setCornerRadius(dp(radius));
        if (stroke != 0) shape.setStroke(dp(1), stroke);
        return shape;
    }

    private LinearLayout panel(LinearLayout parent) {
        LinearLayout group = column();
        group.setBackground(background(PANEL, BORDER, 12));
        group.setPadding(dp(16), dp(14), dp(16), dp(12));
        LinearLayout.LayoutParams params = new LinearLayout.LayoutParams(-1, -2);
        params.bottomMargin = dp(12);
        parent.addView(group, params);
        return group;
    }

    private void section(LinearLayout parent, String title) {
        TextView header = label(parent, title, 13, ACCENT);
        header.setTypeface(null, Typeface.BOLD);
        header.setLetterSpacing(0.08f);
        header.setAccessibilityHeading(true);
    }

    private Button actionButton(LinearLayout parent, String title, boolean primary) {
        Button button = new Button(this);
        button.setText(title);
        button.setAllCaps(false);
        button.setTextSize(16);
        button.setTypeface(null, Typeface.BOLD);
        button.setTextColor(primary ? BG : TEXT);
        button.setMinimumHeight(dp(48));
        button.setPadding(dp(12), dp(10), dp(12), dp(10));
        button.setBackground(background(primary ? ACCENT : PANEL, primary ? 0 : BORDER, 9));
        LinearLayout.LayoutParams params = new LinearLayout.LayoutParams(-1, -2);
        params.bottomMargin = dp(8);
        parent.addView(button, params);
        return button;
    }
    private void addLyricControls(LinearLayout layout) {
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
        view.setPadding(0, 0, 0, dp(8));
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
            else { requesting = false; CaptureService.status = "Permiso de audio no concedido"; renderState(); }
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
        requesting = false;
        if (result != RESULT_OK || data == null) {
            CaptureService.status = "Captura no autorizada";
            return;
        }
        CaptureService.neuralEnabled = preferNeural && NeuralEngine.AVAILABLE;
        CaptureService.monitor = CaptureService.neuralEnabled || CaptureService.mode != LiveMix.DIRECT;
        CaptureService.status = "Iniciando captura…";
        CaptureService.neuralStatus = "Preparando HTDemucs · " + CaptureService.stemMode.title + "…";
        Intent service = new Intent(this, CaptureService.class).putExtra("consent", data);
        try {
            startForegroundService(service);
            handler.postDelayed(() -> {
                if (!CaptureService.running && "Iniciando captura…".equals(CaptureService.status))
                    CaptureService.status = "No se pudo iniciar. Volvé a intentarlo.";
            }, 8000);
        } catch (RuntimeException error) {
            CaptureService.status = "No se pudo iniciar (" + error.getClass().getSimpleName() + ")";
        }
    }

    @Override protected void onDestroy() {
        destroyed = true;
        modelWorker.shutdownNow();
        neural.close();
        super.onDestroy();
    }
    @Override protected void onStart() { super.onStart(); handler.post(refresh); }
    @Override protected void onStop() { handler.removeCallbacks(refresh); super.onStop(); }
}
