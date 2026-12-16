# Track Separator móvil · prueba de captura

Esto es un diagnóstico previo al mezclador. Usa la captura nativa de cada plataforma para comprobar qué audio entrega el sistema en un teléfono real. **Todavía no separa pistas, no genera letra o acordes y no sustituye el audio original.**

| Plataforma | Código | Requisitos de la prueba |
| --- | --- | --- |
| macOS | [streaming-prototype/quality-beta](../streaming-prototype/quality-beta) | Sin cambios |
| Windows | [windows](../windows) | Sin cambios |
| iOS | [mobile/ios](ios) | iOS 27, ScreenCaptureKit y selector del sistema |
| Android | [mobile/android](android) | Android 14+, MediaProjection y AudioPlaybackCapture |

No hay lista de aplicaciones permitidas por Track Separator. La prueba escucha el audio de reproducción que **el sistema y la fuente permitan capturar**. No pide acceso a Internet, no escribe ni transmite audio, no toma el micrófono y no intenta leer contenido protegido. iOS usa el selector de pantalla completa y descarta los fotogramas del sistema. Android no pide un flujo de video.

## Prueba en teléfono

1. En un dispositivo físico, empezá con una sesión sin música. Concedé la captura al sistema y comprobá que no hay señal. No actives el micrófono.
2. Reproducí audio propio o autorizado en otra app. Volvé al diagnóstico mientras sigue sonando. Confirmá que hay señal, pausá y verificá que desaparece.
3. Repetí con las fuentes que te interesen. Audio audible sin señal en la prueba indica que no llegó PCM utilizable durante ese ensayo; no identifica por sí solo el motivo.
4. Detené desde el sistema y confirmá que termina la sesión. Repetí con auriculares si esa es tu salida habitual.

**Capturar no equivale a redirigir.** Las APIs de [Apple](https://developer.apple.com/documentation/screencapturekit/capturing-screen-content-on-ios) y [Android](https://developer.android.com/media/platform/av-capture) documentan captura, no un reemplazo general de la salida de otras apps. iOS puede excluir el audio de esta app de la captura, no silenciar otras apps con esa opción. No intentamos silenciar ni pausar fuentes en el diagnóstico.

## Criterios para el mezclador

- Primero confirmar señal estéreo utilizable en ambos teléfonos, en segundo plano y con salidas reales. No considerar exitoso un test de compilación o simulador como prueba de captura.
- Probar por separado que la salida original no se duplica. Si no hay una ruta soportada para escuchar solo la mezcla, la captura puede servir para análisis de letra/acordes pero no reemplaza al mezclador de escritorio.
- Si esa ruta resulta viable, compartir interfaz y estado en Flutter y mantener los puentes de audio nativos. Mantener el PCM en el motor nativo, sin pasarlo por el puente de la UI. Comparar un separador móvil con la referencia de escritorio de cuatro pistas y medir latencia, memoria y temperatura sostenidas. El empaquetado de Python de escritorio no se traslada al teléfono.
- Validar Whisper local y comparar el estimador móvil de acordes con DeepChroma/CRF antes de afirmar paridad. No empaquetar ni distribuir pesos sin revisar sus licencias.

La compilación automatizada de estas pruebas no publica releases. El APK es de depuración; la compilación iOS sin firma no se instala en un iPhone.
