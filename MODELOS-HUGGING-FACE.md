# Separación en vivo: cinco alternativas para evaluar

¿Se puede mejorar la separación sin que la reproducción se atrase mientras se usa Ableton? Empezaría por comparar Mini-BS-RoFormer con el [perfil intermedio de XUMX](streaming-prototype/quality-beta/README.md) en la Mac Intel. Mantendría XUMX como referencia y dejaría la guitarra como prueba independiente.

Son propuestas, no resultados de TrackSeparator. Los tamaños y tiempos publicados corresponden a las fichas enlazadas. Antes de distribuir pesos, verificar la licencia del modelo original, la conversión y el motor por separado.

## Qué probar y cuándo descartar cada opción

1. **Calidad con cuatro pistas: [Mini-BS-RoFormer V2.5 GGUF](https://huggingface.co/cstr/mini-bs-roformer-GGUF).** Comparar Q8 (~50 MB) y Q4 (~37 MB) con [CrispASR](https://github.com/CrispStrobe/CrispASR) fuera de la app. Primero comprobar que el motor compile en Intel y permita reutilizar el modelo entre ventanas. Compartir el formato GGUF no implica que `stems.cpp` pueda ejecutarlo. Si Q4 reduce el tamaño pero no el tiempo por salto, elegir según calidad y memoria, no por el peso del archivo.

2. **CPU: [Spleeter 4 stems ONNX](https://huggingface.co/Best-Practice/spleeter-4stems-onnx).** La ficha informa 1,69 s para procesar 30 s en CPU, pero agrupa 512 cuadros con salto de 1024 muestras a 44,1 kHz: casi 12 s de audio por bloque. Medir las cuatro redes juntas, incluida la reconstrucción. Si se completan ventanas cortas con ceros, escuchar los bordes y comprobar cuánto trabajo se repite. Comparar también con [Spleeter Fast](https://huggingface.co/jenila-ai/spleeter-fast-onnx). No confundir estas exportaciones con SpleeterRT.

3. **Menor demora: [Open-Unmix Unidirectional](https://huggingface.co/shuoyang-zheng/Open-Unmix-Unidirectional).** El entrenamiento causal permite estudiar bloques pequeños sin depender de audio futuro. La [implementación para Max/MSP](https://github.com/jasper-zheng/open-unmix-maxmsp) requiere Apple Silicon. Antes de invertir en un port a Intel, confirmar que se puede conservar el estado entre bloques y reiniciarlo al cambiar de canción. Medir también el retardo del análisis y la síntesis.

4. **Guitarra y piano: [BS-RoFormer SW de seis pistas](https://huggingface.co/elicwhite/bs-roformer-sw-6stem-onnx).** La [investigación previa](RESEARCH-REALTIME-MODELS.md) ya detectó problemas de rendimiento con Stemyla. La prueba nueva sería aislar el costo de ONNX Runtime nativo, sin navegador. Con ventanas de 4 s y 25 % de solapamiento hay 3 s para producir cada entrega. Si se acumula atraso, reservarlo para archivos. También hay una [conversión GGUF no oficial](https://huggingface.co/studio409/BSRoformer-SW-6Stem-GGUF).

5. **Solo guitarra acústica: [Open-Unmix Guitar](https://huggingface.co/barvarvara/openunmix-guitar-ft).** Comparar la extracción desde la mezcla completa y desde `otros` de XUMX. En la segunda ruta, alinear la estimación y restarla de `otros` antes de sumar la nueva pista para no duplicarla. Probar pasajes sin guitarra para detectar falsos positivos. No asumir que separa guitarra eléctrica.

## Protocolo de comparación

- Usar los mismos fragmentos estéreo autorizados con pistas de referencia. Registrar equipo, sistema, hilos, motor, revisión de pesos, precisión, ventana y salto. Medir carga en frío por separado. No subir audio al repositorio.
- Comparar primero con XUMX intermedio (ventana de 4 s, salto de 2 s). Calcular `RTF = tiempo de procesamiento / duración de audio nuevo por salto`, incluyendo transformaciones y mezcla. Si cambia el salto, cambiar el denominador. Un RTF bajo no garantiza un arranque rápido.
- Medir demora hasta el primer audio y retardo estable de captura a salida. Durante 10 minutos con Ableton activo, registrar p95 por salto, cortes, crecimiento de la cola, CPU y memoria máxima. En Android repetir en un dispositivo físico y registrar temperatura y consumo.
- Comparar SDR por pista tras alinear las salidas. Escuchar también la mezcla con el bajo silenciado, los ataques de batería y las transiciones. Con todos los controles al 100 %, verificar reconstrucción; por sí sola no demuestra que las fuentes estén bien separadas.

**Criterio propuesto para pasar a una prueba en la app:** RTF mediano ≤ 0,5, p95 por debajo del salto, sin cortes ni cola creciente y una mejora audible o de latencia respecto de XUMX. Si solo mejora la calidad a costa de más demora, evaluarlo como perfil opcional, no como reemplazo predeterminado.
