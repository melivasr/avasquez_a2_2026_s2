# ISA mínima del acelerador de entrenamiento

El acelerador tiene siete instrucciones específicas para entrenar la red de MNIST. Craft21 las envía como palabras de 32 bits mediante una escritura `SW` al registro `CMD`. El decodificador del periférico interpreta esa palabra y el motor de entrenamiento ejecuta la operación.

| Dirección por byte | Registro | Uso |
|---|---|---|
| `0x00010004` | `CMD` | Escribir la palabra de comando inicia la operación. |
| `0x00010008` | `ARG` | Argumento de 16 bits, leído por el periférico al recibir `CMD`. |
| `0x0001000C` | `STATUS` | Bit 0 ocupado, bit 1 terminado y bit 2 error. Escribir un 1 en el bit 2 limpia el error. |

## Codificación de comandos

La palabra lleva la operación en `[31:25]`, la capa en `[14:12]` y el identificador `0x0B` en `[6:0]`. El programa escribe los demás bits en cero. La capa vale 0 cuando la operación actúa sobre la imagen o el estado global.

| Operación | Instrucción | Capa | `ARG` | Palabra de ejemplo | Efecto |
|---|---|---|---|---|---|
| `1` | `LOADX` | 0 | Índice de imagen desde cero | `0x0200000B` | Carga y normaliza los 784 píxeles, y lee la etiqueta. |
| `2` | `MATVEC` | 1–3 | — | `0x0400100B` para capa 1 | Calcula el producto matriz-vector, suma el sesgo y aplica la sigmoide. |
| `3` | `DELTA_OUT` | 0 | — | `0x0600000B` | Calcula el delta de salida y acumula el error cuadrático y los aciertos. |
| `4` | `MATVEC_T` | 2 o 3 | — | `0x0800300B` para capa 3 | Propaga el delta a la capa anterior con la matriz de pesos transpuesta y la derivada de la activación. |
| `5` | `UPDATE` | 1–3 | — | `0x0A00300B` para capa 3 | Actualiza los pesos y sesgos de la capa según el gradiente y el modo de redondeo. |
| `6` | `CLRSTAT` | 0 | — | `0x0C00000B` | Limpia los acumuladores de error y aciertos y los contadores de ciclos del acelerador. |
| `7` | `SETMODE` | 0 | 0 cercano, 1 estocástico, 2 piso | `0x0E00000B` | Selecciona el modo de redondeo. El programa de placa usa el estocástico. |

## Ejecución de una época

El programa selecciona el redondeo con `SETMODE` al iniciar la corrida y ejecuta `CLRSTAT` al comenzar cada época. Para cada imagen sigue esta secuencia:

```text
LOADX imagen
MATVEC 1 -> MATVEC 2 -> MATVEC 3 -> DELTA_OUT
MATVEC_T 3 -> MATVEC_T 2
UPDATE 3 -> UPDATE 2 -> UPDATE 1
```

Por ejemplo, para cargar la primera imagen, Craft21 escribe `0` en `ARG` y `0x0200000B` en `CMD`. Luego consulta `STATUS` con `LW` hasta que el motor indica terminado y libre. Si se activa el bit de error o se agota el límite de espera, el programa guarda información de diagnóstico y ejecuta `FREEZE`. Los dos comandos de retropropagación terminan antes de actualizar pesos para que ambos usen los pesos previos de la imagen.

La codificación se implementa en [dl_avalon.sv](../acelerador/dl_avalon.sv), las operaciones en [motor_dl.sv](../acelerador/motor_dl.sv).

Consulta la [ISA de Craft21](isa.md) para las instrucciones de CPU que envían los comandos y consultan su estado.
