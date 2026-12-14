# Requisitos — TrackSeparator

- Versión: 0.3 (borrador; prototipo de captura nativa en curso)
- Fecha: 2026-11-11
- Estado: borrador; no aprobado para producto

## Objetivo

Crear una app macOS para bajar y subir por separado voz, bajo, batería y `otros` de Spotify o un navegador mientras Ableton queda fuera del procesamiento. `Otros` incluye guitarras, pianos y el resto de la mezcla; controlar guitarra por separado queda para después.

## Alcance de este incremento

Construir una prueba nativa e independiente de Ableton que capture Spotify mediante ScreenCaptureKit, mida y procese una ventana de 1–3 segundos en RAM. Los modos de escucha reproducen una muestra o comparaciones después de que el usuario pausa Spotify. No se guardan canciones ni stems. Esto no sustituye la salida original ni es el VST final; no modifica preferencias o sesiones de Ableton.

## Actores

Una persona usuaria local. No hay cuentas, roles ni backend.

## Requisitos funcionales

| ID | Descripción | Prioridad | Criterio de aceptación | Verificación | Estado |
|---|---|---|---|---|---|
| RF-001 | El benchmark carga el modelo una vez e infiere ventanas sucesivas de una señal sintética continua. | Alta | Reporta tiempo de carga y tiempo por ventana por separado. | `htdemucs_6s`, 8 s/8 s, ejecución reproducible. | Cumplido para benchmark |
| RF-002 | El benchmark informa si el coste de inferencia por salto queda por debajo del tiempo de audio que representa. | Alta | Calcula RTF por iteración y resumen; un valor inferior a 1 es necesario para sostener el ritmo. | `htdemucs_6s`: RTF mediano 1.44 con 4 hilos; no alcanza. | Cumplido: resultado negativo |
| RF-003 | La prueba no accede a Spotify ni a Ableton ni graba audio del usuario. | Alta | Entrada sintética generada en memoria; no se escriben muestras. | Revisión del código y ejecución. | Cumplido |
| RF-004 | El programa valida las opciones de modelo, dispositivo, ventana, salto e iteraciones. | Media | Entradas inválidas terminan con error explicativo antes de cargar el modelo. | `--window 7` devuelve error esperado antes de cargar el modelo. | Cumplido |
| RF-005 | La app objetivo expone ganancia independiente para voz, bajo, batería y otros. | Alta | Cuatro controles mezclan stems alineados y permiten recuperar la mezcla original al dejarlos en 100%. | Prueba con canción y escucha A/B. | Pendiente de motor viable |
| RF-006 | La app objetivo captura Spotify/navegador y excluye Ableton. | Alta | La salida procesada recibe solo la app elegida; Ableton continúa directo y no se duplica la música. | Prueba de captura, retorno y escucha simultánea. | Captura selectiva confirmada por OBS; Core Audio Tap en prueba |
| RF-007 | La prueba nativa se conecta explícitamente a Spotify por su bundle ID. | Alta | Muestra `Spotify (com.spotify.client)` al comenzar; si Spotify no está abierto informa el error y no captura otra fuente. | Prueba manual con Spotify y Live abiertos. | Cumplido: Spotify detectado por bundle ID |
| RF-008 | La etapa de captura lee únicamente Spotify y calcula nivel/RMS en memoria. | Alta | Con Spotify activo imprime nivel variable y bloques crecientes; Spotify conserva su salida normal. | Medidor mostró 11.5–23.5% RMS (−18.8 a −12.6 dBFS), PCM float 32-bit estéreo/48 kHz, bloques crecientes; usuario confirmó que Spotify sonaba. | Cumplido para captura/medición; aislamiento con Live aún por comprobar |
| RF-009 | La ruta final sustituye solo el audio del proceso seleccionado por el audio separado, con retorno seguro si el worker falla. | Alta | No hay audio original duplicado; la ruta Spotify mantiene audio de respaldo; guitarra/micrófono/MIDI conservan su ruta directa. | Prueba A/B con Spotify y Live, incluida carga sostenida. | Pendiente |
| RF-010 | El motor ofrece cuatro ganancias para voz, bajo, batería y otros, mezcladas desde la inferencia de un bloque. | Alta | Los controles modifican el audio y una mezcla unitaria conserva la salida estimada por el modelo. | Un bloque real de Spotify de 2 s se procesó en 0.4025 s (RTF 0.2012; pipeline con remuestreo 0.2061), salida finita; el usuario confirmó que la muestra procesada se oyó. Comparación perceptual entre mezclas pendiente. | En curso: cálculo y reproducción puntual confirmados |

## Requisitos no funcionales

| ID | Descripción | Criterio / evidencia | Estado |
|---|---|---|---|
| RNF-001 | El benchmark debe ejecutarse en macOS Intel x86_64 usando CPU. | MacBook Pro 15,1, macOS 15.8.2, Python 3.9.6, PyTorch 2.2.2. | Cumplido |
| RNF-002 | Registrar CPU/GPU, versiones, memoria máxima, calentamiento y métricas por iteración. | JSON del benchmark; `htdemucs_6s`: RSS máx. 1.13 GB; calentamiento 21.67 s. | Cumplido |
| RNF-003 | No declarar viabilidad de audio en vivo a partir de RTF solamente. | Se reportan las limitaciones; no se midió calidad, captura ni salida de audio. | Cumplido |
| RNF-004 | La canción de Spotify no se descarga ni se escribe a disco. | Captura en arrays RAM y envío por pipe local; código sin rutas de escritura de audio. | Cumplido por inspección de código para el modo de prueba |
| RNF-005 | La captura y separación no deben insertar latencia en Ableton ni en sus entradas. | El audio de Live e instrumentos nunca entra al tap ni al worker; la app emite el audio procesado en el mismo dispositivo Focusrite. | Pendiente de prueba de ruta |
| RNF-006 | Un error de permiso/captura/worker no debe dejar Spotify silenciado. | Capturar sin mute en la primera etapa; para la etapa de sustitución, restaurar salida al detener/cerrar y disponer de fallback por bloque. | Pendiente |
| RNF-007 | La latencia inicial del prototipo se mide desde Play hasta primer audio de salida y queda fija sin backlog creciente. | Probar modo 1 s (~1.6 s estimado) y contexto 2 s (~2.8 s estimado); cifras son hipótesis de pipeline, no promesa hasta validación musical y sostenida. | Pendiente |

## Restricciones y supuestos

- StemKit usa Demucs para separar stems; su flujo actual recibe WAV completo y exporta stems.
- macOS ya comprobó mediante OBS que Spotify y Ableton se pueden capturar como aplicaciones separadas.
- La máquina de prueba es Intel con GPU AMD; el `torch` de StemKit en macOS se trata como CPU, no como aceleración ROCm.
- El benchmark sintético caracteriza coste computacional, no calidad en canciones reales.
- StemgenRT separa batería, bajo y voz; `otros` es residuo y no equivale a guitarra limpia.
- Para reproducir continuamente con una demora fija, el motor debe sostener RTF < 1. Los varios segundos aceptables para iniciar el audio no solucionan un motor que acumula retraso durante la canción.
- Core Audio Process Tap (macOS 14.2+) puede captar un proceso concreto y silenciar su salida original; se elegirá esta vía frente a ScreenCaptureKit para evitar salida original duplicada. macOS 15.8.2 está por encima del mínimo. El permiso de captura de audio del sistema debe solicitarse con explicación visible.
- El prototipo será una app auxiliar fuera del callback de Ableton. Emite el resultado al mismo dispositivo Focusrite utilizado por Live; no cambia el dispositivo por defecto, preferencias de Live ni `.als`. Capturar/emitir a ese dispositivo simultáneamente debe verificarse con Live abierto.
- La preferencia de entrada global de Live debe permanecer intacta. La pista dedicada al filtro no debe leer `Ext. In 1/2`, que son las entradas Focusrite de guitarra y micrófono. La arquitectura Mac prevista usa una app auxiliar propia con Core Audio Process Tap para Spotify, permiso TCC y `NSAudioCaptureUsageDescription`; emite por la salida Focusrite compartida con Live. La app auxiliar no está implementada ni validada.
- El audio del usuario se mantiene en anillo RAM acotado al contexto de 1–2 s y se descarta tras procesarlo; no se persisten canciones, entradas ni stems.
- El ensayo realizado: `htdemucs_6s`, CPU 4 hilos, contexto 8 s, salto 8 s, 2 iteraciones; mediana 11.49 s por ventana, RTF 1.44, memoria máxima 1.13 GB. El motor no alcanza tiempo real en esta estrategia.
- Alcance MVP acordado: cuatro controles (voz, bajo, batería y otros); guitarra separada queda para una iteración futura.
- Se acepta una demora de inicio de unos segundos, siempre que la salida se mantenga sincronizada y no vaya acumulando retraso.
- Queda abierta la ruta de retorno para sustituir la salida original sin duplicar Spotify y conservar Ableton directo.

## Decisiones aprobadas

- Mantener audio de prueba sintético en este primer benchmark.
- Usar entorno virtual local, con PyTorch 2.2.2 y Demucs 4.0.1 de acuerdo con la compatibilidad Intel de StemKit.
- El usuario autorizó avanzar el prototipo sin cambiar Ableton. La captura inicial usa ScreenCaptureKit para medir Spotify sin silenciarlo; el paso de inferencia envía una sola ventana PCM por pipe al worker, todavía sin reproducción. Core Audio Process Tap queda para la futura sustitución de la salida original.

## Preguntas abiertas de producto

- ¿La demora real del primer modo (~1.6 s) resulta cómoda para empezar a tocar, y qué tan aceptable es el modo de mayor contexto (~2.8 s)? El usuario confirmó salida audible en una muestra; falta valorar si los stems cambian lo suficiente y si los artefactos son aceptables.
- ¿Debe el audio filtrado entrar al master de Live, o alcanza con que la app lo reproduzca por la misma Focusrite? Decisión de esta etapa: salida directa al dispositivo, para no editar la sesión de Live.

## Seguridad y privacidad

No hay backend, credenciales, cuenta ni captura de pantalla/micrófono en este incremento. ScreenCaptureKit solicita permiso de captura de audio/pantalla para leer el proceso seleccionado; los buffers solo se usan para actualizar el medidor y no se guardan. La evaluación resumida de los 20 controles está en `README.md`.
