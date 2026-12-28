package com.trackseparator.probe;

/** User-facing states: never present direct or DSP playback as isolated instrument tracks. */
final class StudioState {
    private StudioState() {}

    static String captureText(boolean requesting, boolean running, boolean detected, String status) {
        if (requesting) return "Esperando autorización…";
        if (running) return detected ? "Audio detectado" : "Esperando audio permitido…";
        return "Captura detenida".equals(status) ? "Listo para empezar" : status;
    }

    static String mixText(boolean neural, boolean running, boolean monitor, String detail) {
        if (!neural) return running && !monitor
                ? "Sin salida filtrada · revisá Ajustes"
                : "Filtro DSP · no separa instrumentos";
        if (!running) return "Separación neuronal lista";
        if (!monitor) return "Escucha desactivada";
        if (detail.startsWith("HTDemucs experimental")) return "Separación neuronal en vivo";
        return "Preparando separación neuronal…";
    }
}