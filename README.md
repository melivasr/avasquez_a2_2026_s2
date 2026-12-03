# Entrenamiento de MNIST en CPU, GPU y FPGA

Proyecto de Arquitectura de Computadores II sobre paralelismo a nivel de datos.
Las cuatro implementaciones entrenan por SGD una red 784–128–64–10 para
clasificar dígitos de MNIST. Secuencial sirve de referencia para comparar los
tiempos y los resultados numéricos de SIMD, GPU y FPGA.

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
    ├── scripts/             # Automatización de mediciones y validación
    ├── data/mnist/          # Dataset MNIST en formato IDX
    ├── resultados/         # Resultados, metadatos y perfiles por implementación
    ├── defensa/             # Presentación web
    └── docu/                # Documentación
```

## Compilación y ejecución

Para ejecutar las pruebas desde la raíz se requiere Linux, GNU Make, Python 3,
un compilador C++17, Eigen y los archivos IDX en `DL/data/mnist/`. SIMD usa
AVX2 y GPU requiere OpenCL con FP64. Para FPGA se necesita la DE1-SoC
programada, Quartus Prime y una conexión Virtual JTAG.

### Benchmarks

Las mediciones principales usan 10 000 imágenes por época, 30 épocas y 20 repeticiones por defecto. Producen tiempos, throughput, speedup respecto a Secuencial, eficiencia paralela y resultados de aprendizaje.

```bash
make benchmark-sequential
make benchmark-simd
make benchmark-gpu GPU_P=128 GPU_P_BASIS="128 work-items del grupo OpenCL"
make benchmark-fpga
```

### Escalabilidad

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


## Resultados y documentación

Abre [DL/defensa/index.html](DL/defensa/index.html) en el navegador para consultar
las tablas y gráficas. Para publicar en la presentación las mediciones guardadas,
ejecuta `make report`.

- [Enunciado del proyecto](DL/docu/Proyectos_Arqui2_Proyecto_Grupal2_v3.pdf)
- [Red neuronal y entrenamiento](DL/docu/DOCUMENTACION.md)
- [Implementación SIMD](DL/simd/SIMD.md)
- [Arquitectura del acelerador FPGA](DL/rtl/arquitectura_acelerador.md)
- [ISA de Craft21](DL/rtl/cpu/isa.md), [microarquitectura](DL/rtl/cpu/microarquitectura.md) e [ISA del acelerador](DL/rtl/cpu/isa_acelerador.md)
- [SDRAM y carga de MNIST](DL/rtl/sdram/SDRAM.md), [protocolo Virtual JTAG](DL/rtl/Jtag/JTAG.md) y [guía de Virtual JTAG](DL/rtl/Jtag/Gu%C3%ADa%20Virtual%20JTAG.pdf)
- [Perfilado y Roofline](DL/docu/perfilado.md)
