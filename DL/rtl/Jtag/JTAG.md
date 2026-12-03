# Virtual JTAG en la DE1-SoC

Virtual JTAG comunica la computadora con el diseño cargado en la FPGA a través del USB-Blaster. El host usa Quartus para cargar MNIST, restaurar pesos y sesgos, configurar el entrenamiento y recuperar sus resultados.

## Cómo viaja una solicitud

![Ruta de comunicación entre el host y la FPGA mediante Virtual JTAG](../../docu/images/vjtag_diagram.png)

Por ejemplo, al ejecutar `make -C DL/rtl fpga-info`, la computadora le pregunta a la FPGA si el dataset está cargado:

1. **La computadora envía la solicitud.** El script Tcl pide leer el registro de estado de SDRAM a través de Quartus y el USB-Blaster.
2. **La FPGA realiza la lectura.** Virtual JTAG recibe la solicitud y el puente la convierte en una lectura Avalon-MM. Así llega al registro de estado del adaptador SDRAM.
3. **La respuesta vuelve a la computadora.** El script recupera el valor por JTAG y muestra si la memoria está lista y si el dataset es válido.

Para cargar MNIST se usa el mismo enlace. El script configura el destino mediante registros y luego envía los datos agrupados en bloques.

El enlace es **bidireccional**. La computadora inicia tanto las lecturas como las escrituras. Lo que cambia es el sentido en que viaja el dato principal.

| Operación | Computadora → FPGA | FPGA → computadora |
|---|---|---|
| Escritura | Solicitud y datos, como los bloques de MNIST. | Confirmación o rechazo. |
| Lectura | Solicitud con la dirección o el bloque que se quiere leer. | Valor solicitado y estado de la operación. |

| Archivo | Función |
|---|---|
| [vJtag.sv](vJtag.sv) | Instancia el IP de Quartus con un registro de instrucción (IR) de dos bits. |
| [connect.sv](connect.sv) | Desplaza las solicitudes y respuestas MMIO de 64 bits en el dominio TCK. |
| [connect_bloques.sv](connect_bloques.sv) | Desplaza una cabecera de 32 bits y hasta 64 palabras de datos de 32 bits por bloque. |
| [jtag.sv](jtag.sv) | Cruza entre TCK y el reloj del núcleo mediante un buzón y atiende las transacciones Avalon-MM con `waitrequest`. |
| [leer_resultados_jtag.tcl](leer_resultados_jtag.tcl) | Selecciona el dispositivo y la instancia virtual, ejecuta las operaciones y guarda los resultados solicitados. |

## Protocolo entre el host y la FPGA

El Tcl selecciona la instancia virtual y escribe el registro de instrucción (IR) para elegir qué operación hará el siguiente escaneo del registro de datos (DR).

| IR | Operación |
|---|---|
| `00` | Bypass |
| `01` | Escritura por bloques al cursor SDRAM |
| `10` | Lectura por bloques desde el cursor SDRAM |
| `11` | Eco y acceso MMIO de 64 bits |

### Acceso a registros con IR `11`

Cada escaneo MMIO desplaza 64 bits, empezando por el bit menos significativo. En `Capture-DR` se captura la respuesta disponible, en `Shift-DR` se intercambian los bits y en `Update-DR` se entrega la nueva solicitud al puente. El puente pasa la operación del reloj JTAG (TCK) al reloj del núcleo y conserva la respuesta para que el host pueda leerla en otro escaneo.

| Trama | Campos |
|---|---|
| Solicitud | `[63]` válido, `[62:61]` operación, `[60:59]` etiqueta, `[58:54]` reservados, `[53:22]` dato, `[21:0]` dirección por byte. |
| Respuesta | `[63:58]` firma `0x2B`, `[57:56]` estado, `[55:54]` etiqueta, `[53:32]` dirección, `[31:0]` dato. |

Al iniciar, Tcl envía un eco (operación 0) y comprueba la respuesta para identificar el enlace y el orden de los bits. Después usa la operación 1 para leer y la 2 para escribir. Cada solicitud lleva una etiqueta de dos bits. Para consultar la respuesta, Tcl desplaza una trama de ceros y comprueba que coincidan la etiqueta y la dirección. Los estados `0`, `1`, `2` y `3` indican libre, pendiente, correcto y rechazado, respectivamente. Si el acceso queda pendiente, el script sigue sondeando hasta el tiempo límite.

### Transferencias SDRAM con IR `01` y `10`

El host configura el tamaño del dataset y el cursor SDRAM mediante MMIO. Después usa el modo por bloques para mover hasta 64 palabras de 32 bits por solicitud. La cabecera lleva el sentido de la transferencia en `[31]`, la cantidad de palabras en `[30:24]`, el identificador en `[23:8]` y la marca `0xA5` en `[7:0]`. Una escritura añade las palabras a la cabecera. Una lectura envía primero solo la cabecera y recupera las palabras cuando la FPGA confirma la operación.

La cabecera de respuesta conserva el sentido, la cantidad y el identificador, y devuelve el estado en `[7:6]` y la firma `0x2B` en `[5:0]`. Si se pierde la confirmación, Tcl reintenta con el mismo identificador. Así puede recuperar el resultado del bloque sin volver a avanzar el cursor.

Durante la carga de MNIST, el host escribe los píxeles y las etiquetas, relee el contenido y lo compara con los archivos IDX antes de confirmar el dataset. El [README de SDRAM](../sdram/SDRAM.md) explica el mapa de registros y cómo se organizan esos datos.

## Uso en placa

Con el SOF de este diseño programado, consulta primero el estado y carga el dataset desde la raíz del repositorio. Durante la carga mantén SW1 abajo.

```bash
make -C DL/rtl fpga-info
make -C DL/rtl fpga-load-dataset DATASET_COUNT=60000
make -C DL/rtl fpga-info
```

La consulta final permite confirmar que el dataset está válido y que el número de imágenes cargadas coincide. SW0 reinicia el control y conserva el dataset confirmado mientras la SDRAM sigue en refresco. Para preparar otra corrida con los parámetros iniciales, usa `make -C DL/rtl fpga-configure RESTORE=<prefijo>` y sustituye `<prefijo>` por el prefijo de las precargas del SOF. Tras completar una corrida, puedes recuperar el historial con `make -C DL/rtl fpga-results CSV=metricas.csv`. Los ciclos de entrenamiento se cuentan en la FPGA y se convierten a tiempo con el reloj del núcleo de 10 MHz. Los tiempos de carga, verificación y recuperación se registran por separado.

La [guía original de Virtual JTAG](Gu%C3%ADa%20Virtual%20JTAG.pdf) explica el IP y las señales del TAP.
