# Changelog

Los cambios funcionales se registran después de implementarse y validarse. No hay releases.

## Unreleased

- Modo experimental HTDemucs 6s en macOS, Windows y Android, con guitarra y piano independientes y sin reemplazar los modos predeterminados de cuatro pistas. Se conserva la captura existente; Android descarga los pesos adicionales solo por selección explícita. iOS recibe un adaptador PCM de seis pistas independiente del diagnóstico, sin resolver la captura y sustitución de Spotify/YouTube. Pruebas sintéticas de inferencia real y regresión de los protocolos aprobadas en Linux; quedan compilación/empaquetado y validación física por plataforma antes de publicar instaladores.

- Añadida consistencia de mezcla tras la inferencia: se normalizan las cuatro máscaras para reconstruir el audio original al 100% y mantener solo los cambios solicitados por faders. Verificación sintética: salida finita y error RMS 3.2e-5 en modo unity. No cambia el modelo ni corrige una etiqueta de fuente equivocada; la mejora de batería sigue requiriendo otro estimador o evaluación de calidad con música.
- Corregido el arranque de Spotify Stem Filter Beta: se recuperaron desde el repositorio oficial el ONNX realtime de xumx-SliCQ y su JSON de configuración; el ONNX coincide con el SHA-256 esperado. La app ahora incluye ambos recursos y los busca dentro del bundle en vez de depender de `/private/tmp`. La carga del worker volvió a pasar (12.52 s en esta ejecución); captura/sonido en vivo siguen pendientes de validación.
- Inspeccionada la sesión abierta de Live 12: la pista `Spotify Stem Filter` tiene `Ext. In 1/2` y `Monitor In`, igual que comparte las dos entradas Focusrite con las pistas de guitarra/micrófono. Esto no captura Spotify y puede procesar esas entradas. El VST x86_64 ya está instalado y coincide con el build local; BlackHole no está habilitado como entrada separada de Live. No se modificó Live. Documentada la ruta necesaria por agregado y el estado no calificado del motor IA a 48 kHz/512.
- Agregado modo `--infer-once` que captura una ventana de Spotify en RAM, carga xumx-SliCQ ONNX CPU, remuestrea a 44.1 kHz, mezcla los cuatro stems mediante ganancias y devuelve métricas JSON. No guarda ni reproduce la mezcla. RTF sintético 0.678 y RTF 0.3676 con una ventana real de Spotify. Requisitos RF-010 y RNF-004.
- Verificada la inferencia con 1 s real de Spotify: modelo xumx-SliCQ, batería a cero, RTF 0.3676, salida finita, pico RSS 517.1 MB. Aún falta evaluación auditiva; no se envió audio a salida. Requisito RF-010.
- Agregada prueba `--infer-listen`: captura una ventana corta en RAM, separa con xumx-SliCQ, devuelve el PCM temporalmente por pipe y lo reproduce por la salida actual solo después de que el usuario pausa Spotify. No guarda audio ni cambia Ableton o el dispositivo de salida; falta la prueba auditiva del usuario.
- La escucha ya no depende de leer Enter desde la terminal: avisa que se pause Spotify y reproduce automáticamente la muestra tras cinco segundos.
- Corregida la reproducción de muestra: el API async de `AVAudioPlayerNode.scheduleBuffer` esperaba la finalización antes de iniciar el player, por lo que no se oía audio. Ahora se agenda mediante callback antes de `play()`.
- El usuario confirmó que la muestra de Spotify procesada se oyó. Para el bloque de 2 s, xumx-SliCQ informó 0.4025 s de inferencia, 0.2061 de RTF incluyendo remuestreo de salida, salida finita y 518.1 MB de RSS máximo; la carga del modelo fue 16.3327 s. Esto confirma reproducción puntual, no calidad percibida ni operación continua.
- Agregado `--infer-compare`: una sola captura RAM produce cuatro previews comparables (mezcla completa, sin batería, sin bajo, sin voz) reconstruidos desde la misma inferencia. Pendiente de escucha del usuario.
- Agregada prueba de consola para macOS Intel que mide solo el audio de Spotify con ScreenCaptureKit, sin cambiar la salida ni guardar muestras. El usuario confirmó nivel RMS variable y bloques crecientes. Requisitos RF-007–008.
- Corregida lectura de bloques CoreMedia: ahora acepta `noErr` al consultar el tamaño de `AudioBufferList` con puntero nulo, muestra el conteo de bloques recibidos y reporta formatos no reconocidos. Compila; falta confirmar el nivel con Spotify en ejecución.
- Agregado benchmark local de xumx-SliCQ con reconstrucción fusionada en dominio de coeficientes; RTF sintético menor que 1 desde bloques de 1 segundo. No implica calidad de separación ni streaming musical validado.
- Agregado benchmark local de ventanas solapadas para Demucs 6-stem y documentación del resultado de rendimiento en Mac Intel.
- Resultado: el modelo no sostiene tiempo real con la estrategia medida; no hay todavía separación ni playback en vivo.
## 2026-11-12

- Agregada primera app beta macOS independiente con faders de bajo/voz/otros/batería, selección de salida, Core Audio Process Tap, mute/restauración de Spotify y worker xumx-SliCQ persistente con ventanas solapadas. Bundle compilado y firmado ad-hoc; protocolo verificado con PCM sintético (768 000 bytes finitos). Captura real, calidad y continuidad aún no calificadas.
- Corregida la arquitectura de integración: un VST alojado por Ableton no puede incluir `NSAudioCaptureUsageDescription` en el `Info.plist` del host para pedir permiso TCC de Core Audio Tap. Se planifica un proceso auxiliar macOS con permiso propio, captura selectiva y salida a la Focusrite compartida. No se instaló un plugin nuevo ni se modificó Ableton.
- Actualizada la guía de prueba para eliminar el ruteo por agregado que el usuario rechazó. Se documenta la arquitectura prevista de Core Audio Process Tap y los límites actuales: el VST instalado todavía no recibe Spotify ni usa xumx-SliCQ. Sin cambios en Ableton ni en el plugin instalado.

