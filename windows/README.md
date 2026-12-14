# Spotify Stem Filter para Windows

Beta para Windows 11 x64 con los cuatro modos de separación y los motores de letra y acordes de macOS.

## Preparación

1. Instalá [Python 3.12 x64](https://www.python.org/downloads/windows/) con el lanzador `py`.
2. Instalá [VB-CABLE](https://vb-audio.com/Cable/) desde el sitio del fabricante. Windows pide autorización para instalar el controlador. Reiniciá si el instalador lo indica.
3. Ejecutá **Spotify-Stem-Filter-Windows-…-Setup.exe** y después abrí **Spotify Stem Filter** desde el menú Inicio. Si preferís la versión portátil, extraé el ZIP y ejecutá **Start.cmd**. Ambos paquetes incluyen los modelos. La primera vez se instalan las dependencias de Python y se necesita Internet.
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

## Letra y acordes

Antes de pulsar **Iniciar filtro**, elegí **Español** o **English** en **Letra y acordes**. La guía analiza la voz separada con Whisper Base Q5_1 y estima los acordes de la mezcla con madmom DeepChroma y CRF, igual que en Mac. El análisis es local y necesita algunos segundos de contexto. La transcripción de canciones es aproximada.

## Volver al audio normal

Dejá marcada **Escuchar audio directo con el filtro detenido** para oír Chrome mientras la app está abierta. **Iniciar filtro** cambia al audio procesado y **Detener** vuelve al audio directo. Podés abrir el mezclador desde el botón **Abrir mezclador de Windows**.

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
zig c++ -target x86_64-windows-gnu -std=c++17 -O2 -I $runtime streaming-prototype/quality-beta/htdemucs_sample_worker.cpp -o "$runtime/htdemucs_sample_worker.exe"
cmake -S windows/guide -B windows/output/guide -DWHISPER_SOURCE="$whisperSource"
cmake --build windows/output/guide --config Release
python windows/package.py --models $models --ht-runtime $runtime --guide-runtime $guideRuntime --madmom-source $madmomSource
powershell -File windows/build-installer.ps1 -Iscc $iscc
```

Usá las [revisiones compartidas](../README.md) de whisper.cpp y madmom-infer. En `$guideRuntime` poné `guide_voice.exe` y la licencia de whisper.cpp. En `$models` incluí `ggml-base-q5_1.bin` y en `$models/guide` incluí `chroma_dnn.pkl`, `chords_dccrf.pkl` y su licencia. Los pesos DeepChroma provienen del [repositorio de modelos de madmom](https://github.com/CPJKU/madmom_models).

`$iscc` es la ruta de `ISCC.exe` de Inno Setup 6. El instalador se compila desde el ZIP de la misma versión y queda en `windows/output`.
