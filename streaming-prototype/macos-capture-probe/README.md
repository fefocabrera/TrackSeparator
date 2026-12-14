# Prueba de captura selectiva de Spotify

Prototipo de consola para macOS que captura únicamente `com.spotify.client` y calcula el nivel RMS de los bloques recibidos por ScreenCaptureKit. Cada bloque se descarta después del cálculo; no tiene grabador ni salida de audio. La música original sigue sonando por la ruta actual.

## Ejecutar

Con Spotify reproduciendo, abrí Terminal y ejecutá:

```sh
cd ~/Projects/TrackSeparator
sh streaming-prototype/macos-capture-probe/run.sh
```

La prueba requiere macOS 14 o posterior y se compila para Mac Intel. Al iniciarla, macOS puede solicitar permiso de captura de audio/pantalla a la app que ejecuta el comando (normalmente Terminal); concedelo para medir Spotify. No se captura imagen ni micrófono. La prueba no silencia, redirige ni procesa la salida.

Para detenerla, presioná `Ctrl+C`. Cada línea incluye RMS, dBFS y cantidad de bloques de audio recibidos. El nivel debe variar mientras Spotify suena y el contador debe crecer. Si el contador crece pero el nivel sigue en cero, la línea también informa el formato o el motivo por el que no pudo medirlo. Con Live abierto, su audio y las entradas Focusrite no deberían modificar el nivel, y Spotify debe seguir sonando normalmente.

## Medir una inferencia de separación

Desde Terminal, con Spotify reproduciendo, ejecutá:

```sh
cd ~/Projects/TrackSeparator
sh streaming-prototype/macos-capture-probe/run.sh --infer-once 1.0 --gains 1 1 1 0
```

La primera carga de xumx-SliCQ/ONNX Runtime puede tardar decenas de segundos y ocupar unos 500 MB; se carga antes de empezar a capturar, mientras Spotify conserva su salida normal. Luego se captura PCM estéreo a 48 kHz en RAM, se remuestrea a 44.1 kHz y se ejecuta una inferencia en CPU. El resultado JSON informa el tiempo por etapa, RTF, RMS de entrada y remix, validez numérica y memoria. El modo `--infer-once` no reproduce el audio separado ni escribe muestras a disco.

Los cuatro valores de `--gains` siguen este orden: bajo, voz, otros, batería; `1` deja el stem, `0` lo omite. Por ejemplo, `1 1 1 0` calcula una mezcla sin batería. También podés probar `1 1 0 1` para omitir `otros` o usar `--infer-once 2.0` para contexto de dos segundos.

## Escuchar una muestra filtrada

Con Spotify reproduciendo música, ejecutá:

```sh
sh streaming-prototype/macos-capture-probe/run.sh --infer-listen 2.0 --gains 1 1 1 0
```

Cuando termine el cálculo, pausá Spotify al ver el aviso. La muestra filtrada se reproducirá sola cinco segundos después, una vez por la salida predeterminada del Mac, y se descarta de RAM al salir. Luego podés reanudar Spotify. No cambia dispositivo de salida, preferencias ni sesiones de Ableton; durante la muestra la salida actual se usa para reproducir esos dos segundos. Esta prueba confirma calidad audible de una ventana corta, no procesamiento continuo ni separación perfecta.

## Comparar los faders con el mismo fragmento

Para escuchar cuatro versiones del mismo fragmento (mezcla completa, sin batería, sin bajo y sin voz), ejecutá:

```sh
sh streaming-prototype/macos-capture-probe/run.sh --infer-compare 2.0
```

Al aparecer el aviso, pausá Spotify. Tras cinco segundos se reproducen las cuatro mezclas en orden, con una pausa breve entre cada una. El modelo se ejecuta una vez y los cuatro resultados se reconstruyen desde la misma captura en RAM, para que la comparación use el mismo contenido musical. No se guardan archivos. Esto sigue siendo una prueba puntual, no el VST ni procesamiento en vivo continuo.

El modo normal del medidor confirma que ScreenCaptureKit recibe bloques de Spotify. La prueba de escucha permite evaluar una ventana filtrada en la salida actual. Todavía queda comprobar procesamiento continuo y el reemplazo de la ruta original de Spotify sin afectar las entradas directas de Live.

## App beta independiente

La beta macOS se construye con:

```sh
cd ~/Projects/TrackSeparator
sh streaming-prototype/macos-capture-probe/build-beta-app.sh
```

El bundle se crea en `streaming-prototype/macos-capture-probe/output/SpotifyStemFilter.app`. La app muestra faders de bajo, voz, otros y batería, y permite elegir la salida de audio sin cambiar la salida predeterminada del sistema. La arquitectura no usa las entradas de Live: captura el proceso Spotify mediante un Core Audio Process Tap, procesa ventanas xumx-SliCQ de 2 s con 1 s de solapamiento y reproduce la mezcla por la salida seleccionada. La canción y los stems solo viven en memoria.

La primera carga del modelo puede llevar alrededor de 20–35 s; durante esa carga Spotify sigue sonando normal. Al iniciar la captura, macOS solicita permiso de grabación de audio del sistema. El tap silencia Spotify mientras está activo; detener la app o producirse un error destruye el tap para devolver Spotify a su salida original. La app requiere Spotify ejecutándose y captura en PCM Float32 estéreo a 48 kHz; si el formato no coincide, aborta y restaura la salida original.

El modelo ONNX (SHA-256 fijado) y su JSON de configuración se incluyen en `Contents/Resources/models` del bundle. La beta sigue usando el Python local de `stemgenrt/.venv-benchmark` y sus bibliotecas del entorno `stemgenrt/.runtime`, por lo que este paquete es para este checkout de desarrollo, no una distribución autónoma. La comprobación local volvió a cargar el modelo en 12.52 s. El protocolo se había verificado con una ventana sintética que devolvió los 768 000 bytes esperados y valores finitos; esto no prueba todavía la captura por Core Audio en esta app, la calidad musical, la continuidad sostenida ni la salida simultánea con Live. Esa validación manual queda pendiente. El VST no se reemplaza ni se modifica; Ableton mantiene su configuración actual.
