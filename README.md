# Live Track Separator

Prototipo para evaluar separación local y en vivo de stems en macOS, usando StemKit y StemgenRT como referencias. El alcance inicial aceptado es mezclar cuatro salidas con faders: voz, bajo, batería y `otros`; guitarra independiente queda para una iteración posterior.

## Modo opcional HTDemucs de seis pistas (experimental)

El selector de modelo de macOS, Windows y Android incorpora guitarra y piano independientes. Los modos existentes de cuatro pistas siguen siendo los predeterminados; el modelo adicional nunca se carga sin seleccionarlo. En Android se obtienen únicamente los pesos verificados del modelo al activarlo; en escritorio se pueden incluir durante el empaquetado. iOS conserva la prueba de captura y añade un motor PCM de seis pistas independiente: no dispone aún de reemplazo exclusivo del audio de Spotify/YouTube.

Ver [criterios de validación](docs/OPTIONAL-SIX-STEMS.md), [macOS](streaming-prototype/quality-beta/HTDEMUCS6-MAC.md), [Windows](windows/README.md), [Android](mobile/android/README.md) e [iOS](mobile/ios/StemEngine/README.md). Las pruebas sintéticas en Linux verifican inferencia, formato y controles; cada dispositivo real todavía requiere pruebas de rendimiento, calidad y salida.

## Estado

Prototipo de viabilidad. Se creó una primera app beta independiente en `streaming-prototype/macos-capture-probe/output/SpotifyStemFilter.app`, con faders de bajo, voz, otros y batería, selección de salida, captura por Core Audio Process Tap y worker xumx-SliCQ persistente. El bundle compila y su protocolo devolvió una ventana sintética completa y finita. Falta validar captura real con permiso de macOS, separación perceptual, salida continua y uso simultáneo con Ableton. La app trabaja fuera de Live; no cambia sus preferencias ni sus entradas. Ver la guía de uso en `streaming-prototype/macos-capture-probe/README.md`.

## Entorno de referencia

- MacBook Pro 15,1, Intel Core i7 de 6 núcleos, 16 GB RAM.
- macOS 15.8.2; GPU Radeon Pro 555X (4 GB) e Intel UHD 630.
- Python 3.9.6; entorno local `.venv`.
- StemKit clonado en `stemkit/`; Demucs 4.0.1 y PyTorch 2.2.2 para Intel.

## Ejecutar el benchmark

```bash
python3 -m venv .venv
.venv/bin/python -m pip install -r streaming-prototype/requirements.txt
TORCH_HOME=.cache/torch .venv/bin/python streaming-prototype/benchmark.py --device cpu --window 8 --hop 4 --iterations 4
```

La primera ejecución descarga el checkpoint oficial `htdemucs_6s` (incluye guitarra y piano) en la caché local de Torch. El benchmark informa el tiempo de carga por separado, tiempo por ventana, factor de tiempo real (RTF = inferencia / duración nueva procesada), memoria máxima observada y un veredicto de capacidad de cómputo. Usa audio sintético, por lo que no evalúa calidad perceptual.

## Resultado de viabilidad

En el Mac de referencia, `htdemucs_6s` con ventanas de 8 s, salto de 8 s y 4 hilos tardó 11.29 s y 11.70 s por ventana (RTF mediano 1.44; memoria máxima 1.13 GB). RTF mayor que 1 significa que esta adaptación simple se atrasa respecto de Spotify y no puede sostener reproducción continua. Con salto de 4 s, RTF fue 2.84. PyTorch usó CPU; la GPU AMD no aceleró esta prueba. Por tanto StemKit tal como está no es viable en tiempo real en este portátil con ventanas solapadas.

La captura selectiva sí está confirmada con OBS: Spotify se captura por separado y Ableton puede excluirse de esa fuente. La ruta puntual de salida procesada ya se oyó; faltan evaluar la separación y los artefactos, sostener el procesamiento continuo y medir la latencia de ruta.

## Segunda prueba: StemgenRT

Se midió StemgenRT en streaming con audio sintético: una sesión ONNX alcanzó RTF 2.09 y el modo de tres trabajadores concurrentes RTF 2.16. Ambos incumplen el plazo de 2.90 ms para cada bloque de 128 muestras; no sostienen tiempo real en este Mac. La memoria máxima fue aproximadamente 95 MB. El modelo solo separa batería, bajo y voz del residuo, no guitarra.

La prueba utilizó ONNX Runtime 1.23.2 (última rueda disponible para Intel macOS), ya que el proyecto fija 1.26.0, versión que no está disponible para esta plataforma en PyPI. Python 3.12.10 y el modelo se mantienen en un entorno local aislado bajo `stemgenrt/` e ignorado por Git. Ver [`RESEARCH-REALTIME-MODELS.md`](RESEARCH-REALTIME-MODELS.md) y los scripts `streaming-prototype/benchmark_stemgenrt*.py` para métricas, límites y comandos.

Se midieron además variantes de grafo: la fusión FP32 mejoró RTF a 1.90 y una candidata INT8 selectiva a 1.64; ambas siguen por encima de 1. Core ML CPU+GPU dio RTF 4.73–4.95 por el reparto del grafo en muchos segmentos. El fader UI no debe tratarse aún como funcional: ningún motor probado sostiene audio en vivo en esta Mac y la candidata cuantizada tampoco tiene calidad validada. Ver [`TrackSeparator-PLAN.md`](TrackSeparator-PLAN.md) para el siguiente paso y [`RESEARCH-REALTIME-MODELS.md`](RESEARCH-REALTIME-MODELS.md) para los datos completos.

También apareció una alternativa directa: zplane PEEL STEMS 2 ofrece los cuatro controles del MVP y declara 378 ms de latencia en Mac Intel a 48 kHz. Requiere un host como Ableton y no separa guitarra de `otros`. Ya está configurado el agregado “Quicktime input with Scarlett”: BlackHole en canales 1–16, Scarlett en 17–18, reloj BlackHole, corrección de desviación en Scarlett. El ruteo previsto es salida macOS → BlackHole → pista Ableton con PEEL → master por canales 17/18 a Scarlett, con los instrumentos en otras pistas. El instalador oficial de demo descargado no pasó la verificación de firma, así que no se ejecutó. Además hay que probar si la latencia afecta demasiado el toque: Ableton puede compensarla retrasando otras pistas o reducir la latencia del monitoreo a costa de perder sincronía.

## Investigación posterior

La memoria no es el bloqueo: un paper reciente ejecuta cuatro stems en un DSP con 2 MB SRAM, aunque usa un runtime hecho a mano y no separa guitarra. Lo difícil es cumplir el plazo de cómputo y obtener una salida causal entrenada para guitarra. HPSS y filtros de frecuencias pueden dar una aproximación armónico/percusiva, pero no reconocen guitarra frente a voz/piano que ocupan el mismo espectro. Moises Live demuestra el flujo de una app que procesa el audio de todo el sistema, pero requiere una Mac con M1 o posterior, no este Intel. JBL no publica su chip, RAM ni modelo Stem AI. Detalles y papers en [`RESEARCH-REALTIME-MODELS.md`](RESEARCH-REALTIME-MODELS.md).

## Seguridad y privacidad (alcance del prototipo)

| ID | Aplicabilidad y motivo | Control previsto / estado | Evidencia requerida |
|---|---|---|---|
| 01 | No aplica: no hay credenciales ni APIs. | Sin secretos. | Inspección de archivos. |
| 02 | Aplica al repo; no se añadieron secretos. | `.gitignore` excluye entorno y modelos. | Revisar estado Git antes de compartir. |
| 03 | No aplica: sin base de datos. | Ninguno. | No aplica. |
| 04 | No aplica: sin base de datos. | Ninguno. | No aplica. |
| 05 | No aplica al benchmark sintético. | No almacena audio del usuario. | Verificar entradas y salidas locales. |
| 06 | No aplica: sin cuentas. | Ninguno. | No aplica. |
| 07 | No aplica: sin datos remotos. | Ninguno. | No aplica. |
| 08 | No aplica: no hay mutaciones de datos de usuario. | CLI valida opciones. | Casos de argumentos inválidos. |
| 09 | No aplica: sin sesiones web. | Ninguno. | No aplica. |
| 10 | No aplica: sin contraseñas. | Ninguno. | No aplica. |
| 11 | No aplica: ejecución local, sin servicio. | Ninguno. | No aplica. |
| 12 | No aplica: sin formularios ni servicio público. | Ninguno. | No aplica. |
| 13 | No aplica: sin consultas. | Ninguno. | No aplica. |
| 14 | Aplica a CLI. | Validar rangos, dispositivo y valores positivos antes de inferencia. | Pruebas de argumentos. |
| 15 | No aplica: sin UI web ni contenido HTML. | Ninguno. | No aplica. |
| 16 | No aplica a la primera prueba sintética. | No abre rutas arbitrarias ni guarda stems. | Revisar que solo se genera audio temporal en memoria. |
| 17 | No aplica: sin respuestas a clientes. | Reporte local solo con métricas. | Inspeccionar salida de consola. |
| 18 | No aplica: sin servidor web. | Ninguno. | No aplica. |
| 19 | Aplica solo a instalación: no hay tráfico de runtime. | Dependencias se instalaron con pip; el checkpoint se descargó de `dl.fbaipublicfiles.com` sobre HTTPS. | No se transmitió audio. |
| 20 | Aplica: PyTorch/Demucs y transitivas. | Versiones fijadas en `.venv`; auditoría de vulnerabilidades pendiente. | Ejecutar auditoría del entorno antes de distribución. |

Este análisis no es una auditoría de seguridad de StemKit ni una autorización para distribuir el prototipo.

## Plugin VST3 en Ableton Live

Se compiló e instaló un prototipo VST3 de StemgenRT para este Mac Intel. Live 12.2.7 reconoció la primera compilación como `StemgenRT` (efecto de audio); la compilación final con parámetros se instaló después y todavía debe reescanearse/cargarse en Live. El bundle incluye el modelo ONNX de 30 MB y ramas separadas para batería, bajo y voz; `otros` es el residuo. El código fuente está en `plugin-reference/` y el plugin instalado en `~/Library/Audio/Plug-Ins/VST3/StemgenRT.vst3`.

La compilación usa JUCE 8.0.11 y ONNX Runtime 1.23.2 x86_64, empaquetado dentro del VST3. Es una compilación local ad-hoc, no firmada por un desarrollador identificado. La compilación final expone cuatro parámetros VST3 (`Drums`, `Bass`, `Vocals`, `Other`) y el bus `Main` reconstruye la mezcla con esos niveles; en unidad conserva la canción completa. También mantiene buses separados por si después se quieren rutear individualmente. El editor gráfico del plugin aún muestra solo estado y latencia; los controles se manejan desde los parámetros del dispositivo de Live.

**Uso al reabrir Live:** reescanea plugins en Preferencias → Plug-Ins; desde el navegador, busca `StemgenRT` dentro de Plug-Ins y arrástralo a la pista de Spotify que ya recibe BlackHole. Abre el dispositivo y despliega sus parámetros: los cuatro niveles deberían aparecer en Live (Ableton auto configura plugins con hasta 64 parámetros). Bajar uno mezcla menos de ese stem en `Main`; en cero lo silencia. Las otras pistas de Live, como piano o guitarra, siguen fuera de este procesamiento.

**Pendiente y límite conocido:** el efecto ya está en la pista de Spotify. La primera instancia se abrió con una compilación que rechazaba 48 kHz; se corrigió la validación y Live volvió a escanear la versión actualizada. La instancia que ya estaba cargada debe reemplazarse para que use ese arreglo. Live puede quedarse a 48 kHz y búfer de 512 muestras: el plugin remuestrea solo el audio que pasa por él hacia/desde el modelo a 44.1 kHz; las demás pistas y el proyecto siguen a 48 kHz. En este Intel, una inferencia de referencia del mismo modelo midió RTF 1.64 (cada segundo de audio tarda aproximadamente 1.64 segundos en calcularse); por eso es probable que el worker no alcance el tiempo real sostenido y entre en la salida de respaldo. La conversión de frecuencia no es el único factor de calidad: todavía hay que escuchar el resultado del modelo.

El modelo está bajo licencia CC BY-NC-SA 4.0 y el plugin de referencia incluye componentes bajo AGPL-3.0/MIT; mantener este uso local y no comercial.

## Preset/plugin de Spotify (prototipo)

Se creó `Spotify-Track-Preset/Spotify Stem Filter Track.als`: una pista importable por proyecto que no preselecciona ninguna entrada, para evitar engancharse accidentalmente a Scarlett 1/2. En Live se selecciona BlackHole 1/2 explícitamente y se deja la salida en Master. También se compiló una copia separada AU/VST3 y se cambió el estado visual para que el naranja indique que la separación no está lista o que hay underrun. El bundle está en `Spotify-Track-Preset/Build/`; no fue instalado globalmente. El motor actual no se considera calificado a 48 kHz/512, por lo que esta entrega permite revisar/importar el flujo, pero no se debe tomar aún como filtrado confirmado. Ver `Spotify-Track-Preset/README.md` y `Spotify-Track-Preset/INSTALL-PROTOTYPE.md`.

## Windows

La beta para Windows 11 x64 usa WASAPI y un cable de audio virtual para filtrar Spotify o el navegador. Consultá la [guía de Windows](windows/README.md) y descargá el instalador desde [GitHub Releases](https://github.com/fefocabrera/TrackSeparator/releases). La beta para macOS conserva su propio DMG.

Después de instalar VB-CABLE, verificá que Windows conserve tus auriculares, parlantes o interfaz como salida predeterminada. TrackSeparator conecta **Google Chrome** y **Spotify** a **CABLE Input** cuando detecta audio y restaura sus salidas al cerrar normalmente. Los pasos completos están en **Cómo configurar el audio** dentro de la app.

## Android

La [beta de audio en vivo](mobile/android/README.md) permite probar la captura, dos filtros de escucha y la detección básica de acordes. Requiere Android 14 o posterior.

## Cambios para Windows y macOS

Aplicá los cambios de funcionalidad y modelos a ambos clientes. Los nombres y parámetros de los modos se mantienen en [separation_modes.json](streaming-prototype/quality-beta/separation_modes.json). Ambos paquetes usan los mismos pesos y comparten los workers de XUMX, Open-Unmix y HTDemucs. Para cambios de captura o dispositivos, implementá y verificá el comportamiento equivalente en WASAPI y Core Audio. Una actualización de separación debe probarse con audio en ambos sistemas antes de publicar.

## Instalación interna en macOS

El DMG interno es para **Mac Intel con macOS 15 o posterior**. Incluye el entorno de ejecución y los modelos necesarios. Compartilo en privado para uso no comercial.

1. Si recibiste un DMG, abrilo y arrastrá **Live Track Separator** a **Aplicaciones**. Después abrí la app desde esa carpeta.
2. Si macOS bloquea la primera apertura, entrá a **Configuración del Sistema → Privacidad y seguridad** y elegí **Abrir de todos modos** para Live Track Separator. Confirmá la apertura. macOS guarda la excepción para esa app. [Guía de Apple](https://support.apple.com/es-es/102445)
3. Dentro de la app, hacé clic en **Iniciar filtro**. Si macOS pide permiso para capturar audio del sistema, concedelo. Si macOS te pide reabrir la app para aplicar el permiso, cerrala y volvé a abrirla.

La aprobación de apertura y el permiso de captura son dos pasos distintos. La app puede solicitar el permiso de captura una vez que macOS le permite arrancar.

Para generar el DMG desde un checkout con las dependencias y modelos ya preparados, ejecutá `sh streaming-prototype/quality-beta/package-internal-dmg.sh`. El archivo se guarda en `streaming-prototype/quality-beta/output/`.

## Dependencias locales

La compilación de desarrollo busca el entorno de ejecución en `~/Projects/TrackSeparator`.
Si el proyecto está en otra carpeta, se puede indicar su ruta con la variable
`TRACKSEPARATOR_ROOT` al ejecutar la aplicación. Los modelos, los entornos de Python
y los binarios compilados se preparan por separado.

Checkouts de referencia utilizados durante el desarrollo:

| Carpeta | Repositorio | Revisión |
| --- | --- | --- |
| `stemgenrt` | [StemgenRT](https://github.com/sweetspotsoundsystem/StemgenRT-5.8) | `029c325` |
| `stemkit` | [StemKit](https://github.com/danielravina/stemkit) | `24c2dde` |
| `streaming-prototype/vendor/stems.cpp` | [stems.cpp](https://github.com/betweentwomidnights/stems.cpp) | `5f12671` |
| `streaming-prototype/vendor/madmom-infer` | [madmom-infer](https://github.com/openmirlab/madmom-infer) | `bffead9` |
| `streaming-prototype/vendor/whisper.cpp` | [whisper.cpp](https://github.com/ggml-org/whisper.cpp) | `4979e04` |

Para reproducir las pruebas de StemgenRT, aplicar
`git -C stemgenrt apply ../streaming-prototype/stemgenrt-streaming.patch`.
