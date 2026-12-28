# Live Track Separator para Windows

Beta para Windows 11 x64 con los cuatro modos de separación originales, un modo experimental opcional de seis pistas y los motores de letra y acordes de macOS.

## Preparación

1. Instalá [Python 3.12 x64](https://www.python.org/downloads/windows/) con el lanzador `py`.
2. Instalá [VB-CABLE](https://vb-audio.com/Cable/) desde el sitio del fabricante. Windows pide autorización para instalar el controlador. Reiniciá si el instalador lo indica.
3. Ejecutá **Live-Track-Separator-Windows-…-Setup.exe** y después abrí **Live Track Separator** desde el menú Inicio. El instalador incluye los modelos. La primera vez se instalan las dependencias de Python y se necesita Internet.
4. Después del reinicio, abrí **Configuración → Sistema → Sonido** y comprobá que la salida predeterminada sea la que usabas antes de instalar el controlador. Si Windows eligió **CABLE Input**, volvé a seleccionar tu salida habitual, por ejemplo **Headphones (Realtek)**.

## Filtrar YouTube en Google Chrome o Spotify

1. Reproducí audio en YouTube con **Google Chrome** o en **Spotify** para que el programa aparezca en **Configuración → Sistema → Sonido → Mezclador de volumen**.
2. La app detecta la sesión de audio y cambia **Output device** (Salida) de Chrome o Spotify a **CABLE Input (VB-Audio Virtual Cable)**. La salida se aplica a todas las pestañas de Chrome. Si el programa tarda en adoptar la ruta, pausá y reanudá la reproducción.
3. En el filtro, poné **Cable virtual** en **CABLE Output (VB-Audio Virtual Cable)** y **Salida física** en **Headphones (Realtek)** si usás esos auriculares. Pulsá **Iniciar filtro** y ajustá los instrumentos. El búfer inicial predeterminado es de 2 segundos de audio ya procesado, más el tiempo de captura y cálculo.

Mantené la monitorización de Windows de **CABLE Output** desactivada para evitar escuchar la señal directa junto a la filtrada. Ableton puede seguir usando su dispositivo y su configuración habituales.

## Modos de separación

Elegí el **Modo** con el filtro detenido.

| Modo | Modelo y procesamiento |
| --- | --- |
| Fluido | XUMX-SliCQ v2 con ventana de 2 s y avance de 1 s |
| Intermedio | XUMX-SliCQ v2 con ventana de 4 s y avance de 2 s |
| Fluido refinado | XUMX-SliCQ v2 combinado con Open-Unmix HQ |
| HT híbrido | HTDemucs y XUMX-SliCQ v2 en ciclos de 16 s. Permite ajustar la mezcla entre modelos y necesita más tiempo de arranque |
| HTDemucs · 6 pistas (experimental) | HTDemucs 6s nativo, ventanas de 7,5 s. Agrega controles independientes de guitarra y piano. Usa el motor y los pesos MIT incluidos; no cambia los cuatro modos anteriores. |

El modo **Fluido** sigue siendo el predeterminado. Usá audio propio o que tengas autorizado para procesar; estos modelos trabajan localmente y no descargan canciones. Para probar seis pistas, elegí el modo nuevo con el filtro detenido, iniciá y ajustá las dos pistas adicionales. En seis pistas, «Otros» es el resto de la mezcla, no incluye deliberadamente guitarra ni piano. La voz estimada sigue disponible para la guía aunque su fader esté en cero. El modelo de seis fuentes no garantiza aislamiento perfecto (especialmente piano) y puede tener cortes si el equipo no logra procesar cada ventana a tiempo. No se mezclan dos modelos en este modo. El búfer inicial es de al menos una ventana de 7,5 s más cálculo, y los cambios de fader se aplican a los próximos bloques. Si falta el motor/modelo o falla el procesamiento, detené y elegí Fluido. No se reemplaza automáticamente el audio con una separación de cuatro pistas que ignore los faders nuevos.

## Letra y acordes

Con el filtro detenido, **Elegir letra LRC** permite usar como referencia una letra sincronizada que tengas autorizada. La guía alinea la referencia con palabras que reconoce en el audio y conserva la detección de acordes. Para otra canción, quitá la referencia o elegí la que corresponda.

Para conectar un catálogo autorizado, configurá `TRACKSEPARATOR_LYRICS_URL` antes de iniciar la app. Se consulta por HTTPS usando únicamente `title` y `artist` de una sesión activa que Windows exponga. El catálogo debe responder un JSON con esos mismos campos y `lrc`. La guía usa esa referencia cuando Whisper confirma la coincidencia. En macOS, esta integración toma los datos de Spotify si el sistema permite el acceso de automatización.

**Consultar catálogo** habilita LRCLIB en Windows cuando no hay otro catálogo configurado. Usá el catálogo para letras que tengas autorización para mostrar. Si querés reconocer canciones cuando falta el título o artista, configurá `TRACKSEPARATOR_AUDD_TOKEN` y `TRACKSEPARATOR_AUDD_REQUEST_LIMIT` antes de abrir la app. El límite predeterminado es cero. Cada intento se registra antes de enviarse en el contador persistente de esta instalación, incluidos los intentos fallidos. El límite configurado se aplica al total de intentos y admite hasta 300. AudD recibe un fragmento de audio de hasta ocho segundos únicamente cuando está configurado y queda cuota. El contador local no cubre consumos con el mismo token fuera de TrackSeparator.

Elegí el **Búfer inicial** antes de activar **Letra y acordes**. Están disponibles 0, 1, 2, 3, 4 y 10 segundos. Con la guía activa se reservan al menos 4 segundos de audio procesado. **10 s** usa más contexto para Whisper y DeepChroma. HT híbrido arranca con un ciclo de 16 segundos. Seis pistas trabaja en ventanas de 7,5 segundos; la guía puede demorar más.

El acorde figura encima de la letra. La guía resalta la palabra según la hora de salida del audio y desplaza la vista para mostrar la línea anterior, la actual y las próximas disponibles. Si desplazás la vista a mano, **Volver al momento actual** reactiva el seguimiento. Al detener el filtro se guarda la guía en **Documentos → TrackSeparator → Guías**. Podés reabrirla desde **Guías guardadas…**.

Whisper Base Q5_1 analiza la voz aislada y DeepChroma con CRF estima los acordes de la mezcla. El análisis es local y la transcripción de canciones es aproximada.

## Volver al audio normal

Dejá marcada **Escuchar audio directo con el filtro detenido** para oír Chrome mientras la app está abierta. **Iniciar filtro** cambia al audio procesado y **Detener** vuelve al audio directo. Podés abrir el mezclador desde el botón **Mezclador de Windows**.

Al cerrar normalmente, TrackSeparator restaura las salidas anteriores de Chrome y Spotify. Si ya estaban asignados manualmente a **CABLE Input**, vuelven a **Default**. Si cerraste la app a la fuerza, volvé a abrirla para que recupere las rutas guardadas o elegí **Default** en el mezclador para recuperar el audio de inmediato.

Si también se quedan sin sonido otras aplicaciones, revisá en **Sistema → Sonido** que la salida predeterminada siga siendo tu dispositivo habitual. La app incluye estos pasos en **Cómo configurar el audio**.

Si al conectar un dispositivo nuevo no aparece en la lista, cerrá la app y abrila de nuevo para que WASAPI vuelva a enumerar los dispositivos.

## Verificación en la PC

- Reproducí Spotify y bajá **Batería** o **Voz**. Debe cambiar una sola mezcla, emitida por la salida física elegida.
- Tocá en Ableton y verificá que su sonido continúe directo mientras cambiás los controles del filtro.
- Pausá y reanudá la canción, y después deten el filtro. Si hay cortes, anotá la salida elegida y el mensaje de estado.

## Armar el ZIP de Windows

Usá los pesos XUMX y Open-Unmix del paquete de Mac y el archivo `htdemucs-42M-v1.0-F16.gguf` en la raíz del directorio de modelos. Extraé el [runtime stems.cpp v0.1.10 para Windows x64](https://github.com/betweentwomidnights/stems.cpp/releases/tag/v0.1.10) y compilá el worker compartido en ese directorio. Desde la raíz del repo, con Zig 0.15.2 y Python 3.12 disponibles:

```powershell
python windows/prepare_six_model.py --models $models --licenses "$models/six-licenses"
zig c++ -target x86_64-windows-gnu -std=c++17 -O2 -I $runtime streaming-prototype/quality-beta/htdemucs_sample_worker.cpp -o "$runtime/htdemucs_sample_worker.exe"
python windows/smoke_six_worker.py --worker "$runtime/htdemucs_sample_worker.exe" --library "$runtime/stems.dll" --models $models
cmake -S windows/guide -B windows/output/guide -DWHISPER_SOURCE="$whisperSource"
cmake --build windows/output/guide --config Release
python windows/package.py --models $models --ht-runtime $runtime --guide-runtime $guideRuntime --madmom-source $madmomSource
powershell -File windows/build-installer.ps1 -Iscc $iscc
```

La preparación del modelo descarga exclusivamente pesos y atribución MIT de una revisión fija de [htdemucs-GGUF](https://huggingface.co/thepatch/htdemucs-GGUF/tree/2108da44a1102a16b96046977fd4c079435a072c), y verifica SHA-256. No descarga canciones ni incorpora dependencias nuevas para el modo predeterminado. El smoke test usa exclusivamente tonos generados, comprueba formato, mezcla unitaria, voz de guía y silencio con todos los controles en cero. En el instalador se incluyen los pesos, pero solo se cargan cuando se selecciona el modo de seis pistas.

Usá las [revisiones compartidas](../README.md) de whisper.cpp y madmom-infer. En `$guideRuntime` poné `guide_voice.exe` y la licencia de whisper.cpp. En `$models` incluí `ggml-base-q5_1.bin` y en `$models/guide` incluí `chroma_dnn.pkl`, `chords_dccrf.pkl` y su licencia. Los pesos DeepChroma provienen del [repositorio de modelos de madmom](https://github.com/CPJKU/madmom_models).

`$iscc` es la ruta de `ISCC.exe` de Inno Setup 6. El instalador se compila desde el ZIP de la misma versión y queda en `windows/output`.
