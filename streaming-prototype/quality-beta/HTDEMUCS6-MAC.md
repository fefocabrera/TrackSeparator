# HTDemucs de seis pistas en macOS (experimental)

El modo **HTDemucs · 6 pistas (experimental)** añade faders para guitarra y
piano, además de bajo, voz, otros y batería. Se elige antes de iniciar, no
sustituye los cuatro modos anteriores. La interfaz inicial continúa en
Fluido refinado; esos modos conservan su motor, pesos, ventanas y mezcla.

El modo nuevo usa exclusivamente el modelo HTDemucs 6s de seis fuentes;
no intenta obtener guitarra/piano de la salida "otros" de cuatro fuentes.
La guía de letra/acordes recibe la mezcla de entrada y una estimación
mono de voz independiente de los faders. "Otros" absorbe el pequeño
residuo de reconstrucción del modelo. Las seis ganancias a 100% mantienen
la mezcla original; a 0% silencian el resultado.

La separación local acepta solamente señal PCM disponible por la captura
ya autorizada: no cambia las fuentes, los permisos, ni el enrutamiento,
no descarga canciones y no almacena audio capturado. Usar con audio
propio o autorizado. Las seis pistas tienen ventanas de 7,5 s y dos
bloques de preparación de salida, sin solapamiento. La demora es mayor
y podrían existir artefactos entre bloques; la calidad de guitarra/piano
es experimental (Demucs advierte que piano tiene menor calidad).
Al iniciar, el worker carga el modelo y ejecuta una comprobación de
velocidad con dos tonos generados antes de activar la captura con mute.
Si no alcanza tiempo real, no abre la captura. Se detiene y restaura
la salida original si el worker falla o se atrasa sostenidamente.
El usuario puede volver a cualquiera de los modos de cuatro pistas.

## Paquete opcional y verificación

El modelo utilizado es el checkpoint oficial Meta `htdemucs_6s`
`5c90dfd2-34c22ccb.th`, re-encodificado sin cambiar la arquitectura por
el distribuidor del runtime stems.cpp. La [licencia MIT y los pesos
GGUF](https://huggingface.co/thepatch/htdemucs-GGUF/tree/2108da44a1102a16b96046977fd4c079435a072c)
provienen de la revisión fijada `2108da44a1102a16b96046977fd4c079435a072c`.
El archivo de 74.318.816 bytes `htdemucs_6s-27M-v1.0-F16.gguf` tiene
SHA-256 `37f766646feb272ab022d83f054f0d395f7326915b3edd72535adb7c432aba13`.
Se verifica también el archivo de licencia y aviso de atribución.

Para generar el DMG Intel con las seis pistas **incluidas**, desde un
checkout con las dependencias locales normales preparadas:

```sh
TRACKSEPARATOR_INCLUDE_SIX=1 sh streaming-prototype/quality-beta/package-internal-dmg.sh
```

Esto obtiene los pesos y atribución solo durante la compilación; sigue
sin requerir red en ejecución. La compilación estándar
(`TRACKSEPARATOR_INCLUDE_SIX=auto`, valor por defecto) incluye seis
pistas solo si los tres archivos ya están en caché y verificados; no
necesita red nueva. Con `TRACKSEPARATOR_INCLUDE_SIX=0` se omite el
modelo adicional. Sin los pesos, el modo queda deshabilitado en la
interfaz y los cuatro modos anteriores siguen utilizables. No se cambia
la versión ni se empaqueta/publica un DMG desde un sistema sin macOS.

El empaquetador prueba el worker opcional con audio sintético cuando
incluye el modelo. También se puede ejecutar el test directamente:

```sh
python3 streaming-prototype/quality-beta/smoke_htdemucs6.py \
    /ruta/htdemucs_sample_worker /ruta/libstems.dylib /ruta/htdemucs_6s-27M-v1.0-F16.gguf
```

Comprueba el protocolo de seis ganancias, paso unitario exacto,
silencio, mute total, respuesta diferente de guitarra/piano, guía
vocal independiente y salida finita. No comprueba calidad perceptual
ni el rendimiento real de la Mac: el macOS y el dispositivo físico
todavía requieren compilación y prueba de aceptación.
