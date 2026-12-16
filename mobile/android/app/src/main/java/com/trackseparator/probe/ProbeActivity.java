package com.trackseparator.probe;

import android.Manifest;
import android.app.Activity;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.graphics.Color;
import android.media.projection.MediaProjectionManager;
import android.os.Bundle;
import android.view.Gravity;
import android.widget.Button;
import android.widget.LinearLayout;
import android.widget.TextView;

public final class ProbeActivity extends Activity {
    private final android.os.Handler handler = new android.os.Handler(android.os.Looper.getMainLooper());
    private TextView status;
    private Button start;
    private final Runnable refresh = new Runnable() {
        @Override public void run() {
            status.setText(CaptureService.status);
            start.setEnabled(!CaptureService.running);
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
        setContentView(layout);
        label(layout, "TRACK SEPARATOR", 14, 0xffe3a171);
        label(layout, "Prueba de audio", 32, Color.WHITE);
        label(layout, "Mide el audio que otras apps permiten capturar. No usa el micrófono, no guarda ni envía audio y no reemplaza el sonido original.", 16, 0xffd6cbc6);
        status = label(layout, CaptureService.status, 20, 0xffe3a171);
        status.setAccessibilityLiveRegion(android.view.View.ACCESSIBILITY_LIVE_REGION_POLITE);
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
        if (request != 2) return;
        if (result != RESULT_OK || data == null) {
            CaptureService.status = "Captura no autorizada";
            return;
        }
        Intent service = new Intent(this, CaptureService.class).putExtra("consent", data);
        startForegroundService(service);
    }

    @Override protected void onStart() { super.onStart(); handler.post(refresh); }
    @Override protected void onStop() { handler.removeCallbacks(refresh); super.onStop(); }
}
