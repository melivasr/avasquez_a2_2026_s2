# Optimización del entrenamiento de redes neuronales mediante implementaciones en CPU, SIMD, GPU y un acelerador FPGA.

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

### Ejecución individual y checksum

Ejecuta desde la raíz el comando de la versión que quieras probar.

```bash
make run-sequential
make run-simd
make run-gpu
```

Las tres versiones usan 1 000 imágenes por época y 2 épocas por defecto e
imprimen `Checksum parametros:`. Puedes cambiar la carga con `IMAGES` y `EPOCHS`.

**FPGA con arranque manual**

Con la placa programada, baja SW1 y consulta el estado de SDRAM. Ejecuta la
carga solo si faltan imágenes o el conjunto de datos no es válido.

```bash
make fpga-info
make fpga-load IMAGES=1000
```

Si vas a repetir una corrida, sube y vuelve a bajar SW0 antes de configurar.
Las precargas predeterminadas deben corresponder al `.sof` programado. Si usas
otras, indica su prefijo con `RESTORE=/ruta/al/prefijo`.

```bash
make fpga-setup IMAGES=1000 EPOCHS=2
```

Sube SW1 para iniciar el entrenamiento. El siguiente comando espera hasta
120 segundos, guarda los parámetros finales e imprime `Checksum FPGA:`.

```bash
make fpga-checksum
```

`fpga-load` carga 1 000 imágenes por defecto. `fpga-setup` configura 1 000
imágenes por época y 2 épocas. Usa `IMAGES` en ambos si cambias la cantidad de
imágenes y `EPOCHS` en `fpga-setup` si cambias el número de épocas.

### Benchmarks

Las mediciones principales usan 10 000 imágenes por época, 30 épocas y 20 repeticiones por defecto. Producen tiempos, throughput, speedup respecto a Secuencial, eficiencia paralela y resultados de aprendizaje.

```bash
make benchmark-sequential IMAGES=10000 EPOCHS=30 REPETITIONS=20
make benchmark-simd IMAGES=10000 EPOCHS=30 REPETITIONS=20
make benchmark-gpu IMAGES=10000 EPOCHS=30 REPETITIONS=20 GPU_P=128
make benchmark-fpga IMAGES=10000 EPOCHS=30 REPETITIONS=20
```

`GPU_P=128` indica que la eficiencia paralela de GPU se calcula dividiendo el
speedup entre los 128 work-items (unidades de trabajo lógicas) de un grupo
OpenCL. El parámetro solo afecta el cálculo de la eficiencia.

### Escalabilidad

El barrido usa 100, 500, 1 000, 2 500, 5 000, 10 000, 20 000, 30 000 y 60 000 imágenes por época. Los comandos ejecutan 20 repeticiones de 5 épocas por cada tamaño.

```bash
make scalability-sequential EPOCHS=5 REPETITIONS=20
make scalability-simd EPOCHS=5 REPETITIONS=20
make scalability-gpu EPOCHS=5 REPETITIONS=20 GPU_P=128
make scalability-fpga EPOCHS=5 REPETITIONS=20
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
