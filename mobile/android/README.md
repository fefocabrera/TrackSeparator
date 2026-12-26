# TrackSeparator para Android · beta en vivo

Requiere Android 14 o posterior. Captura audio de reproducción autorizado con MediaProjection. La mezcla y los acordes se calculan localmente, sin micrófono ni archivos de audio.

1. Tocá **Iniciar captura**, concedé el permiso de audio y aceptá el diálogo de Android.
2. Reproducí audio que la app fuente permita capturar. Comprobá que aparezca **Audio detectado**.
3. Activá **Escuchar mezcla de prueba** y elegí entre audio directo, centro y laterales, o graves, medios y agudos. El medidor de acordes muestra tríadas mayores y menores estimadas antes de aplicar los controles.
4. Tocá **Detener**. Probá también detener desde el indicador del sistema y verificá que termine la salida de TrackSeparator.

Android puede seguir reproduciendo la fuente junto a la mezcla. Probalo primero a volumen bajo y repetí con auriculares y Bluetooth. Esta beta funciona sin PC. Incluye filtros DSP, detección básica de tríadas y transcripción opcional de la mezcla con Whisper Base Q5_1 en el dispositivo. Elegí el idioma antes de iniciar. Queda pendiente portar los separadores neuronales.

## Compilar

Usá Android Studio con JDK 17, SDK 35, NDK 27.2, CMake 3.22.1 y Gradle 8.9. La primera compilación descarga whisper.cpp y sus pesos con verificación SHA-256. Desde este directorio:

```sh
gradle :app:assembleDebug
```

El APK de desarrollo queda en `app/build/outputs/apk/debug/app-debug.apk`.

## Identificación y letra sincronizada

En **Catálogo autorizado**, podés habilitar LRCLIB o una URL HTTPS compatible y dar acceso a las sesiones multimedia. Solo se consultan título y artista cuando hay una única sesión reproduciendo, y se usa la posición publicada por el reproductor para mostrar la letra. Un proveedor compatible devuelve JSON con `title`, `artist` y `lrc`. Usá el catálogo con letras que puedas mostrar.

Para usar una letra autorizada sin Internet, tocá **Elegir letra LRC**. Usá **Marcar inicio de la canción** y los botones de un segundo para ajustarla al audio en vivo. La búsqueda por huella de ShazamKit en Android requiere el SDK y credenciales de Apple. Esta beta aún no incluye esa integración.
