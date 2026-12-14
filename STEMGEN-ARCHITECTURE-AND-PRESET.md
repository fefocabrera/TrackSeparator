# Arquitectura para StemgenRT + pista Spotify en Live

Fecha: 2026-11-06

## Qué significa “hacerlo como JBL”

JBL confirma que BandBox recibe audio por Bluetooth/USB-C, aplica STEM AI y deja ajustar guitarra, voz y otros; su app amplía las opciones. Un review describe unos segundos de demora inicial. La documentación pública no explica el modelo, el chip, el tamaño del búfer ni el código interno, así que no es posible copiar su implementación exacta. Lo que sí se puede reproducir legalmente es el patrón: captura continua → búfer de anticipación → inferencia causal/streaming → mezcla de stems sincronizados → controles persistentes.

## Candidatos de código encontrados

| Proyecto | Reutilidad | Qué aporta | Por qué no es la solución final todavía |
|---|---|---|---|
| StemgenRT (ya incorporado en este workspace) | Código de referencia con sus licencias (software MIT/AGPL por JUCE; pesos CC BY-NC-SA) | Plugin DAW causal por bloques, worker fuera del callback, buses/faders Drums/Bass/Vocals/Other | Modelo de cuatro salidas no separa guitarra. En el Intel de referencia el mejor RTF medido fue 1.64; no sostiene reproducción en vivo. |
| Unravel VST | GPL-3.0 | JUCE/VST3/AU en vivo, separación DSP armónico/transitorio/ruido, presets persistentes | No hace stems por instrumento. Puede servir de referencia para editor, parámetros y presets, pero sus clases de salida no deben llamarse batería/voz/guitarra. |
| demucs-rs | Revisar licencia y estado del repo antes de tomar código | Implementación HTDemucs en Rust/Metal, seis stems incluido guitarra y plugin | Su plugin es archivo→separación offline→reproducción por MIDI. No es una entrada continua desde Spotify. La ruta Metal no implica que la GPU AMD/Intel UHD de este Mac sea compatible o rápida. |
| SpleeterRT | GPL-3.0 | Arquitectura de plugin con stems de batería/bajo/voz/residuo y cola asíncrona | El diseño publicado admite alrededor de 6 s de latencia y no ofrece guitarra separada; no hay evidencia suficiente de rendimiento para este Mac. |
| Band-SCNet / RT-STT | Artículos científicos; código/pesos por verificar | Ideas de redes pequeñas, causales o por subbandas | Publicar pocos parámetros o pocos milisegundos en otra GPU no demuestra que funcione en este Intel. No apareció un checkpoint listo que cubra los stems buscados. |

## Arquitectura propuesta

### 1. Un wrapper de Ableton como pista preset

Entregar un `.als` de una sola pista para importar/copiar, que tenga:

- Nombre `Spotify Stem Filter`.
- Entrada estéreo externa configurable como BlackHole 1/2 (no Scarlett 1/2).
- Solo la entrada activada para monitorizar; armado de grabación apagado por defecto.
- StemgenRT insertado en esa pista y cadena activa solo ahí.
- Salida de pista al Master, sin enrutar de regreso a BlackHole.
- Ningún cambio al dispositivo de audio, sample rate, buffer o preferencias globales de Ableton.

La guitarra y el micrófono quedan en las entradas físicas Scarlett existentes y no pasan por el plugin. Ableton recibe Spotify de BlackHole como pista separada, mezcla Spotify procesado con instrumentos y entrega todo a Scarlett.

El preset actual del repo tiene `Ext In 1/2`, nombre “disabled” y el dispositivo StemgenRT; ese routing es frágil porque el identificador de entrada depende del dispositivo agregado de Live, y no tiene el comportamiento de instalación/control automático que se busca. Además, un `.als` no puede cambiar preferencias de audio ni garantizar cómo se mapean entradas en otro set. Hay que empaquetar y documentar el paso de importación y confirmar el nombre de entrada una vez en Live.

### 2. Plugin/control de stems

Una pista de preset no puede “manejar” el plugin fuera de esa pista ni añadirla a sets futuros automáticamente. El diseño sencillo y confiable es un rack de pista `.adg` que contenga la entrada/efecto/preset y controles de Live mapeados a sus macros. Sin Max for Live adicional, el VST no puede crear una pista, cambiar el routing de macOS ni administrar el set que lo contiene.

En StemgenRT, las cuatro macros/faders solo son significativas cuando el worker publica todas las separaciones a tiempo. Main permanece como mezcla con niveles de stems; en fallback el plugin entrega señal alineada sin separación. La interfaz debe mostrar claramente `Separación activa`/`Sin separación (bypass alineado)` y underruns. No debe presentar movimiento de fader como evidencia de stem válido.

### 3. Motor de audio

La captura por BlackHole ya probada es la ruta de menor riesgo en esta máquina. ScreenCaptureKit puede capturar directamente el audio filtrado por app, pero mover todo a una app nueva obliga a construir además monitoreo a Scarlett, control de latencia y permisos de captura. No ofrece por sí sola un motor de separación.

Para el efecto causal tipo JBL, la opción de código propio es conservar el camino de cola/estados persistentes de StemgenRT y reemplazar/optimizar el modelo bajo contrato compatible. Antes de usar un modelo diferente se necesitan pesos y licencia aptos para uso local, paridad numérica, calidad en canciones reales y medición sostenida de CPU en el hardware objetivo. Subir el búfer puede aumentar demora, pero no corrige un motor cuyo RTF sea mayor que 1.

Ruta alternativa: adaptar demucs-rs a reproducción anticipada de 2–6 segundos (capturar y separar ventanas/segmentos por adelantado, y mezclar salida con marcas de tiempo). Aunque no sea latencia baja, podría parecerse a BandBox al arrancar después de un pequeño offset. Pero esa adaptación aún necesita comprobar si la GPU AMD de este Mac ejecuta Metal/wgpu y alcanza RTF<1; el plugin anunciado es offline, así que no es integración directa.

## Plan de implementación por etapas

1. **Corregir producto/plugin actual:** renombrar o etiquetar de manera visible los controles como no operativos cuando el modelo no está calificado; conservar ruta seca alineada y faders en sus valores seguros. Añadir diagnóstico que distinga “modelo listo”, “worker al día” y “fallback”. No instalar esa variante sobre la instancia de Live durante el uso en vivo.
2. **Consolidar preset de pista:** reparar/generar un `.als` de pista Stereo BlackHole→plugin→Master, con monitoreo encendido y pista desarmada. Evitar incluir el set completo de Live y mantener fuera los tracks de instrumentos. El preset se importa manualmente en cada set nuevo.
3. **Medir el motor candidato:** primero comprobar en modo offline y luego capturar un flujo continuo de BlackHole, midiendo RTF, percentiles de bloque, underruns y latencia total. Reproducir muestras CC0 y comparar stems contra la mezcla. No usar material de Spotify en pruebas automatizadas ni grabarlo.
4. **Iterar modelo:** probar cuantización/optimización nativa solo si conserva separación audible; si no, probar motor alternativo de GPU. Guitarra independiente queda como modelo/stem aparte, no como filtro fijo de frecuencia.
5. **Instalación y aceptación:** instalar una copia versionada AU/VST3 sin reemplazar el bundle que funciona; cargarla en una sesión de prueba separada. Criterios: Spotify entra en BlackHole y sale procesado, no aparece en entradas Scarlett; guitarra/micrófono mantienen sus canales, no cambia preferencia/búfer/rate; los stems se oyen distintos y el modo fallback es visible; luego el usuario decide si llevarla a una sesión de práctica.

## Fuentes consultadas

- JBL describe en su soporte oficial la entrada Bluetooth/USB-C y los controles de stems de BandBox Solo; no publica su implementación interna: https://support.jbl.com/us/en/howto/bandbox-solo-how-to-enable-stem-ai-mnjdmlrnfn7-us/000054285.html
- Review reporta demora inicial de unos segundos, consistente con un búfer de anticipación, no con separación sin demora: https://www.guitarworld.com/gear/combo-amps/jbl-bandbox-solo-review
- Unravel (GPL-3.0), separación armónica/transitoria/ruido y presets JUCE: https://github.com/themightyzq/unravel-vst
- StemgenRT, streaming con buses y restricciones de calificación: https://github.com/sweetspotsoundsystem/stem-gen-rt
- demucs-rs documenta stems 4/6 y un plugin offline de carga de archivo: https://github.com/nikhilunni/demucs-rs
- Apple documenta ScreenCaptureKit como captura de contenido/audio seleccionado a CMSampleBuffer: https://developer.apple.com/documentation/screencapturekit/capturing-screen-content-in-macos

## Dictamen

La pista preset sí es viable y mantiene aislada la guitarra/micrófono. Un plugin no puede gestionar el resto de Live de forma automática por sí solo; el formato adecuado es un preset de pista/rack importable. La separación JBL-like es técnicamente plausible como streaming con algunos segundos de búfer, pero no queda probada en este Mac con el modelo actual. El siguiente paso útil es construir bien el preset y un modo de diagnóstico honesto, mientras se mide un candidato capaz de mantener RTF<1; no promover los faders actuales como solución hasta que pase esa medición y escucha.
