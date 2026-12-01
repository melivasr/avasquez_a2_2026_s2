# Virtual JTAG de Craft21

Esto configurar y controlar la FPGA DE1-SoC desde el host
mediante un cable USB-Blaster. El módulo [jtag.sv](jtag.sv) adapta Virtual
JTAG a la interfaz Avalon-MM del top integrado, de modo que Tcl pueda leer y
escribir registros MMIO sin modificar el núcleo de Craft21.

El diseño usa una instancia Virtual JTAG con IR de dos bits. JTAG proporciona
TCK independiente de CORE_CLK; los módulos sincronizan las solicitudes y
confirmaciones entre ambos dominios.

## Archivos principales

| Archivo | Función |
|---|---|
| [vJtag.sv](vJtag.sv) | Instancia la IP Virtual JTAG y separa TCK, TDI, TDO e IR |
| [connect.sv](connect.sv) | Implementa el protocolo de transacciones individuales |
| [connect_bloques.sv](connect_bloques.sv) | Implementa lecturas y escrituras de bloques |
| [jtag.sv](jtag.sv) | Convierte solicitudes JTAG en accesos Avalon-MM |
| [leer_resultados_jtag.tcl](leer_resultados_jtag.tcl) | Identifica el cable y FPGA, configura, carga y recupera datos |

El archivo Tcl usa `quartus_stp -t` y debe ejecutarse con el SOF de la
revisión dinámica. Para evitar ambigüedades, se recomienda iniciar desde la
raíz del repositorio.

## Selección del registro de datos

La instancia 0 usa IR de dos bits:

| IR | Registro de datos | Uso |
|---:|---|---|
| `00` | Bypass de 1 bit | Prueba de cadena |
| `01` | DR de escritura por bloques | Enviar hasta 64 palabras de 32 bits |
| `10` | DR de lectura por bloques | Solicitar un bloque y recuperar sus palabras |
| `11` | DR de 64 bits | Transacciones individuales, configuración y lectura MMIO |

La transacción individual se guarda en el DR de 64 bits:

| Campo | Bits | Descripción |
|---|---:|---|
| Solicitud válida | 63 | Indica que la trama contiene una solicitud |
| Operación | 62:61 | `0` eco, `1` lectura, `2` escritura |
| Etiqueta | 60:59 | Correlaciona la respuesta con la solicitud |
| Reservado | 58:54 | Debe permanecer en cero |
| Valor | 53:22 | Valor de escritura o dato asociado |
| Dirección de byte | 21:0 | Dirección Avalon-MM |

La respuesta en IR 11 también ocupa 64 bits:

| Campo | Bits | Descripción |
|---|---:|---|
| Firma | 63:58 | `0x2b` |
| Estado | 57:56 | Libre, pendiente, correcta o rechazada |
| Etiqueta | 55:54 | Eco de la solicitud |
| Eco de dirección | 53:32 | Dirección solicitada |
| Dato | 31:0 | Lectura o resultado del diagnóstico |

Los estados son:

| Estado | Código | Significado |
|---|---:|---|
| Libre | 0 | Sin transacción activa |
| Pendiente | 1 | Avalon-MM todavía no confirmó |
| Correcta | 2 | Lectura o escritura completada |
| Rechazada | 3 | Acceso inválido o Craft21 mantiene el bus |

Al iniciar una sesión, Tcl identifica la revisión enviando una operación de
eco. El valor se devuelve aplicando XOR `0xc42102a5`. También determina el
orden de los bits y descarta respuestas que cambien de etiqueta o dirección.

## Acceso individual Avalon-MM

`leer_resultados_jtag.tcl` ejecuta IR 11 para leer y escribir palabras de 32
bits. La solicitud cruza al dominio de `core_clk`, se presenta como
Avalon-MM y espera a que el controlador confirme o rechace el acceso.

Un registro MMIO se escribe primero con una operación JTAG y luego se verifica
mediante lectura de retorno. Esta lectura de confirmación evita considerar
válida una configuración que la FPGA no haya aceptado.

El buzón conserva los campos de dirección, operación y dato hasta que
Craft21 o el anfitrión reconoce la solicitud. SW0 cancela la sesión y
reinicia el enlace. Durante una sesión activa, el top impide que SW1
inicie una corrida.

## Configuración de épocas e imágenes

SW1 debe comenzar abajo. Afirme SW0 y bájelo para liberar el núcleo antes de
configurar una nueva ejecución.

Consultar el diseño y la configuración actual:

```bash
make -C DL/rtl fpga-info
```

También puede invocarse directamente:

```bash
quartus_stp -t DL/rtl/Jtag/leer_resultados_jtag.tcl \
  --instancia 0 --info 1
```

Configurar una corrida:

```bash
make -C DL/rtl fpga-configure EPOCHS=3 IMAGES=100
```

Equivalente directo desde la raíz:

```bash
quartus_stp -t DL/rtl/Jtag/leer_resultados_jtag.tcl \
  --instancia 0 \
  --epochs 3 \
  --images 100 \
  --dataset-dir DL/data/mnist
```

La configuración usa los registros MMIO de [craft21_dl_top.sv](../craft21_dl_top.sv):

| Registro | Dirección | Función |
|---|---:|---|
| `N_EPOCHS` | `0x10050` | Número de épocas |
| `N_IMAGES` | `0x10054` | Imágenes por época |
| `LIMITS` | `0x10058` | Máximos admitidos por la revisión |

La FPGA confirma `N_EPOCHS` y `N_IMAGES` después de escribirlos. Además,
limita el producto épocas × imágenes a 200 000 muestras por corrida.

Después del mensaje `Configuración verificada. Active SW1 para iniciar.`,
suba SW1 durante al menos 20 ms y manténgalo arriba. LEDR1 indica ejecución,
LEDR2 indica finalización y LEDR3 indica error.

Para iniciar una nueva sesión sin reprogramar el SOF, deje SW1 abajo, afirme
SW0 y bájelo. Esta acción reinicia el control y invalida el dataset lógico,
pero conserva el contenido de W, b y las semillas LFSR.

## Carga de MNIST por SDRAM

En la revisión con SDRAM, `--dataset-dir` indica la carpeta que contiene los
archivos IDX originales:

```text
train-images-idx3-ubyte
train-labels-idx1-ubyte
```

El lector carga el dataset en SDRAM antes de habilitar la configuración.
Luego solicita una relectura y compara los bytes recibidos con el IDX.
Solo se confirma el commit cuando todos los datos coinciden.

Ejemplo:

```bash
quartus_stp -t DL/rtl/Jtag/leer_resultados_jtag.tcl \
  --instancia 0 \
  --epochs 2 \
  --images 100 \
  --dataset-count 1000 \
  --dataset-dir DL/data/mnist
```

`--dataset-count` permite cargar más imágenes que las usadas por la corrida.
El máximo admitido por esta revisión es 60 000 imágenes.

El cursor SDRAM se configura por IR 11 en `0x10088`. Cada palabra del dataset
se transfiere a `0x1008C`.

Probar la interfaz SDRAM:

```bash
make -C DL/rtl fpga-sdram-test
```

Equivalente directo:

```bash
quartus_stp -t DL/rtl/Jtag/leer_resultados_jtag.tcl \
  --instancia 0 --sdram-test 1
```

## Transferencia por bloques

IR 01 y IR 10 usan el buffer compartido de 64 palabras implementado por
[connect_bloques.sv](connect_bloques.sv). Cada bloque contiene una cabecera
de 32 bits y hasta 64 palabras:

| Bits de cabecera | Campo |
|---|---|
| 7:0 | Firma `0xA5` |
| 23:8 | ID de bloque |
| 30:24 | Cantidad de palabras, entre 1 y 64 |
| 31 | `0` escritura o `1` lectura |

El orden de desplazamiento permite omitir ceros previos en TDI. El primer 1
reconocido inicia la cabecera. Capture-DR fija el estado y el ID; Update-DR
solo acepta el tamaño esperado.

Para escribir se desplazan 32 + 32×N bits. Para leer se desplazan primero
los 32 bits de la cabecera y después se realiza un nuevo scan para recuperar
las palabras. Los datos se entregan por la RAM compartida a medida que el
core lee o escribe SDRAM.

La respuesta del bloque fija `2` como estado terminado y `3` como rechazo.
Un ID ya aceptado no ejecuta nuevamente el bloque ni vuelve a avanzar el
cursor. Si el host pierde un timeout, Tcl reintenta una vez el mismo ID.

El modo predeterminado es por bloques:

```bash
--jtag-mode bloque
```

Para depurar puede seleccionarse el modo individual:

```bash
--jtag-mode palabra
```

El modo por bloques debe usarse para cargar datasets grandes. Cada fase puede
usar 183 985 bloques para 60 000 imágenes, frente a 11 775 000 transacciones
por palabra.

## Lectura de resultados

Cuando LEDR2 indica finalización, ejecutar:

```bash
quartus_stp -t DL/rtl/Jtag/leer_resultados_jtag.tcl \
  --instancia 0 \
  --csv metricas.csv \
  --checksum 1 \
  --lfsr-bin semillas.bin \
  --expected DL/resultados-generados/referencia/m2_hist/m2_hist_hash.hex
```

La recuperación puede exportar:

| Opción | Archivo o dato generado |
|---|---|
| `--csv` | Métricas por época en formato CSV |
| `--checksum` | FNV-1a de W y b finales |
| `--expected` | Hash de referencia para comparación |
| `--params-bin` | W y b finales en binario |
| `--lfsr-bin` | 202 estados LFSR finales |

La lectura espera a que `RUN_STATE` marque la corrida como terminada, evita
cambios durante la captura y compara el estado antes y después de exportar
los datos.

## Opciones comunes

| Opción | Predeterminado | Uso |
|---|---:|---|
| `--instancia 0` | `0` | Índice de la instancia Virtual JTAG |
| `--timeout-ms 5000` | `5000` | Timeout de bloqueo y transferencia |
| `--epochs N` | vacío | Número de épocas |
| `--images N` | vacío | Imágenes por época |
| `--dataset-dir RUTA` | vacío | Directorio con IDX de MNIST |
| `--dataset-count N` | igual a `--images` | Imágenes cargadas a SDRAM |
| `--restore PREFIJO` | vacío | Restaurar pesos, sesgos y semillas |
| `--jtag-mode bloque` | `bloque` | Transferencia por bloques o por palabra |
| `--info 1` | `0` | Consultar revisión y configuración |
| `--self-test` | — | Comprobar el lector y el orden de bits |

Ejemplos adicionales:

```bash
# Restaurar parámetros iniciales
quartus_stp -t DL/rtl/Jtag/leer_resultados_jtag.tcl \
  --instancia 0 \
  --epochs 1 --images 100 \
  --restore DL/resultados-generados/referencia/m2_hist/m2_hist \
  --dataset-dir DL/data/mnist

# Consultar solo el estado
quartus_stp -t DL/rtl/Jtag/leer_resultados_jtag.tcl \
  --instancia 0 --info 1

# Comprobar el lector sin hardware
quartus_stp -t DL/rtl/Jtag/leer_resultados_jtag.tcl --self-test
```
