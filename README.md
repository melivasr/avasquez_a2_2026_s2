# Entrenamiento de MNIST en CPU, GPU y FPGA

Proyecto de **Arquitectura de Computadores II** sobre paralelismo a nivel de datos. Las cuatro implementaciones entrenan por SGD una red **784–128–64–10** para clasificar dígitos de **MNIST**. Secuencial sirve de referencia para comparar los tiempos y los resultados numéricos de SIMD, GPU y FPGA.

[Presentación de resultados](DL/defensa/index.html) · [Comandos de medición](#benchmarks-y-escalabilidad) · [Documentación del proyecto](#documentación-del-proyecto)

| Implementación | Plataforma |
| --- | --- |
| Secuencial | CPU, referencia FP64 para medir speedup y diferencias numéricas. |
| [SIMD](DL/simd/SIMD.md) | CPU, entrenamiento FP64 con intrinsics AVX2 de cuatro carriles. |
| GPU | Intel Arc, entrenamiento FP64 con OpenCL. |
| [FPGA](DL/rtl/arquitectura_acelerador.md) | DE1-SoC con Altera Cyclone V 5CSEMA5F31C6N, acelerador en punto fijo Q20 y control mediante Craft21. |

## Estructura

```text
.
├── Makefile                 # Benchmarks, perfilado, escalabilidad y validación
└── DL/
    ├── src/                 # Secuencial y emulador Q20
    ├── simd/                # Implementación AVX2
    ├── gpu/                 # Implementación OpenCL
    ├── rtl/                 # FPGA, proyecto Quartus y scripts Virtual JTAG
    ├── scripts/
    │   ├── experimentos.py  # Entrada de los comandos del Makefile principal
    │   ├── dlp_experimentos/ # Medición, perfilado y reporte
    │   ├── fpga/            # Preparación de Quartus, simulación y ajustes
    │   └── roofline/        # Medición de techos de CPU
    ├── data/mnist/          # Dataset MNIST en formato IDX
    ├── resultados/         # Resultados, metadatos y perfiles por implementación
    ├── defensa/             # Presentación web
    └── docu/                # Documentación
```

## Requisitos

Ejecuta los comandos desde la raíz. Se requiere Linux, GNU Make, Python 3, un compilador C++, Eigen y los archivos IDX de MNIST en `DL/data/mnist/`. SIMD requiere AVX2 y GPU necesita un controlador OpenCL con FP64. El perfilado usa `perf` y acceso a los contadores IMC (controlador de memoria integrado). VTune con Metrics Discovery permite obtener ocupación y otros contadores de GPU cuando están disponibles. FPGA requiere la placa física programada, Quartus Prime y conexión Virtual JTAG.

## Benchmarks y escalabilidad

Las mediciones principales usan 10 000 imágenes por época, 30 épocas y 20 repeticiones por defecto. Producen tiempos, throughput, speedup respecto a Secuencial, eficiencia paralela y resultados de aprendizaje.

```bash
make benchmark-sequential
make benchmark-simd
make benchmark-gpu GPU_P=128 GPU_P_BASIS="128 work-items del grupo OpenCL"
make benchmark-fpga
```

Para medir cómo cambia el desempeño con el tamaño del dataset, usa los siguientes comandos. El barrido va de 100 a 60 000 imágenes por época y mantiene 5 épocas por tamaño. `IMAGES_LIST`, `EPOCHS` y `REPETITIONS` permiten seleccionar otra carga.

```bash
make scalability-sequential
make scalability-simd
make scalability-gpu GPU_P=128 GPU_P_BASIS="128 work-items del grupo OpenCL"
make scalability-fpga
```

En FPGA, consulta primero el estado de la placa. Si necesitas preparar SDRAM para el barrido completo, carga y verifica las 60 000 imágenes antes de medir.

```bash
make -C DL/rtl fpga-info
make -C DL/rtl fpga-load-dataset DATASET_COUNT=60000
make -C DL/rtl fpga-info
```

## Perfilado y Roofline

El perfilado reutiliza los ejecutables originales de los benchmarks y comprueba su SHA-256 junto con la precarga y el dataset. Guarda las copias locales en `DL/resultados-generados/binarios-originales/` o indica una copia verificada con `PROFILE_BIN=/ruta/al/binario`. El acceso a IMC se autentica con `sudo -v` en la terminal.

Prueba corta de **100 imágenes × 2 épocas**, con una repetición por implementación:

```bash
sudo -v && make PROFILE_SMOKE=1 profile-sequential profile-simd profile-gpu
```

Perfilado completo, con 20 repeticiones válidas por implementación:

```bash
sudo -v && make profile-simd IMAGES=10000 EPOCHS=30 REPETITIONS=20
sudo -v && make profile-gpu IMAGES=10000 EPOCHS=30 REPETITIONS=20
sudo -v && make profile-sequential IMAGES=10000 EPOCHS=30 REPETITIONS=20
```

| Plataforma | Cómo se obtienen las métricas |
| --- | --- |
| CPU | `perf stat` mide ciclos, instrucciones, operaciones FP64 y eventos de caché. Las capturas PEBS archivadas aportan latencia de uso de cargas. |
| GPU | Los eventos OpenCL miden los tiempos de `train`. Xe y VTune aportan contadores compatibles en diagnósticos separados de las 20 repeticiones principales. |
| CPU y GPU | `perf stat` lee los contadores IMC para medir lecturas y escrituras de DRAM global. El Roofline combina esos bytes, el intervalo externo y los FLOPs analíticos del entrenamiento. |
| FPGA | El benchmark físico recoge ciclos de Craft21, ciclos por fase y actividad del acelerador mediante `quartus_stp` y Virtual JTAG. La carga del dataset y la recuperación de resultados se cronometran por separado. |

Cada perfil completo genera sus CSV y estadísticas. Al completar los tres lotes compatibles se genera también la comparación conjunta. El tráfico IMC incluye la actividad de toda la computadora. Los tiempos de entrenamiento, de kernel y de ejecución externa se guardan con sus respectivos alcances.

## Validación y presentación

```bash
make validate-simd
make validate-gpu
make validate-fpga
```

Estos comandos comparan los resultados numéricos con Secuencial. La validación FPGA también verifica los parámetros Q20 contra el emulador.

Abre [la presentación de resultados](DL/defensa/index.html) en el navegador para consultar las tablas y gráficas. Ejecuta `make report` cuando quieras publicar en la página las mediciones guardadas.

## Documentación del proyecto

| Tema | Qué puedes consultar |
| --- | --- |
| [Enunciado](DL/docu/Proyectos_Arqui2_Proyecto_Grupal2_v3.pdf) | Objetivos y requisitos del proyecto. |
| [Red y entrenamiento](DL/docu/DOCUMENTACION.md) | Fundamentos de la red neuronal y del algoritmo de entrenamiento. |
| [SIMD en CPU](DL/simd/SIMD.md) | Distribución de los pesos, recorrido por columnas y diagramas de los kernels AVX2. |
| [Arquitectura del acelerador](DL/rtl/arquitectura_acelerador.md) | Integración en la DE1-SoC, unidades de cómputo y flujo de entrenamiento en FPGA. |
| Craft21 | [ISA del procesador](DL/rtl/cpu/isa.md), [pipeline y microarquitectura](DL/rtl/cpu/microarquitectura.md) e [ISA del acelerador](DL/rtl/cpu/isa_acelerador.md). |
| Memoria y comunicación | [Controlador SDRAM y carga de MNIST](DL/rtl/sdram/SDRAM.md), [protocolo Virtual JTAG](DL/rtl/Jtag/JTAG.md) y [guía de Virtual JTAG](DL/rtl/Jtag/Gu%C3%ADa%20Virtual%20JTAG.pdf). |
| [Perfilado](DL/docu/perfilado.md) | Contadores, ventanas de medición y cálculo del Roofline. |
