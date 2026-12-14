# Spotify Stem Filter para Windows

Beta para Windows 11 x64. Usa XUMX-SliCQ para ajustar bajo, voz, otros instrumentos y batería. La app de macOS sigue disponible como descarga separada. La guía de letra y acordes y los modos Refinado y HT híbrido quedan pendientes en Windows.

## Preparación

1. Instalá [Python 3.12 x64](https://www.python.org/downloads/windows/) con el lanzador `py`.
2. Instalá [VB-CABLE](https://vb-audio.com/Cable/) desde el sitio del fabricante. Windows pide autorización para instalar el controlador. Reiniciá si el instalador lo indica.
3. Extraé todo el ZIP y ejecutá **Start.cmd**. La primera vez instala las dependencias en esa carpeta y necesita Internet. El ZIP incluye el modelo de separación.
4. Poné música en Spotify o YouTube. En **Configuración → Sistema → Sonido → Mezclador de volumen**, asigná **CABLE Input** como salida solo para Spotify o el navegador. Si usás un navegador, esa ruta se aplica a todas sus pestañas. Dejá la salida predeterminada de Windows en los parlantes o la Scarlett.
5. En el filtro elegí **CABLE Output** como entrada y la Scarlett o los parlantes como salida. Pulsá **Iniciar filtro** y mové los controles de instrumentos. El búfer inicial predeterminado es de 2 segundos de audio ya procesado, más el tiempo de captura y cálculo.

Mantené la monitorización de Windows de **CABLE Output** desactivada para evitar escuchar la señal directa junto a la filtrada. Ableton puede seguir usando su dispositivo y su configuración habituales. Al terminar, volvé a asignar a Spotify o al navegador su salida habitual en el mezclador de Windows.

Si al conectar un dispositivo nuevo no aparece en la lista, cerrá la app y abrila de nuevo para que WASAPI vuelva a enumerar los dispositivos.

## Verificación en la PC

- Reproducí Spotify y bajá **Batería** o **Voz**. Debe cambiar una sola mezcla, emitida por la salida física elegida.
- Tocá en Ableton y verificá que su sonido continúe directo mientras cambiás los controles del filtro.
- Pausá y reanudá la canción, y después deten el filtro. Si hay cortes, anotá la salida elegida y el mensaje de estado.
