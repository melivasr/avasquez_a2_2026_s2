# SDRAM externa para el dataset MNIST

La SDR SDRAM de la DE1-SoC almacena el dataset que consume el acelerador. Tiene 64 MiB en un bus físico de 16 bits, con cuatro bancos de 8192 filas y 1024 columnas por fila. Se utiliza el mismo puerto físico para preparar el dataset por Virtual JTAG y para leerlo durante el entrenamiento.

## Arquitectura implementada

| Archivo | Función |
|---|---|
| [sdram_controller.sv](sdram_controller.sv) | Inicializa la SDRAM, programa el modo y emite los comandos físicos de lectura, escritura y refresco. |
| [sdram_dataset_interface.sv](sdram_dataset_interface.sv) | Expone el cursor MMIO, verifica el progreso de carga para aceptar el commit y entrega píxeles y etiquetas al acelerador. |
| [de1_soc_craft21.sdc](../board/de1_soc_craft21.sdc) | Describe el reloj reenviado a la SDRAM y las restricciones temporales de sus señales. |

La inicialización espera 2000 ciclos, emite `PRECHARGE ALL` y dos `AUTO REFRESH`, y configura CAS 2, ráfagas de ocho palabras para lectura y escrituras individuales. En operación se solicita un refresco cada 60 ciclos y se termina primero el acceso en curso. El núcleo usa 10 MHz derivados de `CLOCK_50 / 5` y la SDRAM recibe el reloj invertido. A esa frecuencia, la espera inicial nominal es de 200 µs y el controlador solicita refresco cada 6 µs. La espera a que termine un acceso puede alargar el intervalo entre refrescos. Las asignaciones de pines están en [de1_soc_craft21.qsf](../board/de1_soc_craft21.qsf).

## Máquinas de estados

### Controlador físico

![Máquina de estados del controlador físico SDRAM](../../docu/images/controlador_SRAM.png)

En `ACT` se abre la fila. En `COLUMNA` se emite `READ` o `WRITE` con autocierre de fila. La lectura captura ocho palabras consecutivas. La escritura transfiere una palabra y DQM permite enmascarar cada byte. Si vence el plazo de refresco durante un acceso, el controlador lo termina y refresca antes de aceptar la siguiente solicitud.

### Adaptador del dataset

![Máquina de estados del adaptador SDRAM para el dataset MNIST](../../docu/images/adaptador_SDRAM.png)

Un acceso MMIO a `SDRAM_DATA` mantiene Avalon en espera hasta completar ambas mitades. Durante `LOADX`, un acierto en la caché entrega el byte solicitado desde el bloque guardado. Ante un fallo, el adaptador pide una ráfaga alineada y usa el bloque recibido para responder a la solicitud.

## Registros y formato

Los píxeles de las primeras N imágenes ocupan los primeros `N × 784` bytes. Inmediatamente después vienen N etiquetas y el relleno necesario para completar la última palabra de 32 bits. Para 60 000 imágenes se transfieren 47 100 000 bytes (44,92 MiB), equivalentes a 11 775 000 palabras de 32 bits en cada pasada de carga o verificación. La dirección física de palabra se divide en banco `[24:23]`, fila `[22:10]` y columna `[9:0]`. El bit 0 de la dirección por byte selecciona el byte dentro de la palabra física.

El host declara el tamaño, escribe las palabras por el cursor y relee el contenido para compararlo con los IDX antes del commit. Cada palabra MMIO usa dos accesos de 16 bits en orden little-endian. Durante el entrenamiento, `LOADX` solicita bytes y el adaptador conserva el último bloque alineado de 16 bytes que leyó. El commit conserva su validez tras un reset SW0 mientras se mantiene la sesión con el diseño programado y la SDRAM cuando se recarga.

| Dirección por byte | Registro | Uso |
|---|---|---|
| `0x00010080` | `SDRAM_STATUS` | Bit 0 inicializada, bit 1 dataset válido, bit 2 adaptador ocupado o controlador no disponible. |
| `0x00010084` | `DATASET_SIZE` | Acepta de 1 a 60 000 imágenes, invalida la carga anterior y reinicia cursor y progreso. |
| `0x00010088` | `SDRAM_ADDR` | Cursor de byte alineado a cuatro bytes, de `0` a `0x03FFFFFC`. |
| `0x0001008C` | `SDRAM_DATA` | Lee o escribe una palabra de 32 bits y avanza cuatro bytes. Las escrituras del dataset son secuenciales. |
| `0x00010090` | `DATASET_COMMIT` | Acepta `1` si se completaron las escrituras del tamaño declarado. El host compara la relectura con los IDX antes de solicitar el commit. |

## Comprobación en placa

Para cargar y verificar MNIST, sigue el [flujo de Virtual JTAG](../Jtag/JTAG.md#uso-en-placa). 

Con el SOF programado y SW1 abajo durante la carga, puedes consultar el estado y cargar MNIST desde la raíz:

```bash
make -C DL/rtl fpga-info
make -C DL/rtl fpga-load-dataset DATASET_COUNT=60000
make -C DL/rtl fpga-info
```

Comprueba que el estado indique dataset válido y que la cantidad de imágenes coincida. SW0 reinicia el acceso, el cursor, el progreso y la caché del adaptador. El tamaño y el inicio de las etiquetas se conservan si el dataset llegó al commit. Para la corrida siguiente, restaura los pesos, sesgos y estados LFSR iniciales con `make -C DL/rtl fpga-configure RESTORE=...`.
