# HTDemucs 6s: modo opcional y criterios de validación

El objetivo es ofrecer guitarra y piano independientes además de voz, bajo,
batería y otros, sin sustituir los modos existentes ni alterar la captura,
el enrutamiento, la letra o los acordes. El audio debe ser propio o autorizado.

- **Modo por defecto:** los mismos cuatro stems, pesos, controles, ventanas y
  ruta de procesamiento que antes. No cargar los pesos de seis stems hasta
  seleccionarlo; si no están disponibles, mantener el modo existente.
- **Modo opcional:** seis salidas reales de HTDemucs 6s, no dividir `otros`
  mediante filtros de frecuencia. `Otros` conserva el significado de residuo
  del modelo. Los seis controles solo se presentan cuando el motor elegido
  realmente los admite. No interpretar un fallback de cuatro pistas como seis.
- **Modelo:** HTDemucs 6s (Meta, licencia MIT), checkpoint original
  `5c90dfd2-34c22ccb.th`; conversión GGUF F16 distribuida por stems.cpp:
  `htdemucs_6s-27M-v1.0-F16.gguf`, 74.318.816 bytes, SHA-256
  `37f766646feb272ab022d83f054f0d395f7326915b3edd72535adb7c432aba13`,
  [publicación fijada](https://huggingface.co/thepatch/htdemucs-GGUF/tree/2108da44a1102a16b96046977fd4c079435a072c).
  Los pesos son modelos, no canciones; no se versionan binarios grandes en Git.
  El adaptador independiente de iOS usa la exportación ONNX AudioWeb 3,9 s
  del mismo modelo (véase [ficha y hash](../mobile/ios/StemEngine/README.md)).
- **iOS:** la integración del motor no convierte la prueba de captura en un
  producto de streaming: no hay una ruta pública verificada para reemplazar
  audio arbitrario de otras apps. La validación del motor debe usar una señal
  sintética o material autorizado suministrado por el usuario.

## Matriz de aceptación antes de reemplazar un modo o publicar un instalador

| Prueba | Resultado esperado |
| --- | --- |
| Instalación nueva en Windows, Mac y Android | Cuatro pistas activas por defecto; seis pistas no se cargan automáticamente. |
| Activar seis pistas con pesos válidos | Voz, bajo, batería, otros, guitarra y piano con control independiente. |
| Pesos ausentes, corruptos, cancelación o memoria insuficiente | Mensaje explícito y modo de cuatro pistas disponible; no aplicar una salida DSP como si fueran seis stems. |
| Cambiar de modo con captura detenida y empezar de nuevo | No quedan colas anteriores, controles invisibles ni estados obsoletos. |
| Ganancia unitaria de todos los stems | Salida finita, longitud esperada y reconstrucción de la mezcla original dentro de tolerancia. |
| Pruebas sintéticas de cada canal/gain y de orden del modelo | El control correcto afecta solo a la salida correspondiente. |
| Benchmark con ventanas y saltos reales | Reportar RTF, demora end-to-end, memoria y ventanas perdidas; no declarar éxito en tiempo real solo por compilar. |
| Regresión de cuatro pistas, letras, acordes y cerrar sesión | La experiencia previa sigue funcionando; no cambian los permisos, dispositivos ni la restauración de ruta. |
| Prueba física en el dispositivo y sistema objetivo | Verificar escucha continua y estados de error con material autorizado antes de marcar el modo como estable. |

La prueba sintética valida formatos, estados y cómputo. No demuestra fidelidad
musical, separación perfecta ni compatibilidad de captura de una fuente.

## Evidencia de la rama experimental

- macOS / worker común: salida PCM de cuatro pistas no unitaria idéntica byte por byte al worker anterior, y seis pistas probadas con pesos reales, señal sintética, mezcla unitaria, mute, guitarra/piano independientes y guía vocal. La preprueba de RTF impide iniciar captura con el modo nuevo si no sostiene el tiempo real.
- Windows: cinco comprobaciones de sesión/controles y dos de karaoke, más prueba nativa real del protocolo de seis y cuatro fuentes en host Linux. Se compiló el worker Windows x64 por compilación cruzada; el instalador requiere su CI en Windows.
- Android: compilación Java contra SDK 35, 37 comprobaciones JVM, prueba JNI con los dos GGUF verificados y compilación NDK para ARM64 y x86_64. APK 0.7.0-six-stems (versionCode 8) compilado: firma debug, badging, hashes del modelo de cuatro pistas/Whisper y alineación ELF/ZIP 16 KB verificados. El modelo de seis pistas no está incorporado ni se descarga hasta activar el modo. SHA-256 del APK local: `395b982485ee6632b7c129a2b9f695553d850d33b5ad243b752350d51f371eea`. Rendimiento, permisos y escucha en dispositivo físico pendientes.
- iOS: CMake Release con ONNX Runtime 1.23.2 e inferencia sintética real, seis salidas finitas y validación de formato; no integrado en el flujo de captura de otras apps. Compilación Xcode y prueba física pendientes.
