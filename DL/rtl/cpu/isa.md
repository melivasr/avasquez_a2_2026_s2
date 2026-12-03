# Arquitectura del set de instrucciones Craft21

Craft21 es la ISA RISC de 32 bits del procesador que controla el acelerador de entrenamiento en la DE1-SoC. El programa escribe comandos en registros del periférico, consulta su estado y guarda el historial de entrenamiento en la RAM local.

## Objetivos de diseño

- Facilitar la decodificación con instrucciones de longitud fija, un opcode de cuatro bits y campos de registro de cinco bits.
- Usar cargas y almacenamientos tanto para la RAM local como para los registros del acelerador.
- Expresar con instrucciones enteras el control de imágenes y épocas, las consultas de estado y la escritura del historial.

## Modelo de máquina

| Elemento | Descripción |
|---|---|
| Instrucción | Palabra fija de 32 bits. |
| PC | Dirección por byte. Tras un reset empieza en cero y en el flujo secuencial avanza con `PC + 4`. |
| Registros | 32 registros generales de 32 bits. |
| Memoria de programa | ROM separada de la RAM de datos. El PC se usa como índice de palabra mediante `PC[31:2]`. |
| Memoria de datos | `LW` y `SW` transfieren palabras de 32 bits alineadas a cuatro bytes. |
| Entrada y salida | El top integrado dirige los accesos de `0x00010000` a `0x0001007F` al periférico Avalon-MM. |

## Tipos y tamaños de datos

| Dato | Tamaño | Uso |
|---|---|---|
| Palabra | 32 bits | Operandos, resultados, direcciones y transferencias de datos. |
| Inmediato tipo I | 16 bits | Constantes con extensión de signo, extensión de ceros o colocadas en la mitad alta. |
| Desplazamiento de memoria | 13 bits con signo | Se suma directamente a la dirección base en bytes. |
| Desplazamiento de rama | 13 bits con signo | Se multiplica por cuatro para obtener el desplazamiento en bytes. |
| Desplazamiento de salto | 18 bits con signo | Se multiplica por cuatro para obtener el desplazamiento en bytes. |

En la imagen de RAM, el byte de menor dirección ocupa los bits `[7:0]` de la palabra. En accesos desalineados, `LW` devuelve cero y `SW` descarta la escritura.

## Registros disponibles

| Registro | Función |
|---|---|
| `x0` | Se lee como cero y descarta escrituras. Se puede usar como base para acceder a direcciones locales o como operando para construir constantes. |
| `x1…x31` | Registros generales. El programa asigna su uso. |
| `PC` | Contador de programa que se actualiza fuera del banco de registros. |

`JAL` permite elegir en `rd` dónde guardar la dirección de retorno. La [microarquitectura](microarquitectura.md) detalla el banco, el reenvío de operandos y los efectos del reset.

## Modos de direccionamiento

| Modo | Ejemplo | Dirección o resultado |
|---|---|---|
| Registro a registro | `ADD x1, x2, x3` | Escribe `x2 + x3` en `x1`. |
| Inmediato | `ADDI x2, x2, -1` | Resta uno a `x2` usando la variante con signo. |
| Base más desplazamiento | `LW x2, -4(x3)` | Lee la palabra en `x3 - 4`. |
| Rama relativa | `BEQ x1, x2, 8` | Si los operandos son iguales, el destino es `PC + 8`. |
| Salto relativo | `JAL x1, 32` | Salta a `PC + 32` y guarda el retorno en `x1`. |
| Salto indirecto | `JALR x1, 0` | Usa el contenido de `x1` como destino. |

## Sintaxis de ensamblador

Los ejemplos usan `OP rd, rs1, rs2` para la ALU, `OP rd, rs1, imm` para inmediatos, `LW rd, off(base)` y `SW rs2, off(base)` para memoria. En ramas y saltos se muestra el desplazamiento en bytes. El [generador de entrenamiento](../../scripts/fpga/gen_craft21_train.py) trabaja con palabras codificadas. Sus funciones `beq` y `bne` reciben el desplazamiento en palabras.

## Formatos y codificación

El opcode se encuentra en `i[3:0]`, donde `i` es la instrucción. Los campos habituales son `rd = i[8:4]`, `rs1 = i[13:9]` y `rs2 = i[18:14]`. Cada formato reutiliza los campos que no necesita.

| Formato | Opcode | Campos adicionales, de mayor a menor peso |
|---|---|---|
| R | `0x0` | `[23:19]` función, `[18:14]` rs2, `[13:9]` rs1, `[8:4]` rd. |
| I | `0x1` | `[31:16]` imm16, `[15:14]` variante, `[13:9]` rs1, `[8:4]` rd. |
| LW | `0x2` | `[27:20]` off[12:5], `[19]=1`, `[18:14]` off[4:0], `[13:9]` base, `[8:4]` rd. |
| SW | `0x2` | `[27:20]` off[12:5], `[19]=0`, `[18:14]` rs2, `[13:9]` base, `[8:4]` off[4:0]. |
| JAL | `0x4` | `[27:20]` off[19:12], `[19]=0`, `[18:9]` off[11:2], `[8:4]` rd. |
| JALR | `0x4` | `[27:20]` off[19:12], `[19]=1`, `[18:9]` off[11:2], `[8:4]` base. |
| B | `0x6` | `[31:24]` off[14:7], `[23:19]` condición, `[18:14]` rs2, `[13:9]` rs1, `[8:4]` off[6:2]. |

`off` representa el desplazamiento en bytes. Para J y B, `off[1:0]` se reconstruye con dos ceros antes de extender el signo. Los bits omitidos de la tabla no aportan a la codificación de la operación.

## Familias de instrucciones

### ALU y control del PC · tipo R

| Función `i[23:19]` | Instrucción | Efecto |
|---|---|---|
| `0x00` | `ADD` | Suma de 32 bits. |
| `0x01` | `SUB` | Resta de 32 bits. |
| `0x02` | `SLL` | Desplazamiento lógico a la izquierda. |
| `0x03` | `SLT` | Escribe el bit de signo de `rs1 - rs2`. |
| `0x04` | `XOR` | XOR bit a bit. |
| `0x05` | `SRL` | Desplazamiento lógico a la derecha. |
| `0x06` | `SRA` | Desplazamiento aritmético a la derecha. |
| `0x07` | `OR` | OR bit a bit. |
| `0x08` | `AND` | AND bit a bit. |
| `0x09` | `MUL` | Escribe los 32 bits bajos del producto. |
| `0x0A` | `DIV` | División entera sin signo. Devuelve cero si el divisor es cero. |
| `0x0B` | `SLEEP` | Deja avanzar el PC y suprime la escritura en registros. La palabra `0x00580000` se usa como NOP. |
| `0x0C` | `FREEZE` | Detiene el avance del PC al detectarse en IF. Las instrucciones anteriores pueden terminar. |

Los desplazamientos usan los cinco bits bajos de `rs2`. Las funciones R restantes pueden escribir cero en el registro destino. `SLT`, `BLT` y `BGE` usan el signo de una resta de 32 bits, por lo que el desbordamiento puede cambiar el resultado esperado de la comparación.

### Inmediatos · tipo I

| Selector `i[15:14]` | Instrucción | Resultado |
|---|---|---|
| `00` | `ADDI` sin signo | Suma a `rs1` el inmediato extendido con ceros. |
| `01` | `ADDIHIGH` | Suma a `rs1` el inmediato colocado en los bits `[31:16]`. |
| `10` o `11` | `ADDI` con signo | Suma a `rs1` el inmediato extendido con signo. |

### Memoria · cargas y almacenamientos

| Selector `i[19]` | Instrucción | Resultado |
|---|---|---|
| `1` | `LW` | Lee una palabra desde `base + off` y la guarda en `rd`. |
| `0` | `SW` | Escribe `rs2` en la palabra ubicada en `base + off`. |

### Control de flujo · saltos y ramas

| Opcode | Selector | Instrucción | Efecto |
|---|---|---|---|
| `0x4` | `i[19]=0` | `JAL` | Salta a `PC + off` y guarda `PC + 4` en `rd`. |
| `0x4` | `i[19]=1` | `JALR` | Salta a `registro[i[8:4]] + off`. |
| `0x6` | `i[23:19]=0x00` | `BEQ` | Salta a `PC + off` si `rs1 == rs2`. |
| `0x6` | `i[23:19]=0x01` | `BNE` | Salta a `PC + off` si `rs1 != rs2`. |
| `0x6` | `i[23:19]=0x02` | `BLT` | Salta a `PC + off` si `rs1 - rs2` tiene el bit de signo activo. |
| `0x6` | `i[23:19]=0x03` | `BGE` | Salta a `PC + off` si `rs1 - rs2` tiene el bit de signo en cero. |

`JALR` carece de escritura de retorno. Los opcodes `0x3`, `0x5` y `0x7…0xF` avanzan por el flujo secuencial sin iniciar escrituras ni accesos a memoria. Las condiciones de rama sin asignar también dejan avanzar el PC.

## Justificación de las características

La [ISA del acelerador](isa_acelerador.md) detalla la codificación de los comandos, los registros de control y la secuencia de entrenamiento.

El programa de entrenamiento usa `SW` para emitir comandos al acelerador y `LW` para leer los registros de estado y resultados. Las ramas permiten esperar la respuesta y recorrer las imágenes y épocas. `FREEZE` permite detener el avance del programa al terminar o tras guardar información de diagnóstico. La ventana Avalon-MM mantiene este intercambio dentro de las instrucciones normales de acceso a memoria.

## Hoja de referencia rápida

| Palabra | Decodificación | Efecto |
|---|---|---|
| `0x0000C410` | `ADD x1, x2, x3` | Suma los dos registros fuente y guarda el resultado en `x1`. |
| `0xFFFF8421` | `ADDI x2, x2, -1` | Usa la variante con signo para decrementar `x2`. |
| `0x0FFF0622` | `LW x2, -4(x3)` | Lee una palabra cuatro bytes antes de la dirección en `x3`. |
| `0x0000C226` | `BEQ x1, x3, 8` | Salta ocho bytes si los registros coinciden. |
| `0x00600000` | `FREEZE` | Detiene el avance del PC. |

El comportamiento se define en [decode.sv](TOP/decode.sv), [control_unit.sv](DE/control_unit.sv), [imm_extend.sv](DE/imm_extend.sv), [alu.sv](utils/alu.sv) y [pc_decoder.sv](IF/pc_decoder.sv).
