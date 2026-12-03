# Organización y microarquitectura de Craft21

En la DE1-SoC, Craft21 dirige el entrenamiento. Va leyendo su programa de la ROM, envía comandos al acelerador y guarda los resultados de cada época en la RAM local. Es un procesador RISC de 32 bits escrito en SystemVerilog, con un pipeline de cinco etapas.

El núcleo está en [`top.sv`](TOP/top.sv). En placa, [`craft21_dl_top.sv`](../craft21_dl_top.sv) lo conecta por Avalon-MM al acelerador, que lee las imágenes y etiquetas desde la [SDRAM](../sdram/SDRAM.md). Puedes consultar por separado la [ISA de Craft21](isa.md) y los [comandos del acelerador](isa_acelerador.md).

## Componentes principales

| Ruta | Función |
|---|---|
| [`TOP/`](TOP/) | Módulo superior, PC, etapas, registros entre etapas y unidad de riesgos del pipeline. |
| [`IF/`](IF/) | ROM de instrucciones, cálculo de `PC + 4` y detección de `FREEZE`. |
| [`DE/`](DE/) | Unidad de control, extensión de inmediatos y banco de 32 registros `x0…x31`, con dos puertos de lectura y uno de escritura. |
| [`MEM/`](MEM/) | RAM síncrona de palabras de 32 bits. Capacidad predeterminada de 64 KiB y direcciones del CPU en bytes. |
| [`utils/`](utils/) | ALU, multiplexores, sumadores y otros módulos auxiliares. |
| [`async_fifo/`](async_fifo/) | FIFO asíncrona disponible como módulo independiente. El `top` del CPU no la instancia. |
| [`tb/`](tb/) | Bancos de pruebas de módulos y del procesador completo. |

## Fetch / Issue

[`issue.sv`](TOP/issue.sv) reúne el contador de programa, la ROM de instrucciones, el cálculo de `PC + 4` y el detector de `FREEZE`. El PC arranca en cero y avanza cuatro bytes por instrucción. La ROM usa `PC[31:2]` para leer una palabra en el flanco de bajada. En la subida siguiente, IF/ID guarda la instrucción junto con el PC actual y `PC + 4`.

Una espera mantiene el PC en su dirección actual. `FREEZE` también detiene el avance, aunque una redirección válida de una instrucción anterior puede cambiarlo.

## Decode

[`decode.sv`](TOP/decode.sv) separa los campos de la instrucción. La [unidad de control](DE/control_unit.sv) convierte el opcode y los selectores en señales de ALU, memoria y escritura. El [banco de registros](DE/regfile.sv) lee dos operandos de 32 bits y el [extensor](DE/imm_extend.sv) reconstruye el inmediato. Para `JALR`, Decode toma el registro base de `i[8:4]`.

## Execute

[`execute.sv`](TOP/execute.sv) selecciona los operandos leídos o reenviados y los pasa a la ALU. Según la instrucción, obtiene un resultado aritmético, una dirección de datos o la comparación de una rama. También calcula el destino de un salto, relativo al PC o a un registro base. Cuando toma una rama o un salto, su decisión llega al multiplexor del próximo PC en ese mismo ciclo.

## Memory

[`memory.sv`](TOP/memory.sv) decide entre la RAM local y Avalon-MM usando la dirección completa. El maestro Avalon entrega el índice de palabra al periférico y espera hasta completar el acceso. La RAM local lee o escribe palabras de 32 bits en el flanco de subida. Una carga local necesita una subida adicional para que MEM/WB capture el valor leído.

## Writeback

[`writeback.sv`](TOP/writeback.sv) elige el dato que vuelve al banco de registros. Puede ser el resultado de la ALU, el dato de memoria o `PC + 4` para `JAL`. La instrucción debe habilitar la escritura y el destino debe ser distinto de `x0`. Este módulo también contiene el multiplexor del próximo PC, aunque la decisión de redirigir viene de EX.

## Registros del pipeline

| Registro | Qué pasa a la siguiente etapa |
|---|---|
| [IF/ID](TOP/if_id_pipe.sv) | Instrucción, PC y `PC + 4`. |
| [ID/EX](TOP/id_ex_pipe.sv) | Operandos, índices de registro, inmediato, direcciones y señales de control. |
| [EX/MEM](TOP/ex_mem_pipe.sv) | Resultado de EX, dato de escritura, destino, `PC + 4` y controles. |
| [MEM/WB](TOP/mem_wb_pipe.sv) | Dato leído, resultado de ALU, dirección de retorno y controles de escritura. |

## Flujo de datos e instrucciones

Cuando `x1` contiene la base del periférico (`0x00010000`), la instrucción `LW x3, 12(x1)` consulta su registro de estado.

| Etapa | Qué ocurre con la instrucción |
|---|---|
| **IF** | La ROM entrega la instrucción en el flanco de bajada usando `PC[31:2]`. En el flanco de subida, IF/ID guarda la instrucción, su PC y `PC + 4`. El PC empieza en cero después de un reset y normalmente avanza de cuatro en cuatro. |
| **ID** | La unidad de control reconoce la carga, lee `x1` y reconstruye el desplazamiento `12`. ID/EX guarda los operandos y las señales de control. |
| **EX** | La ALU suma la base y el desplazamiento para obtener `0x0001000C`. En esta misma etapa se calculan los destinos de ramas y saltos. |
| **MEM** | La etapa examina la dirección completa y selecciona Avalon-MM para esta lectura. Si el periférico aún no responde, el pipeline espera. En una lectura local, la RAM registra el dato en una subida y MEM/WB lo captura en la siguiente. Las escrituras locales válidas se realizan en una subida. |
| **WB** | El dato leído vuelve al banco y se escribe en `x3`. Según la instrucción, WB también puede elegir un resultado de la ALU o guardar `PC + 4` para `JAL`. |

## Dependencias y control del pipeline

- **Reenvío.** Si una instrucción necesita un resultado que ya está disponible en MEM o WB, la [Hazard Unit](TOP/hazard_unit.sv) lo lleva directamente a EX. Si ambas etapas ofrecen el mismo registro, se elige MEM porque contiene el valor más reciente. También se puede reenviar el dato que va a escribir un `SW`.
- **Espera.** Si la instrucción siguiente necesita el valor de un `LW` que sigue en EX, se mantienen el PC e IF/ID y se inserta una burbuja en ID/EX. Una espera de memoria puede prolongar la pausa. El detector compara ambos campos fuente de ID, incluso en formatos donde alguno de esos campos contiene parte de un inmediato.
- **Redirección.** Cuando EX resuelve un salto o una rama tomada, el multiplexor del próximo PC selecciona el destino en ese ciclo. IF/ID e ID/EX descartan las instrucciones más jóvenes que ya habían entrado por el camino secuencial.

## Memoria e inicialización

- **Programa.** La [ROM](IF/instr_rom.sv) contiene por defecto 16 384 palabras de 32 bits (64 KiB). Se rellena con `0x00580000` y carga `programs/program.hex` mediante `$readmemh`. Las lecturas por encima de la profundidad devuelven la misma palabra de relleno. Los dos bits bajos del PC se ignoran al indexar.
- **Datos.** Solo se aceptan `LW` y `SW` alineados a cuatro bytes. Un `LW` desalineado devuelve cero. Un `SW` desalineado se descarta. Estos accesos no habilitan RAM ni Avalon. La RAM registra lecturas de palabras y usa `addr[RAM_ADDR_WIDTH-1:2]`. Fuera de MMIO, los bits superiores se ignoran y las direcciones se repiten con la capacidad configurada. El valor predeterminado es 64 KiB (16 384 palabras). El top de placa usa 2 KiB (512 palabras). El historial comienza en `0x180` y guarda 40 bytes por época, con un máximo de 41 épocas. En placa, `core_clk` funciona a 10 MHz. El entrenamiento toma las muestras de la SDRAM externa por medio del acelerador.
- **Precarga.** El archivo canónico `programs/data.hex` contiene bytes y las marcas `@` expresan direcciones de byte. El preparador y los generadores lo convierten a `programs/data_words.hex`, la misma imagen que lee `$readmemh` en simulación y síntesis. El byte de menor dirección ocupa los bits [7:0] y los bytes omitidos se rellenan con cero. Los argumentos `DATA` y `FILE_RAM` de los bancos de carga cruda reciben la imagen de palabras.
- **Reset.** Reinicia el PC y los registros del pipeline y bloquea escrituras en la RAM mientras está activo. El [banco de registros](DE/regfile.sv) se inicializa en cero al inicio de la simulación y carece de entrada de reset. Aplicar reset durante la ejecución conserva tanto los registros generales como el contenido de la RAM.
- **Archivos de simulación.** Las rutas de `$readmemh` son relativas al directorio de ejecución. Se conservan las pruebas unitarias de CPU, el banco de entrenamiento integrado y el banco de la placa. Se retiraron bancos de integración MMIO redundantes y demos heredados.

## Limitaciones e integración

- **Acceso a memoria.** La unidad de control reconoce `LW/SW` y MEM solo habilita accesos alineados. El RTL carece de excepciones por alineamiento o por acceso fuera de rango. Tampoco implementa interrupciones, privilegios, caché o memoria virtual.
- **Acelerador.** `craft21_dl_top` habilita la ventana Avalon de `0x0001_0000` a `0x0001_007F`. MEM selecciona la ventana antes de truncar la dirección local. El maestro usa índices de palabra `addr[6:2]` y retiene el acceso mientras el esclavo espera. Craft21 usa `LW/SW` para los registros del periférico.

## Decisiones de diseño

La separación entre ROM y RAM permite buscar instrucciones mientras otra etapa accede a datos. El reenvío resuelve dependencias cuando el resultado ya existe, y las pausas conservan el estado del pipeline mientras el dato llega. La ventana Avalon-MM permite que el programa use `LW` y `SW` para consultar y controlar el acelerador con la misma sintaxis que usa para la RAM.

## Medición en placa

Craft21 consulta los contadores de fase del acelerador y escribe el historial en la RAM local. Cada época ocupa 40 bytes e incluye el tiempo en ciclos, las métricas y los contadores de las operaciones. El host recupera el historial mediante [Virtual JTAG](../Jtag/JTAG.md) al terminar la corrida. La carga y la recuperación de datos tienen mediciones separadas del entrenamiento.

## Referencia por archivo SystemVerilog

Los archivos de la ruta de ejecución están conectados directa o indirectamente desde `top.sv`. Los auxiliares independientes y los bancos de prueba también forman parte de `rtl/cpu/`.

### Ruta de ejecución

| Archivo | Qué hace |
|---|---|
| [`TOP/top.sv`](TOP/top.sv) | Conecta las cinco etapas con los registros intermedios, el retorno de WB a ID y las señales de riesgo. Su interfaz incluye reloj, reset, Avalon y observación de stores locales. |
| [`TOP/issue.sv`](TOP/issue.sv) | Agrupa el PC, la ROM, el sumador de PC y el detector de FREEZE. Entrega la instrucción, su dirección y PC + 4. |
| [`TOP/pc.sv`](TOP/pc.sv) | Guarda el PC. El reset asíncrono lo lleva a cero y la espera tiene prioridad sobre la habilitación de avance. |
| [`IF/instr_rom.sv`](IF/instr_rom.sv) | Carga palabras desde program.hex y entrega la instrucción en el flanco de bajada. Devuelve la palabra de relleno fuera de rango. |
| [`IF/pc_decoder.sv`](IF/pc_decoder.sv) | Detecta FREEZE a partir de los bits de función y opcode y desactiva la habilitación del PC. |
| [`IF/sumador_pc.sv`](IF/sumador_pc.sv) | Suma 4 al PC para obtener la dirección secuencial. |
| [`TOP/if_id_pipe.sv`](TOP/if_id_pipe.sv) | Registra instrucción, PC y PC + 4. Mantiene esos datos por stall y los reemplaza por una instrucción de relleno y direcciones cero por flush. |
| [`TOP/decode.sv`](TOP/decode.sv) | Extrae los campos, conecta la unidad de control, el extensor y el banco, y entrega a la unidad de riesgos los índices fuente. Para JALR, selecciona la base desde i[8:4]. |
| [`DE/control_unit.sv`](DE/control_unit.sv) | Traduce el opcode y los selectores de función a controles de ALU, inmediatos, memoria, escritura y saltos. |
| [`DE/imm_extend.sv`](DE/imm_extend.sv) | Reconstruye y extiende inmediatos a 32 bits según el selector de tres bits. |
| [`DE/regfile.sv`](DE/regfile.sv) | Almacena 32 registros de 32 bits, con dos lecturas combinacionales, escritura síncrona y bypass desde WB. Bloquea la escritura física a x0. |
| [`TOP/id_ex_pipe.sv`](TOP/id_ex_pipe.sv) | Registra controles, operandos, índices, inmediato y direcciones de ID. Limpia las señales de escritura al insertar una burbuja y mantiene valores ante stall. |
| [`TOP/execute.sv`](TOP/execute.sv) | Selecciona operandos con reenvío, ejecuta la ALU, calcula los destinos de salto relativos al PC o al registro base y decide la redirección. |
| [`utils/alu.sv`](utils/alu.sv) | Implementa aritmética, lógica y desplazamientos, y genera las banderas de cero, negativo y desbordamiento. |
| [`utils/mux31.sv`](utils/mux31.sv) | Multiplexor de dos entradas de 32 bits. Selecciona el segundo operando de la ALU y, en otra instancia, el próximo PC. |
| [`utils/mux31_2.sv`](utils/mux31_2.sv) | Multiplexor de cuatro entradas de 32 bits. En EX elige el dato leído en ID, WB, MEM o la entrada de reserva. |
| [`utils/sum31b.sv`](utils/sum31b.sv) | Sumador combinacional de 32 bits. EX lo usa para calcular destinos relativos al PC y al registro base. |
| [`utils/orgate5.sv`](utils/orgate5.sv) | Combina las cuatro condiciones de rama tomada y el salto incondicional en la señal de redirección. |
| [`TOP/ex_mem_pipe.sv`](TOP/ex_mem_pipe.sv) | Registra el resultado de EX, el dato de store, PC + 4, el destino y los controles de memoria y escritura. Puede retener el estado por stall. |
| [`TOP/memory.sv`](TOP/memory.sv) | Selecciona RAM o Avalon, rechaza accesos desalineados y direcciones MMIO reservadas, arbitra la espera y reenvía el resultado arquitectónico válido. |
| [`MEM/data_ram.sv`](MEM/data_ram.sv) | Arreglo parametrizable de palabras de 32 bits con lectura y escritura síncronas. Carga programs/data_words.hex. |
| [`TOP/mem_wb_pipe.sv`](TOP/mem_wb_pipe.sv) | Registra el dato leído, el resultado de la ALU, PC + 4, el destino y los controles de escritura. Puede retener el estado por stall. |
| [`TOP/writeback.sv`](TOP/writeback.sv) | Selecciona el dato de escritura entre ALU, RAM y PC + 4. También aloja el multiplexor combinacional del próximo PC. |
| [`TOP/hazard_unit.sv`](TOP/hazard_unit.sv) | Detecta dependencias entre etapas y genera reenvíos, pausas y limpiezas del pipeline. Prioriza MEM frente a WB cuando coinciden los destinos. |

### Auxiliares independientes

| Archivo | Qué hace |
|---|---|
| [`utils/clk_divider.sv`](utils/clk_divider.sv) | Divide la frecuencia del reloj por dos al alternar su salida en cada flanco de subida. |
| [`utils/counter.sv`](utils/counter.sv) | Contador de cuatro bits que incrementa con en y se detiene en MAX para límites representables. clear lo pone en cero en el siguiente flanco y reset lo pone en cero de forma asíncrona. |
| [`utils/fifo.sv`](utils/fifo.sv) | Cola de un reloj con escritura síncrona y lectura combinacional. Usa punteros circulares y la última operación para distinguir llena de vacía. |
| [`utils/mux_31_3.sv`](utils/mux_31_3.sv) | Declara mux31_3, un multiplexor auxiliar con cinco entradas. La lógica actual compara src de dos bits y deja src3 sin uso, por lo que srcJ no selecciona la quinta entrada. |
| [`async_fifo/async_fifo.sv`](async_fifo/async_fifo.sv) | Conecta almacenamiento, control de punteros y sincronizadores para transferir datos entre dos relojes mediante punteros Gray. |
| [`async_fifo/fifo_array.sv`](async_fifo/fifo_array.sv) | Almacena las entradas de la FIFO. Escribe con wclk si hay espacio y presenta combinacionalmente el dato que indica el puntero de lectura. |
| [`async_fifo/rptr_handler.sv`](async_fifo/rptr_handler.sv) | Avanza los punteros binario y Gray de lectura cuando se acepta una lectura. Registra empty comparando con el puntero de escritura sincronizado. |
| [`async_fifo/wptr_handler.sv`](async_fifo/wptr_handler.sv) | Avanza los punteros binario y Gray de escritura cuando se acepta una escritura. Registra full comparando el próximo puntero con el de lectura sincronizado. |
| [`async_fifo/synchronizer.sv`](async_fifo/synchronizer.sv) | Cruza un puntero Gray mediante dos registros en serie en el dominio de reloj receptor. |

### Bancos de prueba 

| Archivo | Función | Ejecución |
|---|---|---|
| [`tb/tb_alu.sv`](tb/tb_alu.sv) | Operaciones aritméticas y lógicas de la ALU. | Simulación unitaria |
| [`tb/tb_control_unit.sv`](tb/tb_control_unit.sv) | Señales de control para opcodes y subfunciones. | Simulación unitaria |
| [`tb/tb_imm_extend.sv`](tb/tb_imm_extend.sv) | Extensión y reconstrucción de inmediatos. | Simulación unitaria |
| [`tb/tb_instr_rom.sv`](tb/tb_instr_rom.sv) | Lectura síncrona y direcciones fuera de rango. | Simulación unitaria |
| [`tb/tb_pc.sv`](tb/tb_pc.sv) y [`tb/tb_pc_decoder.sv`](tb/tb_pc_decoder.sv) | Actualización del PC, stalls y control de FREEZE. | Simulación unitaria |
| [`tb/tb_regfile.sv`](tb/tb_regfile.sv) | Lecturas, escritura, bypass y protección de x0. | Simulación unitaria |
| [`tb/tb_sumador_pc.sv`](tb/tb_sumador_pc.sv) | Cálculo de PC + 4. | Simulación unitaria |
| [`tb/tb_hazard_unit.sv`](tb/tb_hazard_unit.sv) | Reenvío, dependencias de carga y limpieza por salto. | Simulación unitaria |
| [`tb/tb_data_ram.sv`](tb/tb_data_ram.sv) | RAM local, alineamiento y rechazo de accesos inválidos. | Simulación unitaria |
| [`tb/tb_async_fifo.sv`](tb/tb_async_fifo.sv) y [`tb/tb_fifo.sv`](tb/tb_fifo.sv) | FIFO de uno y dos dominios de reloj. | Simulación unitaria |
| [`tb/tb_counter.sv`](tb/tb_counter.sv) y [`tb/tb_clk_divider.sv`](tb/tb_clk_divider.sv) | Contador y divisor de reloj. | Simulación unitaria |
| [`tb/tb_craft21_encoding.sv`](tb/tb_craft21_encoding.sv) | Verifica campos e inmediatos de instrucciones Craft21. | Usa `decode.txt` |
| [`tb/tb_craft21_wait.sv`](tb/tb_craft21_wait.sv) | Prueba el pipeline con waitrequest, rama retenida y load forwarding. | Usa `programs/program.hex` |
| [`tb/tb_craft21_train.sv`](tb/tb_craft21_train.sv) | Comprueba el entrenamiento integrado CPU/acelerador contra referencias del emulador. | `make -C DL/rtl fpga-sim-train` |
| [`tb/tb_de1_soc_craft21.sv`](tb/tb_de1_soc_craft21.sv) | Banco NativeLink para top de placa, JTAG y SDRAM. Quartus lo referencia en el QSF. | NativeLink o `make -C DL/rtl fpga-sim-placa` |

## Verificación realizada

Las pruebas unitarias cubren módulos aislados de la CPU. El banco de entrenamiento compara las métricas y parámetros con el emulador. El banco de placa verifica la ruta integrada de JTAG y Avalon. El objetivo `fpga-sim-placa` usa la ROM de dataset por defecto. El banco incluye también un modelo SDRAM que se habilita con `EXTERNA=1`. Las simulaciones son opcionales para ejecutar la FPGA física, pero sirven para validar modificaciones RTL.

Para ejecutar un caso corto del banco integrado desde la raíz, con Icarus Verilog y MNIST disponibles:

```bash
make -C DL/rtl fpga-sim-train IMAGES=2
```

Este banco usa una ROM para suministrar el dataset al acelerador. La verificación del puerto SDRAM físico se realiza en placa.
