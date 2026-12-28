# iOS · Diagnóstico de audio del dispositivo

Prueba nativa de ScreenCaptureKit para **iOS 27 o posterior**. Indica si llegan muestras PCM audibles al iniciar una sesión de pantalla completa con el selector del sistema. El modo de medidor no registra ni exporta las muestras y descarta los cuadros de video. Las pruebas opcionales reproducen una copia temporal o un tono; algunos modos experimentales requieren permiso de micrófono con entrada silenciada y pueden atenuar o pausar otras apps. Utilizar únicamente señales sintéticas o audio autorizado. No existe un reemplazo exclusivo de la salida validado. Algunas fuentes protegidas pueden entregar silencio o no estar disponibles.

## Compilar e instalar

Requiere Xcode 27 y XcodeGen 2.49.1. Desde este directorio:

```sh
xcodegen generate
xcodebuild -project TrackSeparatorCaptureProbe.xcodeproj \
  -scheme TrackSeparatorCaptureProbe -configuration Debug \
  -sdk iphonesimulator CODE_SIGNING_ALLOWED=NO build
```

La compilación de simulador comprueba el código, no la captura real. Para probar, abrí el proyecto generado en Xcode, elegí tu equipo de firma y tu iPhone real con iOS 27, y ejecutá el target. Si el identificador de aplicación ya está en uso, elegí uno propio en la configuración local de firma.

1. Tocá **Iniciar captura** y aceptá la sesión de pantalla completa.
2. Probá primero audio no protegido y comprobá si indica **Audio detectado**. Un audio corto que siga sonando al volver a la app permite ver el indicador. El silencio puede significar que la fuente se pausó, quedó protegida o nunca se recibieron datos compatibles.
3. Repetí con tus fuentes y anotá si el reproductor original sigue sonando, si el indicador responde y si la captura se mantiene al cambiar de app.
4. Detené desde la app o desde el indicador de captura de iOS. Comprobá que el medidor quede en cero.

No es todavía el mezclador ni valida que iOS pueda reemplazar el audio original. Referencia: [Capturing screen content on iOS](https://developer.apple.com/documentation/screencapturekit/capturing-screen-content-on-ios).

## Prueba personal sin Xcode local
El workflow publica un artefacto de CI con la IPA sin firma. No se instala directamente. En un iPhone con iOS 27, se puede intentar firmarla e instalarla para desarrollo con [AltStore Classic desde una Mac](https://faq.altstore.io/altstore-classic/how-to-install-altstore-macos). El usuario debe iniciar sesión él mismo, habilitar Modo de desarrollador y elegir la IPA en Mis apps. No se debe compartir la contraseña ni el código de verificación. La compatibilidad con el dispositivo, la firma y la señal quedan por verificar.

## Motor opcional de seis pistas

El código de inferencia local HTDemucs 6s está en [StemEngine](StemEngine/README.md).
Es un componente independiente para muestras PCM autorizadas, todavía **no
conectado al diagnóstico de captura ni a Spotify/YouTube**. No introduce
descargas, cambios en el flujo de captura ni reproducción en la prueba existente.
