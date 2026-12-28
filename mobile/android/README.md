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

## 0.4 · HTDemucs local (experimental)

- **En vivo:** se mantienen los filtros DSP de 0.3. Son filtros, no separación neuronal. La pantalla indica a qué dispositivo Android rutea su mezcla. Android sigue controlando la ruta y no silenciamos, pausamos ni redirigimos el audio de otra app.
- **Prueba neuronal:** detené la captura. Elegí **Importar pesos HTDemucs** y seleccioná el mismo archivo `htdemucs-42M-v1.0-F16.gguf` que usa el escritorio, en su carpeta `models`. No vienen en el APK; podés copiar ese archivo desde tu PC o conseguir la misma variante en [thepatch/htdemucs-GGUF](https://huggingface.co/thepatch/htdemucs-GGUF). La app valida el tamaño y SHA-256 `0531c009533f69d292f71263815d447ce23224062fbf6335db19d3577efb87c7` y lo conserva localmente.
- Elegí **Separar WAV local** y abrí un WAV PCM estéreo, 16 bits, 48 kHz, de tu propiedad o autorizado. Procesa hasta los primeros siete segundos, mide el tiempo y permite elegir Bajo, Voz, Otros y Batería para escuchar. El WAV no se sube ni se guarda en la app. La reproducción neuronal es local, no un reemplazo de la captura de otra app.
- **RTF** es tiempo de cómputo dividido por duración del audio; menor a 1 es condición necesaria pero no suficiente para sostener el procesamiento en vivo. La medida incluye carga de modelo y primera inferencia. No se verificó aún rendimiento ni calidad en un celular.

### Compilar el APK experimental en Windows

`build-neural.ps1 -Toolchain <ruta>` espera en esa carpeta un `sdk` con CMake 3.22.1 y NDK 27.2.12479018. Compila ambos ABI contra stems.cpp v0.1.10 y su GGML publicado y verificado por commit, aparte del motor de transcripción. Al ejecutar Gradle, pasá `-PneuralLibs=<ruta>/neural-libs` para empaquetar el JNI. Sin ese parámetro se compila la variante de captura DSP, sin modo neuronal.

## 0.5 · prueba integrada, sin descarga ni importación de modelos en el teléfono

Esta versión reemplaza la importación manual de pesos de 0.4. El APK completo incluye Whisper y HTDemucs F16 (pesos MIT, LICENSE/NOTICE incluidos), compilados para ARM64 y x86_64. El checkpoint HTDemucs de escritorio se verifica por SHA-256 en Gradle y al extraerlo al almacenamiento privado; no se añade el GGUF a Git. Hace falta espacio libre para el APK y la copia privada de los pesos (~105 MB). La separación usa CPU local, no requiere internet.

1. Abrí la app y pulsá **Probar HTDemucs con señal sintética**. Esperá el tiempo de inferencia, elegí pistas y escuchá. No necesitás ningún archivo ni otra app.
2. Para audio propio o autorizado, elegí **Escuchar mezcla de prueba**, activá **HTDemucs en vivo (experimental)**, elegí ventana de 2, 4 o 6 s, iniciá captura y concedé el permiso Android. Reproducí audio que legalmente puedas procesar y que la app de origen permita capturar. Volvé a Track Separator y observá acorde, guía, ruta, RTF, demora y ventanas omitidas; probá Bajo, Voz, Otros, Batería. No se intenta silenciar ni cambiar la ruta de otra app.
3. El modo neuronal emplea un contexto residente y colas de una ventana de captura pendiente y una salida pendiente, más las ventanas en curso. Los bloques disjuntos pueden tener discontinuidades; si no alcanzan CPU/tiempo, se omiten ventanas en vez de acumular audio. El indicador RTF de inferencia excluye la carga inicial; la demora depende también del tamaño de ventana y cola. Si falla, vuelve a DSP con indicación; si es lento o tiene cortes, desactivá HTDemucs para usar DSP. La continuidad y exclusividad **no están validadas** en Android físico.
4. El botón WAV local sigue disponible para una prueba con archivo autorizado. Las pistas son cuatro; Otros no es guitarra aislada. La prueba no usa reconocimiento de tipo de instrumento adicional.

Compilación: usá build-neural.ps1 como arriba y pasá -PneuralLibs con las bibliotecas generadas. Opcionalmente pasá -PhtdemucsFile con el archivo oficial que ya tenés; Gradle usa el mismo hash fijado tanto para copia local como para descarga de compilación desde la revisión identificada. Sin JNI no se activa HTDemucs, aunque el asset exista. La fuente del modelo es https://huggingface.co/thepatch/htdemucs-GGUF/tree/2108da44a1102a16b96046977fd4c079435a072c. Cita: Rouard, Massa y Défossez, Hybrid Transformers for Music Source Separation, ICASSP 2023.

## 0.6 Studio Beta — mezcla simplificada

- Pantalla principal como escritorio: iniciar/detener, cuatro pistas, estado de captura y letra/acordes.
- Iniciar mezcla solicita el consentimiento de Android y activa la separación neuronal incluida si está disponible.
- Usá audio propio o autorizado. Si la fuente no permite capturarlo, la pantalla indica falta de señal. Android puede seguir reproduciendo la fuente original junto a la mezcla.
- Los controles de pistas son activar/silenciar, no faders de ganancia. Si falla HTDemucs se detiene la escucha filtrada; no se presenta DSP o audio directo como separación de instrumentos.
- Elegí el idioma de transcripción antes de iniciar. El panel Ajustes y diagnóstico contiene ventana, DSP, ruta, RTF y pruebas locales.
- APK experimental; el funcionamiento y la experiencia visual requieren prueba en Android físico. El certificado de debug generado por CI puede diferir del de instalaciones anteriores.

## Modo opcional HTDemucs de seis pistas

El modo inicial sigue siendo el HTDemucs de cuatro pistas incluido en el APK, sin cambios de pesos ni tamaño. En **Ajustes y diagnóstico → Modelo → Cambiar**, podés elegir seis pistas antes de iniciar la captura. La app solicita confirmación para descargar una sola vez **74,318,816 bytes** de pesos (no se descarga ninguna canción), valida su tamaño y SHA-256 y conserva una copia verificada en el almacenamiento privado. Una vez preparados, no necesitan conexión. Se puede volver a cuatro pistas desde el mismo botón sin volver a instalar ni descargar nada. El mezclador agrega Guitarra y Piano independientes; Otros es el resto de la mezcla. Las pruebas sintética y WAV también usan el modelo seleccionado. No se transmiten muestras de audio y siguen vigentes los permisos y restricciones de captura de Android: la fuente original puede seguir sonando.

El modelo experimental usa HTDemucs 6s MIT, revisión GGUF de stems.cpp `2108da44a1102a16b96046977fd4c079435a072c`, archivo `htdemucs_6s-27M-v1.0-F16.gguf`, SHA-256 `37f766646feb272ab022d83f054f0d395f7326915b3edd72535adb7c432aba13`. Los pesos no se incorporan al APK ni al repositorio. La velocidad y calidad de audio en un Android físico siguen pendientes de prueba; no se garantiza tiempo real ni separación perfecta.

`neural/tests/StemModeCheck.java` verifica mezcla y máscaras; `ModelWeightsCheck.java` verifica caché, errores e interrupciones con bytes sintéticos; ambos se ejecutan en CI. `NeuralHostCheck.java` es una prueba JNI opcional usando solo tonos artificiales, un build del JNI para el sistema anfitrión y las dos rutas de pesos verificados.
