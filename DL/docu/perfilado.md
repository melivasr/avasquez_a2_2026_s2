# Metodología de perfilado

Secuencial, SIMD y GPU se perfilan con los binarios originales de sus benchmarks. El lanzador verifica el SHA-256 del ejecutable, la precarga y el dataset. La carga principal es de 10 000 imágenes × 30 épocas, con calentamiento y 20 repeticiones por implementación. Las capturas especializadas se guardan aparte.

## ¿Qué se mide en cada plataforma?

| Implementación | Herramienta y métricas |
|---|---|
| Secuencial y SIMD | `perf stat`, con afinidad a CPU 0, recoge ciclos, instrucciones, IPC, referencias y fallos de caché y operaciones FP64 escalares y empaquetadas. La latencia de uso de cargas proviene de capturas PEBS separadas con `perf mem`. |
| GPU | Los eventos OpenCL miden la ejecución de `train`. VTune recoge ocupación de hilos XVE, actividad, espera y métricas L3 compatibles en tres capturas cortas. Xe aporta actividad por motor y muestras de frecuencia del GT cuando están disponibles. La latencia GPU por acceso y el conteo FP64 de hardware quedaron sin una medición validada. |
| FPGA | Los contadores de placa registran los ciclos de Craft21, los ciclos por fase y la actividad del acelerador. `quartus_stp` recupera los resultados por Virtual JTAG. El host cronometra por separado la carga, la verificación y la recuperación. |
| DRAM del sistema | Los contadores del controlador de memoria integrado (IMC) recogen lecturas y escrituras físicas durante cada corrida de CPU o GPU. Los controles de reposo permiten observar cambios en el tráfico de fondo. Los bytes del perfil se conservan tal como se midieron. |

Un hueco OpenCL inválido se registra aparte y permite conservar las duraciones de kernel que pasaron su propia validación. La ocupación XVE mide ranuras de hilos y se analiza por separado de la actividad de las unidades de ejecución.

El speedup divide el tiempo de Secuencial entre el de la implementación comparada para la misma carga y el mismo alcance. La eficiencia paralela divide ese speedup por el recurso declarado para cada implementación. En los perfiles de CPU y GPU, los denominadores son un hilo de referencia, cuatro carriles FP64 y 128 work-items lógicos, respectivamente. La escalabilidad se obtiene al variar el número de imágenes. La validación numérica compara pesos, sesgos, MSE y exactitud. En FPGA, también se comprueba la equivalencia exacta con el emulador Q20.

## ¿Cómo se construye el Roofline?

Para cada repetición se cuentan analíticamente las operaciones del entrenamiento. Una suma, resta, multiplicación o división cuenta como un FLOP por elemento y una FMA como dos. El conteo conserva las diferencias de trabajo entre implementaciones y excluye la llamada a `exp`. Los contadores FP64 de CPU quedan disponibles como una medición adicional del proceso.

Los puntos usan los FLOPs del entrenamiento, los bytes físicos globales de DRAM y el tiempo externo de la misma corrida. Con $F$ FLOPs, $B$ bytes y $t$ segundos, las tres magnitudes se calculan así:

```math
P = \frac{F}{t \cdot 10^9}, \qquad BW = \frac{B}{t \cdot 10^9}, \qquad I = \frac{F}{B}
```

El rendimiento $P$ se expresa en GFLOP/s, el ancho de banda $BW$ en GB/s y la intensidad $I$ en FLOP/byte. Las capturas L3, los bytes útiles y los tiempos exclusivos de kernel conservan su propio alcance.

Los techos de cómputo provienen de pruebas FP64 con FMA y los de memoria de capturas físicas con IMC. Se toma el máximo experimental válido de las pruebas seleccionadas. Con pico computacional `π` y ancho de banda `β`, la transición es `π/β`. La eficiencia Roofline divide el rendimiento observado por la envolvente `min(π, β × intensidad)`. La prueba del techo GPU emplea 32 768 work-items, mientras que `train` usa un grupo de 128.

## Cómo se ejecuta

Desde la raíz del repositorio y con acceso a los contadores de `perf`:

```bash
sudo -v
make profile-sequential
make profile-simd
make profile-gpu
```

Para una prueba corta de 100 imágenes × 2 épocas, con una repetición por implementación:

```bash
sudo -v && make PROFILE_SMOKE=1 profile-sequential profile-simd profile-gpu
```

Las copias verificadas de los binarios se pueden guardar en `DL/resultados-generados/binarios-originales/`. Si el lanzador necesita otra ubicación para el ejecutable original, se indica con `PROFILE_BIN`. Cada perfil guarda capturas crudas, metadatos, estadísticas y puntos Roofline en un directorio nuevo de `profiles/` o `gpu-profiles/`. Los diagnósticos GPU quedan en `gpu-auxiliar/`. `make report` se ejecuta únicamente cuando se quiere actualizar la página de defensa.
