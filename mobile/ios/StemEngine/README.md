# iOS · HTDemucs seis pistas opcional (motor, no mezclador)

Este componente implementa un adaptador **real** de inferencia local para
HTDemucs 6s. Recibe PCM estéreo autorizado y devuelve seis pistas:
batería, bajo, otros, voz, guitarra y piano. No captura, reproduce, descarga ni
busca canciones. No altera el audio del sistema. La prueba de captura iOS
restaurada desde `mobile/capture-probe` sigue siendo independiente, no carga
este motor por defecto ni tiene un modo de mezcla final de cuatro pistas.

El obstáculo para Spotify/YouTube sigue siendo el acceso legítimo a las muestras
y el reemplazo exclusivo de su salida. No se ofrece el nuevo motor como un
modo de streaming funcional hasta que exista una integración autorizada.

## Modelo opcional

- Modelo: HTDemucs 6s de Meta, exportación ONNX AudioWeb 3,9 s, almacenamiento de
  pesos FP16 y atención en bloques. No es el modelo experimental de 53 ms.
- Fuente: https://huggingface.co/Andremi/audioweb-models
- Revisión: `953d0a9e46fd364860c9413ee4c7a9aa4fbcae4b`
- Archivo: `demucs_htdemucs_6s_s39_fp16w_ca.onnx` (56.835.345 bytes).
- SHA-256: `761501fb6448709414eb4ce13d67dbd2866de165c94770c7d893d63b9ba0c2d1`.
- Pesos MIT: https://github.com/facebookresearch/demucs/blob/main/LICENSE.
  Crédito: Simon Rouard, Francisco Massa, Alexandre Défossez, *Hybrid
  Transformers for Music Source Separation*, ICASSP 2023.

Ejecutar `./fetch-model.sh` **solo cuando se necesite** una copia local del
modelo. El script valida la suma antes de mover el archivo. Los pesos no están
en Git y la app de diagnóstico no instala ninguna dependencia ni descarga el
modelo automáticamente.

## Dependencia nativa e integración futura

El motor usa C++17 y las API C/C++ públicas de
[ONNX Runtime](https://onnxruntime.ai/docs/install/), probadas aquí con 1.23.2.
En el destino iOS, agregar los archivos `TS6Engine.cpp`, `TS6Engine.h`,
`TS6DSP.hpp`, `TS6ModelAdapter.swift`; incorporar un XCFramework oficial de
ONNX Runtime (o paquete `onnxruntime-c` compatible, con los headers C++ de la
misma versión), configurar C++17 y el bridging header con
`#include "TS6Engine.h"`. La app de captura se genera y compila sin este
componente. La herramienta de build de ONNX Runtime también permite crear el
framework para iOS: https://onnxruntime.ai/docs/build/ios.html.

La interfaz Swift verifica SHA-256 y abre el modelo **únicamente cuando se crea
la instancia**. Execute en una cola serial de trabajo, no en el hilo de render
de audio. El formato de entrada es Float32 estéreo planar (L completo y R
completo), 171.990 muestras por canal a 44.100 Hz. El bloque de salida contiene
las seis pistas estereofónicas en el orden anterior. El motor hace padding
reflectante, STFT normalizado con Hann, inferencia y reconstrucción iSTFT,
sumando las ramas temporal y frecuencial. Ningún buffer se exporta de forma
automática. Los errores se propagan y la salida fallida se descarta.

Para una mezcla continua futura, el anfitrión necesita resamplear y formar
bloques con solapamiento/crossfade, respetar límites de memoria, y seleccionar
explícitamente este modo; no activar el modelo antes de que el usuario lo
seleccione ni sustituir el modo estándar cuando falle. Se requiere un origen
PCM autorizado y control del propio grafo de audio de reproducción. La prueba
de captura existente no proporciona ese control. No conectar este adaptador
al audio de otras apps de forma que eluda restricciones.

## Prueba reproducible con audio sintético

En un host con ONNX Runtime C++ instalado (headers y biblioteca de igual
versión; 1.23.2 probada):

```sh
./fetch-model.sh
cmake -S . -B build \
  -DONNXRUNTIME_INCLUDE_DIR=/path/to/onnxruntime/include \
  -DONNXRUNTIME_LIBRARY=/path/to/onnxruntime/lib/libonnxruntime.so \
  -DCMAKE_BUILD_TYPE=Release
cmake --build build --parallel
./build/ts6_smoke models/demucs_htdemucs_6s_s39_fp16w_ca.onnx
```

Se compara el STFT con una DFT independiente, verifica la reconstrucción en
la parte interior del bloque, la validación de tamaños/NaN/modelo ausente,
y ejecuta el modelo real sobre dos tonos sintéticos no musicales. Las seis
salidas deben tener el tamaño y contenido finito esperados. Esta comprobación
no mide calidad musical ni avala separación en tiempo real. Se probó en Linux,
no en un iPhone; **compilación Xcode, memoria, consumo y latencia del iPhone
están pendientes**. No copiar la medición de host a la ficha del dispositivo.
