package com.trackseparator.probe;

public final class StudioStateCheck {
    public static void main(String[] args) {
        check(StudioState.captureText(true, false, false, "x").startsWith("Esperando"));
        check(StudioState.captureText(false, false, false, "Captura detenida").startsWith("Listo"));
        check(StudioState.captureText(false, true, true, "x").equals("Audio detectado"));
        check(StudioState.captureText(false, false, false, "Error de captura").equals("Error de captura"));
        check(StudioState.mixText(false, true, false, "x").startsWith("Sin salida"));
        check(StudioState.mixText(false, true, true, "x").contains("no separa"));
        check(StudioState.mixText(true, true, true, "Preparando").startsWith("Preparando"));
        check(StudioState.mixText(true, true, true, "HTDemucs experimental").contains("en vivo"));
        check(StudioState.mixText(true, false, false, "").contains("lista"));
        System.out.println("StudioState: 9 checks passed");
    }
    private static void check(boolean ok) { if (!ok) throw new AssertionError("Studio state mismatch"); }
}