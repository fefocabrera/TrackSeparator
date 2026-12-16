# Android · prueba de captura

Diagnóstico nativo, no mezclador. Requiere Android 14+ y la aprobación del aviso del sistema; elegí la pantalla completa si el selector da opciones. El permiso Android de audio es obligatorio para AudioPlaybackCapture; el código no usa el micrófono. No se solicitan fotogramas de video, no se guarda ni se envía audio.

Abrí esta carpeta en Android Studio con SDK 35, JDK 17 y Gradle 8.9, o ejecutá `gradle :app:assembleDebug` con ese entorno. Instalá el APK debug en un dispositivo. Iniciá la captura, reproducí primero audio conocido y permitido en otra app, volvé a la prueba dejando el audio en reproducción y comprobá **Audio detectado**. Pausalo y esperá **sin señal**, después **Detener**. Repetí con las fuentes que te interesen. Silencio no distingue entre audio pausado y audio bloqueado por el reproductor. La captura no cambia ni silencia la salida original.
