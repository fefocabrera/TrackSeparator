# Evaluación de modelos de separación en tiempo real

Ver también: [cinco alternativas de Hugging Face y cómo compararlas con XUMX](MODELOS-HUGGING-FACE.md) (propuesta, sin mediciones locales).

## Decisión de implementación para esta Mac (2026-11-10)

El objetivo operativo es practicar sobre Spotify; se acepta una demora fija en
esa pista, mientras guitarra/micrófono de Focusrite y los instrumentos MIDI
siguen por pistas separadas sin procesamiento ni latencia del separador.

### Opciones abiertas verificadas

- [Gecko Studio](https://geckostudio.app/) coincide con la experiencia deseada:
  captura audio de Spotify en vivo, ofrece hasta seis stems y tiene un nivel
  gratis. Pero exige macOS 14.4+ y Apple Silicon, así que no sirve para esta Mac
  Intel.
- [Tiramisu](https://tiramisumusic.com/) es gratis, MIT y declara soporte Intel,
  pero recibe un archivo y procesa por lotes (modo rápido anunciado de 2–4
  minutos). No escucha Spotify en vivo.
- [StemKit](https://github.com/danielravina/stemkit) es gratis y abierto,
  separa incluso guitarra y piano, y publica builds Intel; requiere descargar
  audio/abrir un proyecto y procesarlo como archivo, no recibe audio de Spotify
  en directo.
- Las apps de separación offline basadas en Demucs/RoFormer pueden servir si
  se obtiene un archivo local, pero no son una solución para escuchar Spotify
  por la misma ruta en vivo. Gecko sería el candidato más cercano si se usa una
  Mac Apple Silicon compatible, aunque no está abierto y su nivel gratuito
  puede cambiar.

### Estado actual: continuar con separación neuronal, no tomar HPSS como solución

El usuario reafirmó que necesita separación neuronal real. El modo HPSS que existe como experimento en el VST no satisface ese objetivo: sus controles operan sobre transitorios, armónicos y graves aproximados, no reconocen instrumentos. No se debe presentar como el separador buscado ni como solución final.

La ruta de uso que se mantiene es una instancia del VST en la pista Spotify/BlackHole; guitarra y micrófono de Focusrite y piano/batería MIDI se quedan en sus pistas directas. Toda nueva demora debe ocurrir solo en el canal de Spotify. No se debe cambiar la frecuencia, el buffer, las preferencias globales ni el ruteo de Ableton para probar modelos.

#### Candidato de calidad: SCNet ONNX INT8

La tarjeta pública `audiojs/scnet` distribuye un modelo ONNX de cuatro salidas (drums, bass, vocals, other), archivo de 12.9 MB y licencia MIT confirmada por el autor de los pesos. `Other` reúne guitarra/teclas y otros instrumentos; no tiene salida de guitarra. La exportación mantiene los resultados de la versión FP32 en las métricas MUSDB18 publicadas por su empaquetador. El grafo procesa una ventana de 11 segundos, centrada y con 4096 muestras de STFT. Aunque los pesos estén almacenados como INT8, ONNX Runtime los pliega a float32 al cargar el modelo, por lo que el tamaño del archivo no anticipa velocidad de inferencia. Fuentes: [tarjeta de modelo](https://huggingface.co/audiojs/scnet), [paper SCNet](https://arxiv.org/abs/2401.13276).

Se descargó el archivo público `scnet.int8.onnx` a `streaming-prototype/models/` y se verificó el SHA-256 `98228931494151762a1c4ab1ec7899a894b1f81fd4a509921a9d2f9bacc50845` contra la tarjeta del modelo. La licencia declarada es MIT; las notas del modelo advierten que MUSDB18-HQ tiene condiciones de uso educativo, así que se conserva como artefacto local para evaluación interna. El modelo está fuera de Git por una regla de exclusión. Se añadió `streaming-prototype/benchmark_scnet.py` para reproducir las mediciones de inferencia.

#### Evidencia para el camino streaming

El trabajo *Adapting offline models to a streaming context* (2026) muestra que SCNet puede emitir stems con 23–93 ms de demora algorítmica si se ejecuta una ventana móvil y se lee una parte de su salida. Aumentar el look-ahead puede subir la calidad hasta alrededor de 3 s, aunque el costo de cómputo permanece alto; solo HT-Demucs fue más rápido que audio en el hardware de los autores (RTX 5080). El paper no demuestra que SCNet corra en tiempo real en este Intel, y nuestras medidas previas de separación causal ONNX en el Mac son RTF 1.64 como mejor caso; por encima de 1 se acumula atraso, aunque se acepte un búfer inicial de medio segundo. Fuente: [paper de streaming](https://arxiv.org/abs/2609.35397).

El candidato arquitectónico más apropiado para la latencia solicitada parece ser **Band-SCNet**, modelo causal de cuatro stems con 2.59 M parámetros, 92 ms de latencia y SDR 7.79 dB. Los autores reportan RTF 0.478 en un núcleo de Intel i7-13700H. Es un procesador más nuevo que el i7-8750H de este Mac. Todavía estoy verificando si el checkpoint o código de inferencia está publicado antes de concluir que no se puede integrar. Paper: [Band-SCNet, Interspeech 2025](https://www.isca-archive.org/interspeech_2025/yang25d_interspeech.pdf).

Otro paper (2026) demuestra cuatro stems ejecutados en un DSP de baja potencia con 2 MB SRAM y 21.9 M MAC por hop. Es evidencia de que el consumo de memoria no impide la separación; el modelo y runtime fueron especializados para ese hardware. Los autores describen el entrenamiento causal continuo como requisito: un modelo entrenado por bloques puede colapsar al procesarse frame a frame. Todavía verifico los artefactos públicos del paper. Fuente: [Real-Time Music Source Separation on a Low-Power Audio DSP](https://arxiv.org/abs/2609.12201).

#### Resultado de la prueba SCNet en este Mac Intel

Se midió el ONNX con ONNX Runtime 1.23.2 CPU, entrada fija `[1, 4, 2049, 476]` (ventana de 11 s a 44.1 kHz), tres ejecuciones tras calentamiento. Entrada cero para rendimiento y, en una comprobación funcional aparte, espectrograma aleatorio de baja amplitud. Las salidas tuvieron forma esperada `[1, 16, 2049, 476]`, valores finitos y respuesta no nula al estímulo.

| Hilos | Mediana por ventana | RTF contra 11 s | RTF con paso streaming de 2.75 s |
|---:|---:|---:|---:|
| 1 | 6.75 s | 0.61 | 2.45 |
| 3 | 3.79 s | 0.34 | 1.38 |
| 6 | 3.40 s | 0.31 | 1.24 |

La ventana completa se calcula más rápido que su duración, pero con 2.75 s de avance por inferencia se acumularía demora: RTF 1.24 con el mejor ajuste (seis hilos). Un paso de 7.8 s daría aproximadamente 0.51 RTF de inferencia, pero SCNet no es causal y requeriría contexto futuro, inferencia y transición entre bloques; no cabe en los 0.5 s de demora objetivo. La adaptación del paper streaming que emite un salto pequeño exigiría repetir la inferencia con mucha más frecuencia y sería aún menos viable. Core ML dividió el grafo entre 36 particiones y CPU; terminó entre 8.25 y 10.46 s por ventana, peor que CPU sola. No es candidato para la ruta en vivo de Spotify en esta Mac.

La prueba reproducible usó tensores de espectrograma sintéticos, no una canción, así que valida carga, forma, estabilidad y velocidad, pero no calidad audible de separación. Las salidas tuvieron forma correcta `[1, 16, 2049, 476]` y valores finitos en todas las corridas. Comando reproducible, desde `streaming-prototype/`:

```bash
DYLD_FRAMEWORK_PATH="../stemgenrt/.runtime" PYTHONHOME="../stemgenrt/.runtime/Python.framework/Versions/3.12" ../stemgenrt/.venv-benchmark/bin/python benchmark_scnet.py
```

#### Siguiente implementación

La investigación no encuentra un checkpoint causal gratuito de Band-SCNet o RT-STT que podamos descargar y ejecutar. Las mediciones de StemgenRT causal local daban RTF 1.64 como mejor resultado en este Intel, también por encima del tiempo real. Por tanto, SCNet ya está probado como referencia pero no se instala ni integra en el plugin: no alcanzaría la meta de medio segundo y podría volver a romper el audio.

El paso siguiente es hallar pesos causales listos para usar con un RTF medido < 1 en este Mac, o entrenar/destilar un separador pequeño con contexto continuo y datos con derechos claros. Una vez que sostenga velocidad, se integra en un worker separado con búfer acotado, salida fechada y fallback, conectado únicamente a Spotify/BlackHole. Guitarra y micrófono de Focusrite, piano MIDI y batería MIDI siguen directos. No se modifican la sesión ni preferencias de Ableton.

## Revisión de candidatos adicionales (2026-11-09)

### Resumen para la Mac Intel

La revisión no encontró un reemplazo gratis que a la vez separe stems, tenga
ejecución en tiempo real documentada en esta Mac Intel y encaje en el plugin
actual. El benchmark local ya registrado para StemgenRT midió RTF 1.64 en su
mejor variante INT8: necesita 1.64 segundos de cómputo por segundo de audio,
por lo que un búfer mayor solo aumentaría la demora antes de acumular atraso.

### Rapidly SDK 1.1

Rapidly anuncia un modelo musical de seis buses (voz, bajo, guitarra, batería,
piano y residual) con 96 ms de latencia. La documentación de rendimiento que
está publicada mide los modelos de voz, no el separador musical; el modelo de
música figura con RTF pendiente. La ficha dice que Intel está soportado por el
SDK, pero no publica benchmark de música para Intel Mac. Además, el SDK es
propietario y requiere licencia válida; el modo demo degrada audiblemente la
salida. Por ello no satisface el requisito de gratis y no conviene integrarlo
ni descargarlo como supuesto reemplazo. Fuentes: [catálogo de modelos y
benchmarks](https://github.com/rapidly-labs/rapidly-sdk),
[rendimiento](https://www.rapidly.io/docs/sdk/inference/performance) y
[licencia](https://github.com/rapidly-labs/rapidly-sdk/blob/main/LICENSE).

### Stemyla / BS-RoFormer SW

[Stemyla](https://github.com/lloydmeta/stemyla) es un proyecto abierto que
separa seis stems, incluida guitarra y piano, mediante WebGPU. Su README dice
que se probó en Chrome sobre Mac con GPU Radeon Pro 5500M e Intel UHD 630, así
que es relevante a nivel de compatibilidad de GPU. Sin embargo, requiere abrir
un archivo local, no enruta Spotify en vivo, y declara que una canción de 3.5
minutos tarda alrededor de 7 minutos en una laptop. Tampoco publica licencia
para los pesos BS-RoFormer. Es una posible herramienta de separación offline,
no una fuente apta para el VST en vivo.

### Alternativas ya descartadas y decisión

Demucs MLX/Core ML tiene velocidades muy buenas en Apple Silicon, pero esas
mediciones no aplican a la Mac Intel/Radeon del usuario. Los modelos tipo
HTDemucs/RoFormer por ventanas tampoco se vuelven tiempo real por agregar
latencia si su RTF sostenido es menor que 1. El modelo causal que ya está en el
VST es el encaje arquitectónico más cercano; el problema observado es el
presupuesto de cómputo y el estado de uso del plugin, no la falta de búfer.

La siguiente ruta debe priorizar una demostración con señal de referencia
local o generada que mida el plugin activo y confirme que cambian sus salidas,
separada de cualquier evaluación de canción real. Para resolver el límite de
CPU con IA hace falta encontrar pesos causales con menor coste y medir RTF y
calidad en esta máquina; los resultados publicados aquí no prueban que haya
ya un modelo gratuito que cumpla ambas condiciones.

Fecha de consulta: 2026-11-06. Objetivo: encontrar una alternativa al benchmark HTDemucs por ventanas que permita bajar guitarra u otros instrumentos de Spotify en vivo, en un MacBook Pro Intel 2018 (Core i7 de 6 núcleos, 16 GB, Radeon Pro 555X 4 GB, macOS 15.8.2).

## Hallazgo principal

La comparación con JBL BandBox sí es válida en cuanto a memoria: separar en tiempo real no exige guardar la canción completa. El modelo puede ser causal, recibir bloques pequeños, mantener un estado recurrente y emitir stems con una demora fija. Lo que el producto empaqueta (modelo, DSP y salida) importa más que disponer de mucha RAM.

Pero el tipo de separación también importa. Separar voz, bajo y batería del resto es un problema menos exigente que reconocer por separado guitarra y piano. “Other” no equivale a guitarra: es el residuo de la mezcla luego de restar las pistas que el modelo aprendió.

## Proyectos revisados

| Proyecto | Qué entrega | Tiempo real / equipo | Encaje |
|---|---|---|---|
| [Rapidly SDK 1.1](https://github.com/rapidly-labs/rapidly-sdk) | Modelo musical de seis salidas: voz, bajo, guitarra, batería, piano y residuo; motor C++ nativo y macOS universal. | 96 ms de latencia algorítmica. El RTF del modelo musical aún no se publica ni hay benchmark en Intel. El motor declara Accelerate en Apple e Intel IPP en Intel. | Nuevo candidato que coincide con el objetivo de guitarra y ofrece trial de 30 días anunciado sin marca audible. SDK propietario; sin licencia el audio queda marcado/degradado. Hay que comprobar acceso al trial, RTF en este Mac, calidad y condiciones antes de integrarlo. |
| [zplane PEEL STEMS 2](https://products.zplane.de/products/peel-stems) | Plugin comercial local AU/VST3/AAX para cuatro stems: drums, bass, vocals y other, con controles de nivel, mute y aislamiento. Tiene demo gratis. | El fabricante da soporte macOS 13+ Intel y Apple Silicon; mínimo Intel Core i7. Declara latencia compensada de 385 ms en Mac Intel a 44,1 kHz (245 ms en Apple Silicon). | Coincide con el MVP de cuatro faders y latencia aceptable. Requiere host de plugins como Ableton; permite ponerlo solo en una pista de Spotify y dejar el piano en otra. No es una app independiente ni separa guitarra del residuo. Es el candidato práctico prioritario, sujeto a una prueba real de la demo en este equipo. |
| [StemgenRT-5.8](https://github.com/sweetspotsoundsystem/StemgenRT-5.8) | Drums, bass, vocals y residuo `other`; modelos causales con estado persistente, 128 muestras por llamada, ONNX CPU. | Declara algoritmo 5.805 ms y cola de plugin 8.707 ms, pero son latencias de modelo/ruta, no garantía de que una CPU concreta cumpla el plazo. Las pruebas sostenidas publicadas son M4; Ryzen 5 5500 Windows tuvo underruns. En este Mac Intel, incluso la candidata INT8 medida dio RTF 1.64 en CPU. | Arquitectura causal útil como referencia; queda descartada como ejecución en vivo en este Intel con las variantes medidas. No puede bajar guitarra independientemente. Pesos CC BY-NC-SA 4.0; documenta preguntas pendientes de derechos del material de entrenamiento, por lo que no recomendaría incorporarlos a un producto sin revisión. |
| [Band-SCNet (Interspeech 2025)](https://www.isca-archive.org/interspeech_2025/yang25d_interspeech.pdf) | Separación ligera; 2.59M parámetros, SDR 7.79 dB y 92 ms en el artículo. | El trabajo lo presenta para tiempo real, pero 92 ms es latencia del método en su evaluación, no la latencia total de una aplicación sobre este Intel. No encontré en esta búsqueda un checkpoint/código listo para integrar ni evidencia de stem de guitarra. | Buen indicio de que modelos pequeños pueden correr con poca memoria, aunque el resultado publicado no resuelve el control específico de guitarra. |
| [BS-RoFormer SW Fixed CoreML](https://github.com/jonkubis/BS-ROFO-SW-Fixed-CoreML) | Seis stems: bajo, batería, other, voz, guitarra y piano. | El autor mide 1.1 s por bloque en Mac Apple Silicon Core ML, y 2:56 para una canción de 3:44 (0.78× tiempo real). La ruta Core ML está basada en Apple Silicon; esos tiempos no son evidencia de rendimiento en Radeon/Intel. | Coincide con los controles de instrumentos que queremos, pero no con directo en este Mac. Puede servir para separación previa/asincrónica en una Mac compatible. Los pesos proceden de otro autor y tienen que seguir sus términos upstream. |
| [Charon](https://github.com/Valkyra-Labs/charon-audio) | HTDemucs de cuatro pistas; audio offline en Rust/ONNX y Core ML en Mac compatible. | Reporta 6.2–6.4 s para una canción de 193 s en M4 Pro Core ML. La entrada CPAL en vivo se declara experimental, sin pruebas y no segura en tiempo real. | No añade guitarra; no se traslada a Intel/Core ML de esta máquina. |
| [Demucs MLX](https://github.com/andrade0/demucs-mlx) | Cuatro pistas soportadas; `htdemucs_6s` aparece como experimental/no probado. | Exclusivo de Apple Silicon, con MLX. | No aplica a esta máquina Intel. |

## Comparación local existente

El benchmark con `htdemucs_6s` y PyTorch CPU en este portátil procesó bloques de 8 s en 11.29–11.70 s con cuatro hilos (RTF mediano 1.44, aproximadamente 1.13 GB RSS máximo). Al solapar ventanas de 8 s con saltos de 4 s, RTF mediano 2.84. RTF > 1 implica que se acumularía retraso; añadir una demora inicial fija no lo soluciona.

Esto no demuestra que el Mac no pueda hacer separación causal eficiente. Demuestra que HTDemucs de seis stems, usado como modelo offline y aplicado en ventanas, no puede hacerlo en esta implementación.

### Variantes de ejecución medidas en el Intel (2026-11-06)

Se midieron alternativas del propio proyecto StemgenRT con el mismo audio sintético y 4.000 hops de 128 muestras (11,61 s de audio por corrida), después de 500 hops de calentamiento. La máquina es el MacBook Pro 15,1 descrito arriba. Se modificó localmente el inicializador para probar ONNX Runtime Core ML y distintos hilos; el modelo publicado quedó intacto. No se midió calidad con música ni el recorrido de una app de audio.

| Variante / ejecución | RTF | media por hop | p99 por hop | RAM RSS | Resultado |
|---|---:|---:|---:|---:|---|
| Modelo publicado, CPU, 1 hilo | 2,04 | 5,82 ms | 8,21 ms | 94,5 MB | No alcanza los 2,90 ms/hop |
| FP32 fusionado y simplificado, CPU, 1 hilo | 1,90 | 5,43 ms | 6,69 ms | 90,9 MB | Mejora ~7%, aún no alcanza |
| FP32 fusionado + cuantización INT8 selectiva, CPU, 1 hilo | 1,64 | 4,67 ms | 5,88 ms | 77,1 MB | Mejor candidata medida, aún no alcanza; calidad no evaluada |
| La misma candidata INT8, CPU, 2 hilos | 1,73 | 4,94 ms | 6,31 ms | 77,7 MB | Peor que 1 hilo |
| La misma candidata INT8, CPU, 4 hilos | 1,72 | 4,91 ms | 6,04 ms | 77,2 MB | Peor que 1 hilo |
| FP32 fusionado, Core ML CPU+GPU | 4,95 | 14,25 ms | 17,22 ms | 109,1 MB | No alcanza; 546/807 nodos quedaron en 17 segmentos Core ML |
| Candidata INT8, Core ML CPU+GPU | 4,73 | 13,63 ms | 17,50 ms | 92,6 MB | No alcanza; 558/855 nodos quedaron en 21 segmentos Core ML |

RTF 1,64 significa que para cada segundo de canción hacen falta aproximadamente 1,64 s de cómputo: aumentar el búfer de salida solo retrasaría el momento en que se queda atrás. Los varios segundos de latencia que el usuario tolera no compensan falta de rendimiento sostenido. La fusión no cambia pesos, pero INT8 sí cambia precisión y no tiene validación de escucha/estems; no debe tratarse como un separador utilizable. La invocación de Core ML de 4.000 hops tardó unos 55–57 s y no justifica seguir usando ese proveedor en este modelo.

La medición deja una oportunidad concreta que todavía no se ha probado: una implementación nativa/Core ML con agrupación de operaciones distinta, o un modelo entrenado para Intel/Metal. No hay evidencia aún de que el grafo actual pueda acelerarse lo suficiente en esta Mac. ONNX Runtime documenta Core ML EP para macOS 10.15+, y permite CPU+GPU en equipos compatibles, pero la disponibilidad del proveedor no implica que este grafo se ejecute rápido; el benchmark local es precisamente el contraejemplo para estas variantes. [Documentación ONNX Runtime Core ML EP](https://onnxruntime.ai/docs/execution-providers/CoreML-ExecutionProvider.html).

## Recomendación

1. Mantener la captura selectiva de Spotify/browser y excluir Ableton; esa etapa ya fue confirmada por el usuario con OBS.
2. Evaluar Rapidly SDK 1.1 como candidato nuevo porque incluye guitarra y anuncia un trial de 30 días sin marca audible. Antes de integrarlo, verificar si el modelo musical está cubierto por ese trial, el precio posterior y el RTF sostenido en este Mac Intel. El RTF de música sigue sin publicarse; la cifra de hasta 125x corresponde a reducción de ruido de voz, no al separador musical.
3. Mantener PEEL STEMS 2 como alternativa para cuatro faders. El paquete de demo obtenido del enlace oficial pesó 64,1 MB, pero `pkgutil --check-signature` informó firma inválida en el instalador y las comprobaciones estáticas del bundle AU tampoco pasaron; no se ejecutó ni instaló. Hace falta una descarga verificable antes de usarlo.
4. Preservar la topología del usuario: las dos entradas físicas de Scarlett Solo quedan asignadas a guitarra y micrófono. El agregado inspeccionado ubica BlackHole en entradas 1–16 y Scarlett en 17–18. Spotify debe entrar por BlackHole 1/2; guitarra y micrófono permanecen en Scarlett 17 y 18; la salida principal de Live sigue a las salidas físicas Scarlett. La pista de Spotify no debe apropiarse de esas entradas físicas.
5. No cambiar dispositivo de audio, frecuencia, búfer ni preferencias de Live usadas para tocar en vivo. Probar cualquier motor en una sesión independiente y aprobar el ruteo solo después de confirmar separación audible, guitarra y micrófono en sus entradas habituales, Spotify ausente de esas entradas, y ausencia de cortes o doble monitoreo.

### Captura y salida de audio para el primer prototipo

macOS sí ofrece ScreenCaptureKit para capturar audio de aplicaciones elegidas por filtro. La documentación oficial describe enumerar aplicaciones, filtrar una aplicación específica, activar audio y recibir bloques `CMSampleBuffer`; esto coincide con Spotify/navegador y permite dejar Ableton fuera de la captura. [Guía de captura ScreenCaptureKit](https://developer.apple.com/documentation/screencapturekit/capturing-screen-content-in-macos), [captura de audio](https://developer.apple.com/documentation/screencapturekit/scstreamconfiguration/capturesaudio).

En el equipo hay un driver `/Library/Audio/Plug-Ins/HAL/BlackHole16ch.driver`; Configuración de Audio MIDI lo enumera como 16 entradas/16 salidas. También figura Scarlett Solo USB (2/2) y el dispositivo de salida por defecto actual es Scarlett. Se verificó que el agregado existente “Quicktime input with Scarlett” combina BlackHole y Scarlett (18 entradas/18 salidas), usa BlackHole como reloj y tiene corrección de desviación activada en Scarlett. Su frecuencia es 48 kHz. También aparece “Screen Recording with Scarlett” (0/2).

Esto permite probar el plugin sin construir una app propia: poner la salida de macOS en BlackHole (no en un dispositivo múltiple, para evitar oír la señal seca a la vez); en Ableton elegir “Quicktime input with Scarlett” como entrada y salida; crear una pista de audio con entrada BlackHole 1/2 e insertar PEEL STEMS 2 solo en esa pista. El orden del agregado pone BlackHole en canales 1–16 y Scarlett en 17–18, así que la salida principal de Ableton debe ser 17/18; las entradas físicas de Scarlett también quedan disponibles como 17/18. Las pistas de instrumento/MIDI quedan separadas y todo sale de Scarlett a los mismos parlantes. Ableton no vuelve a entrar en BlackHole. Falta cambiar el ruteo y confirmar que el audio pasa con estabilidad.

Ableton confirma que en macOS se pueden elegir entradas y salidas diferentes. Si se necesita la entrada de una interfaz física para tocar guitarra además de BlackHole, habría que crear un dispositivo agregado; Ableton advierte que agregados pueden tener errores de reloj o cortes. [Dispositivos de audio en Ableton](https://help.ableton.com/hc/en-us/articles/211476789-Setting-up-an-Audio-Interface), [dispositivos agregados](https://help.ableton.com/hc/en-us/articles/209071609-Using-Aggregate-Devices-and-multiple-audio-interfaces).

La separación de ruta sí preserva el sonido del instrumento en cuanto al procesamiento: PEEL solo afecta la pista Spotify. La sincronización y la sensación al tocar aún deben medirse. Live compensa la latencia alta retrasando otras pistas; “Reduced Latency When Monitoring” puede acortar la respuesta del instrumento monitoreado, pero Ableton advierte que puede quedar desfasado respecto del resto del set. Esto importa porque el fabricante declara 378 ms de latencia Intel a 48 kHz, que es la frecuencia del agregado existente. [Compensación de latencia en Live](https://help.ableton.com/hc/en-us/articles/209072249-Reduced-Latency-When-Monitoring-FAQ).

El MVP de controles sigue siendo cuatro faders —voz, bajo, batería y `otros`— que mezclan las pistas separadas. `Otros` es el residuo y contiene guitarras, piano y demás instrumentos; no permite bajar guitarra de forma independiente. No se inicia aún la UI de reproducción porque ninguna variante medida sostiene la velocidad necesaria y la cuantizada no tiene calidad validada. La siguiente decisión técnica es buscar/probar un modelo causal optimizado para GPU Intel/Metal o cambiar el objetivo a procesamiento anticipado por canción en una máquina compatible.

## Investigación sobre separación causal, bandas y productos reales

### JBL demuestra el flujo, pero no publica su chip ni su memoria

El manual oficial confirma que BandBox Solo recibe música por Bluetooth o USB-C y aplica Stem AI en vivo. En el equipo los controles principales son `Guitar`, `Vocal` y `Others`; el manual dice que la aplicación JBL One ofrece separación más detallada, incluida batería. La ficha promete separación vocal/instrumental en el dispositivo. Las especificaciones públicas dan peso, batería, potencia e interfaces, pero no indican RAM, procesador, NPU, arquitectura, parámetros del modelo ni latencia interna. Por eso no se puede concluir cuánta memoria exacta usa el aparato ni copiar su implementación desde la documentación.

Un review independiente informa que el parlante añade unos segundos de offset para poder procesar la señal entrante. Esto cuadra con un búfer fijo: “en tiempo real” puede significar que procesa una transmisión continua y mantiene los stems sincronizados, aunque la salida vaya retrasada unos segundos; no significa latencia cero.

### La frecuencia ayuda al modelo, pero el rango de guitarra no es un filtro fijo

Guitarra, voz, piano y sintetizadores comparten mucha energía y armónicos en el mismo espectro. Un EQ que baje una banda de frecuencias atenúa todo lo que cae ahí, no solo guitarra. La separación útil combina análisis STFT/banco de filtros, contexto entre cuadros y un modelo que estima máscaras o stems; DSP barato aplica esas máscaras y reconstruye el audio. El aprendizaje responde “qué patrón se parece a guitarra en este momento”; la transformada/filtrado ejecuta la atenuación por frecuencias. La frecuencia por sí sola no identifica el instrumento.

La separación armónico-percusiva (HPSS) sí es una alternativa DSP ligera: separa patrones estables en tiempo de transitorios estables en frecuencia. Guitarra suele quedar en el componente armónico, pero también quedan voz sostenida, piano y otros tonos; por eso HPSS es un control aproximado (“armónicos / percusión”), no el stem guitarra que ofrece JBL. [El artículo original](https://tachi-hi.github.io/research/pdf/tachibanaTASLP201412.pdf) describe esa distinción y mide un método pensado como ecualizador musical.

La separación espacial en estéreo también puede ayudar: ILRMA/IVA estima fuentes con diferencias entre canales. Un trabajo de 2026 propone actualización online de NMF espectral y matriz de demixing, con memoria/latencia acotadas y RTF < 1 en sus mezclas. Esto no clasifica “guitarra”: si guitarra y otros instrumentos están centrados, duplicados en mono o paneados igual, el método carece de una pista espacial fiable para distinguirlos. [Paper PMLR](https://proceedings.mlr.press/v312/nakashima26a.html).

### Papers con modelos causales pequeños

| Trabajo | Qué enseña | Qué falta para nuestro caso |
|---|---|---|
| [Band-SCNet, Interspeech 2025](https://www.isca-archive.org/interspeech_2025/yang25d_interspeech.pdf) | Red causal de cuatro stems, 2.59 M parámetros, 92 ms de contexto/latencia algorítmica, SDR medio 7.79 dB y RTF 0.478 medido por los autores en un Intel i7-13700H monohilo. Usa sparse compression para representar distintas bandas de frecuencia con diferentes densidades y bloques que modelan relaciones temporales/espectrales. | Los stems son voz/batería/bajo/otros, no guitarra; 92 ms es latencia de ventana aunque calcule más rápido que el audio. La referencia es un Intel reciente, distinto del i7 de 6 núcleos del MacBook Pro 15,1. No localicé checkpoint/código de inferencia listo para usar en el Mac. |
| [RT-STT, ICME 2025](https://arxiv.org/abs/2511.13146) | 383 K parámetros, separación causal de cuatro stems con contexto de 23 ms; cuantizado llega a 1.01 ms por bloque en RTX 3080 Ti. Muestra que bajar parámetros y cuantizar puede hacer la inferencia muy rápida. | Su salida sigue siendo voz/batería/bajo/otros. El benchmark rápido es en GPU NVIDIA, no en Intel CPU; no es una prueba transferible al Mac. |
| [Real-time music source separation on a low-power audio DSP, 2026](https://arxiv.org/abs/2609.12201) | Es la prueba más fuerte de que poca memoria basta: un DSP comercial con 2 MB SRAM medidos a 2.07 GMAC/s ejecuta un separador de cuatro stems con unos 501 kB de pesos, 21.9 M MAC por bloque y 10.43 ms por hop de 11.6 ms. Tiene cSDR 4.70 dB. El modelo usa bandas espectrales y estados causales; un filtro profundo complejo puede mejorar la calidad incluso sin mirar al futuro. | Se evaluó voz/batería/bajo/otros; calidad modesta frente a modelos grandes; runtime especializado escrito a mano para ese DSP. El paper dice que liberará código/runtime, pero todavía no encontré paquete o pesos públicos para probar. No separa guitarra. |
| [Online ILRMA, PMLR 2026](https://proceedings.mlr.press/v312/nakashima26a.html) | Descomposición espectral online y multicanal con RTF menor que 1 en las mezclas de los autores, y memoria/latencia acotadas. | Separa fuentes por regularidad y pistas espaciales, no etiquetas semánticas de guitarra. |

Estos resultados respaldan la intuición del usuario: el algoritmo puede caber en memoria pequeña. La condición difícil es cumplir el plazo computacional de cada bloque y obtener un stem útil de guitarra. También exigen que entrenamiento y ejecución mantengan exactamente el contexto causal; el paper DSP encontró que un checkpoint evaluado por bloques colapsaba a silencio a los dos segundos cuando se usaba en streaming continuo.

### Existe ya una app que hace casi exactamente el producto

Moises Live es una implementación comercial del concepto para todas las apps del sistema: la compañía dice que procesa audio localmente, sin conexión, y permite controlar voz/guitarra y otros elementos mientras suena Spotify o el navegador. La ficha oficial de Apple muestra que requiere macOS 15 o posterior y Mac con chip M1 o más nuevo. Por lo tanto, valida que el producto de escritorio es viable; no corre en el MacBook Pro Intel 15,1 del usuario. [Moises Live](https://moises.ai/es/products/live/), [ficha de App Store y compatibilidad](https://apps.apple.com/us/app/moises-live-ai-volume-control/id6754613880?mt=12).

La app original de Moises y su plugin VST hacen separación de siete stems, incluida guitarra, pero su propia documentación dice que el plugin requiere internet y no separa en tiempo real; no sustituye a Moises Live para capturar Spotify. [Documentación de Stems VST](https://moises.ai/features/stems-vst-plugin/).

### Diagnóstico actualizado para esta máquina

- **Memoria:** no es el impedimento. StemgenRT usó cerca de 95 MB de RSS en este Mac; el paper DSP demuestra que un diseño especializado puede caber en 2 MB de SRAM. La ficha JBL no revela cuánta RAM usa su BandBox.
- **CPU/runtime:** sí es el límite medido hasta ahora. StemgenRT genérico en ONNX/Python quedó en RTF 2.09–2.16 en el Intel i7-8750H; los bloques duraban 2.90 ms y las inferencias medias tomaban 5.97–6.17 ms. Este benchmark no es una cota de lo que podría hacer una implementación C/C++ vectorizada, modelos cuantizados o una red aún menor; sí descarta usar StemgenRT tal cual.
- **Guitarra:** las redes streaming publicadas halladas optimizan normalmente los cuatro stems estándar, sin salida guitarra. Para obtenerla hace falta un modelo causal entrenado con stem guitarra, o una aproximación DSP espacial/armónica con calidad incierta.
- **Producto:** Moises Live ya resuelve la selección de audio de todas las apps en un Mac Apple Silicon. En el Intel actual no es compatible. No existe en los proyectos/código públicos revisados una solución abierta que entregue al mismo tiempo captura selectiva, guitarra separada y tiempo real para Intel Mac.

### Siguiente dirección de investigación/desarrollo

Si el requisito Intel se mantiene, tiene sentido probar dos líneas por separado con una canción o stem de prueba permitido: (1) un prototipo HPSS/estéreo para medir si una mezcla concreta se beneficia de componentes armónicos o espaciales; (2) buscar un modelo causal de guitarra y, de encontrar pesos, portar/inferirlo con Core Audio + Accelerate/Metal compatible con AMD/Intel y medir RTF bajo carga. Si el objetivo pasa a ser la experiencia con cualquier app y el equipo se cambia a Apple Silicon, Moises Live permite validar el flujo del producto sin construir primero la app. Aún no conviene empezar UI ni enrutamiento final antes de seleccionar la línea y medirla.

## Benchmark de StemgenRT en el Mac Intel

El usuario confirmó que el uso es interno y no comercial. El código fuente exige Python >=3.12. Se descargó Python 3.12.10 desde python.org y se verificó criptográficamente su firma Sigstore con los archivos de firma/certificado publicados para ese artefacto. Para evitar instalación global con contraseña, el framework se extrajo en `stemgenrt/.runtime/` y se creó un entorno virtual en `stemgenrt/.venv-benchmark/`. Estos directorios están excluidos de Git.

El README del proyecto fija `onnxruntime==1.26.0`, pero esa versión no está publicada para Intel macOS en PyPI. Se instaló ONNX Runtime 1.23.2, última versión con wheel disponible para `macosx_13_0_x86_64`, más `onnx==1.19.1` para producir particiones. El descargador oficial obtuvo `independent.onnx` (31.95 MB) y validó SHA-256 `0a49388dd2a47986ab9a161c8764c22853b4d601c188ac052eb530f076d513c7`. El particionador produjo las tres redes de batería/bajo/voz con sus hashes de manifiesto, sin alterar los pesos. No se usó captura real ni se modificó el enrutamiento.

Prueba de 10,000 hops medidos (29.025 s de audio) tras 500 hops de calentamiento:

| Ruta | RTF pared | RTF inferencia | Inferencia media por hop | P95 | P99 | RSS máximo | Plazo por hop (2.902 ms) |
|---|---:|---:|---:|---:|---:|---|
| Grafo completo, una sesión / un hilo | 2.091 | 2.057 | 5.971 ms | 7.254 ms | 9.264 ms | 95.3 MB | No cumple |
| Tres particiones concurrentes, un hilo cada una | 2.162 | 2.126 | 6.170 ms | 7.048 ms | 7.962 ms | 95.0 MB | No cumple |

RTF pared es el tiempo total del bucle de reproducción sintética dividido por el audio representado; incluye generar el bloque y la coordinación, además de inferencia. RTF inferencia usa únicamente la suma de tiempos de inferencia (o la espera por las tres en paralelo). Ambos modos procesan menos de la mitad de la velocidad necesaria; sus medianas/P99 también superan el plazo de cada hop. En esta máquina/configuración, StemgenRT no sostiene tiempo real. El paralelismo del propio modelo no mejoró el resultado (ligeramente peor en RTF de pared), por lo que no justifica pasar a captura de Spotify.

Esta prueba mide separación de batería, bajo y voz; no reduce guitarra. El resultado se obtuvo con ONNX Runtime 1.23.2, no la versión 1.26.0 solicitada por el proyecto. Es una medición de inferencia aislada con Python y entradas sintéticas; no representa el callback/plugin nativo, calidad audible, respuesta bajo carga de DAW, latencia de dispositivo ni una optimización C++/Accelerate específica. El runtime y los pesos permanecen localmente en `stemgenrt/` y no se versionan.

## Candidato nuevo: Rapidly SDK 1.1 (revisión 2026-11-06)

La release 1.1 anuncia un modelo musical de seis buses (`vocals`, `bass`, `guitar`, `drums`, `piano`, `residual`), 96 ms de latencia algorítmica y un archivo de 1.468 KB. El SDK declara macOS universal; su documentación dice que usa Accelerate en Apple y Intel Performance Primitives en Intel. La tabla marca como “not yet published” el factor de tiempo real del modelo musical. El benchmark de hasta 125x es para reducción de ruido de voz, medido en un Ryzen AI MAX+ 395, y no demuestra rendimiento de stems en el MacBook Pro Intel. Fuentes primarias: [README y releases de GitHub](https://github.com/rapidly-labs/rapidly-sdk), [rendimiento](https://www.rapidly.io/docs/sdk/inference/performance), [licencia](https://github.com/rapidly-labs/rapidly-sdk/blob/main/LICENSE), [trial y precios](https://www.rapidly.io/pricing).

El SDK corre sin licencia, pero degrada el audio con una marca audible. La web ofrece un trial de 30 días sin marca, mientras indica que el SDK se licencia comercialmente y no publica precio. Es un candidato para benchmark temporal únicamente si el modelo musical está incluido en el trial sin pago. No conviene integrarlo al VST hasta medir RTF y calidad en este Intel y revisar las condiciones del trial. No se ha descargado ni ejecutado.

Comandos reproducibles desde la raíz del workspace (requieren conservar las carpetas locales omitidas de Git):

```bash
DYLD_FRAMEWORK_PATH="$PWD/stemgenrt/.runtime" PYTHONHOME="$PWD/stemgenrt/.runtime/Python.framework/Versions/3.12" stemgenrt/.venv-benchmark/bin/python streaming-prototype/benchmark_stemgenrt.py --model stemgenrt/models/independent.onnx --warmup-hops 500 --measure-hops 10000

DYLD_FRAMEWORK_PATH="$PWD/stemgenrt/.runtime" PYTHONHOME="$PWD/stemgenrt/.runtime/Python.framework/Versions/3.12" stemgenrt/.venv-benchmark/bin/python streaming-prototype/benchmark_stemgenrt_parallel.py --partitions stemgenrt/models/partitions --warmup-hops 500 --measure-hops 10000
```

## Fuentes

- StemgenRT [README](https://github.com/sweetspotsoundsystem/StemgenRT-5.8) y [model card](https://github.com/sweetspotsoundsystem/StemgenRT-5.8/blob/main/MODEL_CARD.md).
- StemgenRT [términos de los pesos](https://github.com/sweetspotsoundsystem/StemgenRT-5.8/blob/main/WEIGHTS-LICENSE.md).
- [Artículo Band-SCNet](https://www.isca-archive.org/interspeech_2025/yang25d_interspeech.pdf).
- BS-RoFormer CoreML [README](https://github.com/jonkubis/BS-ROFO-SW-Fixed-CoreML).
- Charon [README](https://github.com/Valkyra-Labs/charon-audio).
- Demucs MLX [README](https://github.com/andrade0/demucs-mlx).

### Investigación de plugin y pista preset (2026-11-06)

Se revisaron Unravel VST (GPL-3.0), demucs-rs, la documentación oficial JBL y ScreenCaptureKit. Unravel es un ejemplo útil de DSP/UX con tres streams tonal/transient/noise y presets persistentes, pero no separa instrumentos; sus categorías no se deben vender como stems. demucs-rs sí declara modelos 4/6 stems con guitarra y piano, pero su plugin carga un archivo, calcula offline y reproduce stems por MIDI; Metal en su arquitectura no garantiza aceleración en la Radeon/Intel UHD del portátil. JBL documenta guitarra/voz/otros y el control de stems, no el modelo ni arquitectura interna; review reporta unos segundos de offset. ScreenCaptureKit sirve para capturar audio de apps, no realiza separación.

Conclusión de sistema: una pista/rack preset de Live puede importar BlackHole→VST→Master y conservar Scarlett para entradas 1/2. El `.als` es manual por set; un VST ordinario no puede crear pistas ni cambiar preferencias globales de Live. Para administración fuera de la pista se necesitaría integración específica de Live (por ejemplo, rack con macros; el control completo del DAW no se infiere del VST). El `.als` actual del workspace se llama “Spotify Input - StemgenRT (disabled)” y usa Ext. In 1/2, por lo que debe regenerarse con nombre y estado correctos, y probar el mapeo en Live antes de darlo por final. Ver `STEMGEN-ARCHITECTURE-AND-PRESET.md` para arquitectura, limitaciones y etapas.

### Actualización de investigación neural (2026-11-10)

La búsqueda específica de repositorios públicos para Band-SCNet y RT-STT no encontró un enlace oficial a pesos entrenados en los papers ni un checkpoint de inferencia descargable. RT-STT informa 383 K parámetros, 23 ms algorítmicos y 5.17 dB SDR; la cifra de 1.01 ms corresponde a inferencia FP16 en RTX 3080 Ti, no a este Mac ni a CPU Intel. No asumir que el tamaño pequeño lo hace viable en CPU: un trabajo posterior de DSP reporta que RT-STT requiere 5.5 veces más cómputo que el presupuesto de su DSP objetivo. Fuentes: [RT-STT en arXiv](https://arxiv.org/abs/2511.13146), [resumen del trabajo](https://lacuna.tiptreesystems.com/work/towards-practical-real-time-low-latency-music-source).

La investigación del paper de bajo consumo demuestra factibilidad con 2 MB de SRAM y 2.07 GMAC/s, pero contrapone que los modelos publicados no se ajustaban al límite de cómputo del DSP; propone un nuevo modelo entrenado en contexto continuo. Esto respalda la intuición de que RAM no es la dificultad principal, y también que hace falta diseñar/entrenar para ejecución causal o adaptar el runtime a la unidad de cómputo. [Paper de DSP](https://arxiv.org/abs/2609.12201).

Se amplía la búsqueda de pesos accesibles para SCNet. Apareció un modelo de despliegue de terceros con ONNX CPU y CoreML [demixr/scnet-executorch](https://github.com/demixr/scnet-executorch); sus artefactos aceptan segmentos espectrales de 7.8 s, por lo que tampoco son directamente el modelo causal de 0.5 s. Debe revisarse licencia/manifest y benchmark, y comprobar acceso a los artefactos, antes de adoptarlo.

**Plan de trabajo vigente:** (1) SCNet descargado y medido; descartado para el límite de 0.5 s en este Intel; (2) continuar buscando un checkpoint causal Band-SCNet/RT-STT de origen/licencia verificables; (3) si no aparece, entrenar/destilar un modelo compacto causal con datos habilitados; (4) integrar solo tras demostrar RTF < 1, en un worker del VST conectado a la pista Spotify y con fallback seguro; (5) escuchar estabilidad y reducción antes de instalar para Ableton. No usar el HPSS experimental como sustituto y no tocar entradas, buffer, sample rate ni la configuración de Live.

### Revisión adicional: SpleeterRT

[SpleeterRT](https://github.com/james34602/SpleeterRT) confirma otro diseño de IA en vivo con VST: U-Net convolucional, stems de batería/bajo/acompañamiento/voz, inferencia C con MKL y doble buffer. Sin embargo su propio README indica alrededor de **6 s** de latencia en el modo de cuatro stems, unos 700 MB de RAM, y que el input oficial de 11 s no es viable como tal. La reducción de la ventana a 1/4 reduce latencia a costa de calidad; el modo con doble buffer vuelve a llevar la demora a 6 s. La guía de compilación publicada pide Visual Studio/Windows y los accesos del plugin usan API Win32, así que la ruta macOS también requeriría adaptación. Código GPL-3.0. Aun si se portara y alcanzara throughput en el i7, supera por mucho el objetivo del usuario de ~0.5 s; no es el candidato para instalar.

### Benchmark de xumx-sliCQ-V2 en Intel macOS (2026-11-10)

Se descargaron a `/private/tmp` el ONNX realtime público y su JSON de configuración, y se instalaron las dependencias solo en `stemgenrt/.venv-benchmark`. No se copió el modelo al plugin ni se cambió configuración de Ableton. El artefacto usa SliCQT y un modelo causal, y el repo publica la variante bajo licencia MIT; el wrapper Python agrupa el audio en chunks por defecto de 2,621,440 muestras (59.4 s), por lo que no es un streamer listo para callback.

El modelo requiere `seq_dur=2.0` en su arquitectura. `sllen=18060` muestras (~410 ms) y `trlen=4516` (~102 ms) son parámetros de la transformada; no equivalen a una latencia total de 102 ms. El test ONNX aislado con espectrogramas sintéticos mostró RTF aproximado 0.10–0.28 en el i7-8750H para bloques de 0.5–2 s, pero no mide transformada ni reconstrucción. El test end-to-end previo con audio sintético mostró medianas de ~1.99 s para 0.512 s de audio (RTF 3.89) y ~1.93 s para 2.048 s (RTF 0.94), con variabilidad alta. Al perfilar, NSGT fue ~0.21–0.38 s, ONNX ~0.28–0.40 s y la síntesis de los cuatro stems ~0.70–1.11 s. Esas mediciones justifican no integrar el paquete directamente al VST.

Una posible optimización algebraica sería combinar los stems en el dominio SliCQT y sintetizar una única salida. Se preparó una comparación con el wrapper oficial, pero la repetición no completó dentro de un tiempo útil porque su carga/inicialización local se prolongó; por lo tanto no se atribuye ningún resultado a esa optimización. El entorno incluido de Python quedó con su enlace de framework original apuntando a `/Library/Frameworks/Python.framework`, ruta que no existe en esta máquina. Se puede ejecutar anteponiendo `DYLD_FRAMEWORK_PATH="$PWD/stemgenrt/.runtime"`; no se modificó el enlace del entorno.

**Decisión:** xumx-sliCQ-V2 no pasa la prueba actual de tiempo real end-to-end y no se instala. Conservamos el hallazgo como referencia de modelo abierto que separa batería, bajo y voz, no guitarra; el siguiente trabajo debe apuntar a pesos causales más compactos con pipeline y contexto acotados, y medir transformada + inferencia + reconstrucción antes de cualquier integración.

### Revisión de alternativas nuevas (2026-11-11)

**SubRoformer** publica código MIT y checkpoints para voz/bajo/batería/otros, una app macOS de separación progresiva de archivos y modelos de 48 kHz. El streaming de la app es progresivo sobre un archivo conocido y no es una entrada en vivo: los documentos lo describen como procesamiento por lotes/ventanas y playback de regiones ya finalizadas. Su benchmark público, ejecutado en CPU de Apple M5 Pro, mide aproximadamente 3.07 s por una pasada del modelo sobre 2 s de audio (FP32); aun antes de incluir captura, solapamiento y salida, es RTF ~1.53. El modelo no ofrece guitarra aislada. Por eso no es candidato al plugin para este Mac Intel. Fuentes: [repo oficial](https://github.com/ArchiMickey/SubRoformer), [app y semántica progresiva](https://github.com/ArchiMickey/SubRoformer/blob/main/app/README.md), [benchmark de optimización](https://github.com/ArchiMickey/SubRoformer/blob/main/docs/inference_optimization.md), [checkpoints](https://github.com/ArchiMickey/SubRoformer/blob/main/docs/checkpoints.md).

Un paper de septiembre 2026 propone adaptar separadores existentes a streaming leyendo cada hop de salida sobre ventanas deslizantes; reducir latencia algorítmica no aumenta el costo por hop. Sin embargo, sus resultados indican que solo HT-Demucs logra superar tiempo real en GPU; la ejecución stream de modelos publicados sigue siendo mucho más costosa y no se presenta como viable en CPU Intel. Este diseño es una vía de investigación si se dispone de aceleración compatible y suficiente cómputo, pero no resuelve la viabilidad para el MacBook Pro actual. [Paper sobre adaptación streaming](https://arxiv.org/abs/2609.35397).

También apareció Rapidly SDK 1.1, que anuncia seis buses musicales (incluida guitarra) y 96 ms de latencia algorítmica. Su factor de tiempo real para separación musical no está publicado; la medición publicada en Raspberry Pi 5 es 1.9x, mientras el factor desktop aún no está disponible. Además el SDK tiene términos de licencia comercial y el uso sin llave degrada audiblemente la salida; el modelo no es un checkpoint abierto para una integración propia sin pago. No pasa el requisito de gratis con salida limpia y no se descarga. [README oficial](https://github.com/rapidly-labs/rapidly-sdk).

**Actualización de decisión:** por ahora no hay un candidato público que haya demostrado simultáneamente (a) ejecución end-to-end en tiempo real sobre este Intel Mac, (b) delay cercano o inferior a 0.5 s, (c) stems vocal/bajo/batería útiles y (d) pesos y runtime gratis para uso personal. Los pasos con mayor valor son: localizar artefactos/code oficiales de Band-SCNet, RT-STT o del modelo causal DSP; si no los publican, evaluar el paper de streaming con el modelo disponible más ligero, midiendo CPU end-to-end y aceptando menos calidad; en paralelo, definir que la primera meta sea batería/bajo/voz, dado que ninguna prueba abierta aquí ha demostrado separar guitarra bajo las restricciones.

Se hizo una última búsqueda exacta por repositorios/checkpoints de Band-SCNet, RT-STT y el modelo DSP causal; no apareció un enlace primario verificable con pesos entrenados listos para inferencia. El trabajo de adaptación streaming reporta 23 ms de latencia algorítmica, pero la comparación da RTF 0.89 a HT-Demucs y RTF 1.59 a SCNet, medidos en GPU NVIDIA; eso significa que HT-Demucs apenas mantiene tiempo real en ese GPU y SCNet no, y no predice un resultado favorable en CPU Intel. Como SCNet ya midió RTF superando 1 en el Intel de este proyecto, no se repite una ventana móvil cada hop: elevaría el cálculo varias veces y no puede cumplir el callback de audio. [Paper y tabla de resultados](https://arxiv.org/abs/2609.35397).

### Viabilidad con buffer de música separado (2026-11-11)

Un buffer de 1 s sí permite que el separador acumule audio y trabaje fuera del callback crítico de Ableton, pero no acelera el modelo. Para que la demora no crezca a lo largo de la canción, el trabajo generado por cada bloque de entrada debe completar en menos tiempo que el audio que ese bloque representa (RTF < 1, con margen para variaciones de CPU). El buffer absorbe la primera demora y los picos breves; no puede corregir un RTF sostenido mayor que 1.

La optimización de mezcla espectral de xumx-sliCQ se pudo medir correctamente en esta repetición. Tras combinar los cuatro stems en coeficientes SliCQT y reconstruir una única forma de onda, los tiempos en esta Mac (2 hilos para Torch y ONNX, audio sintético estéreo a 44.1 kHz; no había otros benchmarks simultáneos) fueron:

| Ventana de audio | Transformada | ONNX | Una reconstrucción | Total | RTF por ventana |
|---:|---:|---:|---:|---:|---:|
| 0.512 s | 0.14 s | 0.14 s | 0.32 s | 0.60 s | 1.17 |
| 1.000 s | 0.14 s | 0.15 s | 0.33 s | 0.62 s | 0.62 |
| 1.024 s | 0.15 s | 0.15 s | 0.33 s | 0.63 s | 0.61 |
| 1.500 s | 0.16 s | 0.17 s | 0.38 s | 0.71 s | 0.48 |
| 2.000 s | 0.20 s | 0.20 s | 0.38 s | 0.77 s | 0.39 |
| 2.048 s | 0.25 s | 0.21 s | 0.41 s | 0.88 s | 0.43 |
| 3.000 s | 0.21 s | 0.23 s | 0.43 s | 0.86 s | 0.29 |

El rango de 0.5 s queda más lento que tiempo real. La ventana de 1 s pasa el umbral de throughput en este benchmark y deja ~0.38 s de margen por segundo, pero entrega menos contexto que los 2 s usados para entrenar/configurar el modelo. Una ventana/contexto de 2 s conserva el contexto publicado; si el worker produce cada segundo usando ventanas superpuestas de 2 s, cada inferencia tarda ~0.77–0.88 s, RTF efectivo ~0.77–0.88 por segundo emitido, con ~0.12–0.23 s de margen. La latencia de inicio sería alrededor de 2.8 s (2 s de contexto + 0.8 s de cálculo). La configuración de ventana 1 s iniciaría alrededor de 1.6 s (1 s + 0.62 s de cálculo), pero su calidad con contexto reducido no está validada. No hay aún prueba de audio musical que valide la calidad ni de streaming sostenido/bordes; estos números son de señal sintética y solo establecen capacidad de cálculo. La tabla se midió limitando tanto ONNX como Torch a 2 hilos para dejar capacidad disponible a Live.

La mezcla se puede aplicar a cualquier control (`bass`, `vocals`, `drums`, `other`) directamente en la representación compleja: sumar cada stem multiplicado por su ganancia y hacer una sola síntesis. Eso evita sintetizar cuatro stems completos cada bloque. El modelo reporta 4.07 dB SDR promedio en MUSDB18-HQ y su propio README indica unos 6.9 s promedio por canción para ONNX CPU en su máquina de referencia; la calidad publicada es modesta, y el repositorio quedó archivado el 30 de octubre de 2026. El modelo no ofrece guitarra. Debe escucharse con música real antes de integrarlo. [Repo/model card](https://github.com/sevagh/xumx-sliCQ).

La captura no requiere descargar ni conservar la canción: un anillo de audio en RAM guarda solo el contexto corto (1–2 s), procesa el bloque, reproduce la salida y recicla esas muestras. En macOS 14.2+ Apple ofrece Core Audio Process Taps: permiten seleccionar un proceso o grupo de procesos (Spotify, o Safari/Chrome), capturar su salida y aplicar `muteBehavior=.muted` para que el audio original de esa app no salga a los parlantes en paralelo; la app puede emitir la salida procesada al mismo dispositivo CoreAudio/Focusrite. Así la IA recibe únicamente Spotify/navegador. Live y sus entradas físicas/MIDI quedan en otra ruta de audio, sin pasar por el worker ni por su cola. Habría que elegir la salida CoreAudio que ya usa Ableton y excluir la propia app del tap para evitar feedback. Apple documenta la captura por proceso y el mute del original en [Core Audio taps](https://developer.apple.com/documentation/CoreAudio/capturing-system-audio-with-core-audio-taps) y [CATapMuteBehavior](https://developer.apple.com/documentation/coreaudio/catapmutebehavior).

**Decisión actualizada:** hay una ruta técnicamente plausible para uso personal sin descargar música: captura de proceso con Core Audio Tap → buffer corto en RAM → worker de separación xumx-SliCQ → faders en dominio SliCQT → salida al dispositivo Focusrite. La configuración de 2 s de contexto estima ~2.8 s de demora inicial, no 1 s; la ventana de 1 s podría reducirla a ~1.6 s, pero aún no está validada en calidad. El audio en Ableton debe permanecer en bypass directo para guitarra/micrófono/MIDI. Antes de tocar el plugin o Live, falta: prueba de música real/artefactos, benchmark sostenido con el DAW abierto, verificar captura/mute de un proceso y salida compartida al Focusrite, y luego construir una app/pista opcional con bypass y recuperación ante sobrecarga.

Benchmark reproducible (modelo ONNX y entorno aislado locales):

```bash
DYLD_FRAMEWORK_PATH="$PWD/stemgenrt/.runtime" PYTHONHOME="$PWD/stemgenrt/.runtime/Python.framework/Versions/3.12" OMP_NUM_THREADS=2 MKL_NUM_THREADS=2 OPENBLAS_NUM_THREADS=1 stemgenrt/.venv-benchmark/bin/python streaming-prototype/benchmark_xumx_fused.py --threads 2
```

El script verifica SHA-256 antes de usar el checkpoint y mide transformación, ONNX e inversa fusionada; `--verify-onnx` activa el análisis completo del grafo, que tarda decenas de segundos.

### Calidad de stems: xumx-SliCQ frente a StemKit/Demucs (2026-11-13)

La primera escucha del usuario indica que `Other` (guitarra/teclas y otros) le resulta útil, el bajo separa parcialmente y al bajar batería cae demasiado contenido de la mezcla. Esto concuerda con el alcance del modelo actual: cuatro etiquetas entrenadas conjuntamente, donde `Other` es una categoría residual y no hay guitarra ni piano separados.

La causa importante en el código de xumx-SliCQ es que el checkpoint realtime elige una representación causal más ligera y reconstruye con la fase de la mezcla; el código offline usa una pasada Wiener-EM para volver a repartir los componentes complejos entre fuentes. El autor presenta la variante realtime como más liviana, con SDR publicado 4.07 dB frente a 4.4 dB del modelo offline. Una prueba de Wiener-EM de una pasada en el worker actual procesó un bloque sintético de 2 s con salida finita, pero el tiempo medido tras cargar el modelo fue demasiado alto e inestable para el salto de 1 s de la app. No se integra a la ruta en vivo. Fuentes de código: [`model.py` y `phase.py` upstream](https://github.com/sevagh/xumx-sliCQ/tree/v2/xumx_slicq_v2).

En el código de [StemKit](https://github.com/danielravina/stemkit), los stems instrumentales salen de Demucs `htdemucs`; el wrapper separa ventanas con `overlap=0.25` y aplica transición entre bloques. Demucs explica que su desplazamiento temporal promedia varias inferencias y puede mejorar el SDR hasta ~0.2 dB; StemKit ofrece `htdemucs_ft` (hasta 4× más lento) y dos shifts (hasta 3× más lento) como mejoras opcionales. Son técnicas útiles para preservar continuidad y promediar errores, pero la segmentación principal requiere mucho más contexto que los 2 s del worker, y sus modelos de seis stems son una ruta offline en esta Intel. Fuentes: [separación de StemKit](https://github.com/danielravina/stemkit/blob/main/python/separate.py), [opciones de calidad de StemKit](https://github.com/danielravina/stemkit), [solapamiento y shifts en Demucs](https://github.com/facebookresearch/demucs/blob/main/demucs/apply.py).

Se implementa una corrección de consistencia de mezcla de costo bajo antes de aplicar faders: se normalizan las cuatro máscaras por coeficiente para que sumen uno y reconstruyan la mezcla de entrada. En consecuencia, cuatro faders al 100% dejan el audio original intacto, reduciendo coloración por error de reconstrucción. Esto **no mejora por sí solo la clasificación de batería** ni recupera componentes que el modelo asignó a Drums; es una protección de fidelidad, no un nuevo separador. En una comprobación con señal sintética, el resultado de faders al 100% quedó a RMS-error 3.2e-5 del audio remuestreado, finito y con el tamaño de salida esperado. Falta escuchar batería/bajo en canciones reales después de esta corrección.

Conclusión práctica: no hay un postfiltro barato que separe con fiabilidad los instrumentos que el modelo ya confundió. Para una mejora perceptible de batería hace falta un estimador mejor o adaptar/entrenar uno específico; Wiener parece demasiado lento en el worker actual y Demucs/StemKit mejora calidad con ventanas solapadas y pasadas extra que se pagan en contexto, cómputo y demora. Mantener la corrección de mezcla y los faders como control de intensidad; evaluar cualquier modelo nuevo en la misma captura de música con salida protegida antes de cambiar la ruta por defecto. La entrada de Live y el canal de guitarra/micrófono/MIDI no se modifican.
