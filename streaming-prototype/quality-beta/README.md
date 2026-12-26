# Live Track Separator 3.0 Beta

## Captura y apps incluidas

Core Audio crea un process tap con una lista positiva que contiene el proceso de Spotify y, si Core Audio lo expone, el proceso principal de Safari (`com.apple.Safari`). El tap no es global ni recibe audio del dispositivo de entrada. Ableton, la guitarra, el micrófono, el piano y la batería quedan fuera. La salida filtrada puede ser la misma interfaz que usa Ableton, pero eso no incorpora Live al tap.

La implementación usa la API de Apple `initStereoMixdownOfProcesses` con los objetos de proceso permitidos. Si Safari produce el audio de YouTube desde un proceso auxiliar de WebKit y no desde el proceso principal, ese audio podría no quedar capturado. Si sí queda capturado, también entrará cualquier otro sonido generado por Safari: el tap no distingue pestañas. La app y el log muestran los procesos que Core Audio aceptó. Apple describe este inicializador como una mezcla de las salidas de los procesos indicados ([Core Audio taps](https://developer.apple.com/documentation/coreaudio/capturing-system-audio-with-core-audio-taps), [`CATapDescription`](https://developer.apple.com/documentation/coreaudio/catapdescription/initstereomixdownofprocesses%3A)).

## Trancazos y oscilación de volumen

El perfil intermedio espera a tener dos bloques procesados antes de iniciar reproducción, para dejar un bloque de salida de margen. Su solapamiento conserva la transición lineal.

En modo fluido, las ventanas XUMX consecutivas contienen una estimación duplicada del mismo segundo. La transición ahora estima su correlación y compensa el nivel del fundido, porque la curva de potencia constante podía subir el volumen cuando ambas estimaciones eran parecidas. El modelo, el avance de 1 s y los stems no cambian; el ajuste actúa solo en el tramo solapado. El log registra esa correlación por bloque para comparar estabilidad.

La app escribe diagnósticos sin PCM ni stems en `~/Library/Logs/SpotifyStemFilter/SpotifyStemFilter.log`, con rotación al superar 1 MB. Incluye modo, carga del modelo, duración/RTF de cada ventana, retraso de planificación, RMS/pico por bloque, cola de captura, pérdidas y errores. La escritura va por una cola de baja prioridad para no bloquear el audio. Dejar corriendo una canción y revisar el log permite distinguir carga de inferencia, picos de salida y pérdidas del tap.

## Perfiles

| Perfil | Ventana | Salida por inferencia |
|---|---:|---:|
| Fluido | XUMX 2 s | 1 s |
| Intermedio | XUMX 4 s | 2 s |
| HT híbrido | HTDemucs 7,5 s + XUMX 8,5 s | 16 s |

El intermedio es el perfil predeterminado. La medición sintética previa de 4 s tardó 0,59 s; eso muestra margen de cálculo, no valida por sí mismo la calidad en canciones.

## Uso y privacidad

1. Abrí Spotify y reproducí música.
2. Elegí una salida y perfil; reducí los stems deseados.
3. Presioná **Iniciar filtro continuo**. El audio original de Spotify queda silenciado mientras el tap está activo.
4. Presioná **Detener** para restaurar Spotify.

El PCM y los stems permanecen en memoria y no se guardan. Los logs guardan únicamente medidas y errores, nunca audio.

## Componentes

- XUMX-SliCQ v2 ONNX y HTDemucs F16 GGUF.
- Inferencia C++ mediante [stems.cpp](https://github.com/betweentwomidnights/stems.cpp).
- Pesos HTDemucs de [Demucs](https://github.com/facebookresearch/demucs).
## Catálogo sincronizado y ShazamKit

Elegí una letra LRC autorizada desde la guía o definí `TRACKSEPARATOR_LYRICS_URL=https://lrclib.net/api/search` en el entorno al lanzar la app. La consulta por metadatos usa título y artista de Spotify si autorizás el acceso de automatización. Con `TRACKSEPARATOR_SHAZAM=1`, la guía usa ShazamKit cuando faltan metadatos. Para probar el catálogo de Shazam, habilitá la capacidad en el App ID de Apple y firmá con tu identidad y permisos correspondientes mediante `TRACKSEPARATOR_SIGN_IDENTITY` y `TRACKSEPARATOR_ENTITLEMENTS`. El modo local admite letra y acordes sin esas credenciales.
