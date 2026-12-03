# Arquitectura del acelerador MNIST en FPGA

El acelerador entrena una red de capas densas **784 -> 128 -> 64 -> 10** mediante descenso de gradiente estocástico (SGD). En la DE1-SoC, Craft21 recorre las imágenes y las épocas, envía las instrucciones de entrenamiento y guarda el historial. El motor dedicado realiza las operaciones de cada instrucción con un banco de **32 unidades de cómputo en paralelo**.

## Conexión en la DE1-SoC

![Conexión de Craft21, Virtual JTAG, el acelerador y la SDRAM en la DE1-SoC](../docu/images/arquitectura_fpga.png)

[El top de placa](board/de1_soc_craft21.sv) conecta Virtual JTAG, el sistema Craft21 y el controlador físico de SDRAM. Dentro de [`craft21_dl_top`](craft21_dl_top.sv), la selección de Avalon-MM dirige cada acceso al acelerador, a los registros del sistema o al adaptador del dataset.

- **Preparación y lectura de resultados.** El host usa [Virtual JTAG](Jtag/JTAG.md) para cargar y verificar MNIST, restaurar los parámetros iniciales, configurar la corrida y recuperar el historial.
- **Control del entrenamiento.** Craft21 escribe las palabras de comando en `CMD`, escribe `ARG` cuando hace falta y consulta `STATUS` para saber cuándo termina la operación.
- **Lectura de imágenes.** Durante `LOADX`, el motor pide píxeles y la etiqueta al [adaptador SDRAM](sdram/SDRAM.md) mediante `dl_avalon` y `dl_periph`. El adaptador entrega el byte solicitado y reutiliza una ráfaga de 16 bytes cuando las siguientes solicitudes caen en el mismo bloque.

## Organización del acelerador

| Módulo | Qué hace |
|---|---|
| [dl_periph](acelerador/dl_periph.sv) | Integra el periférico y conecta la ruta de píxeles y etiquetas. La configuración de placa usa SDRAM. En simulación se puede seleccionar una ROM de dataset. |
| [dl_avalon](acelerador/dl_avalon.sv) | Recibe los comandos por Avalon-MM, expone el estado y los contadores y da acceso a pesos, sesgos y estados LFSR. |
| [motor_dl](acelerador/motor_dl.sv) | Coordina el entrenamiento. Contiene la memoria de activaciones, el banco de lanes, el árbol de reducción y el cálculo de la derivada para retropropagación. |
| [lane_mac](acelerador/lane_mac.sv) | Guarda los pesos, sesgos, deltas y estados LFSR que le corresponden. Usa su unidad aritmética para el forward, el backward y la actualización. |
| [sigmoide_lut](acelerador/sigmoide_lut.sv) | Aproxima la sigmoide con una tabla e interpolación lineal. |
| [delta_out](acelerador/delta_out.sv) | Calcula el delta de la capa de salida, el error cuadrático y la clase predicha. |

El banco se comparte entre las tres capas. En cada pasada, la unidad `lane` procesa la neurona `lane + 32 × pasada` cuando ese índice pertenece a la capa. Para el forward de 128, 64 y 10 neuronas se usan cuatro, dos y una pasada, respectivamente. En la última capa participan diez lanes. Los pesos y sesgos usan 20 bits fraccionarios en la configuración de placa. La imagen normalizada y las activaciones se almacenan en Q0.16. Antes de la sigmoide, la lane entrega el valor acumulado en Q4.12.

## Qué sucede durante una imagen

```text
LOADX -> MATVEC 1, 2, 3 -> DELTA_OUT -> MATVEC_T 3, 2 -> UPDATE 3, 2, 1
```

1. **Cargar la imagen.** `LOADX` obtiene la etiqueta y normaliza los 784 píxeles de 8 bits para guardarlos en la memoria de activaciones.
2. **Propagar hacia adelante.** `MATVEC` empieza con el sesgo. Difunde una entrada a las lanes activas para que cada una multiplique y acumule con su peso local. Los resultados se pasan uno por uno a la sigmoide compartida.
3. **Calcular el delta de salida.** `DELTA_OUT` recorre las diez activaciones finales, las compara con la etiqueta y calcula los deltas, la suma de errores cuadrados y el acierto.
4. **Retropropagar.** `MATVEC_T` multiplica los pesos por sus deltas, combina los productos en un árbol sumador segmentado y aplica la derivada de la sigmoide. El motor envía el delta resultante a la lane que lo usará.
5. **Actualizar los parámetros.** `UPDATE` ajusta pesos y sesgos de las tres capas con el modo de redondeo configurado. La retropropagación termina antes de la primera actualización para que use los pesos previos de esa imagen.

Craft21 configura el redondeo con `SETMODE` e inicializa los acumuladores y contadores de cada época con `CLRSTAT`. La [ISA del acelerador](cpu/isa_acelerador.md) contiene las palabras de comando y el mapa de registros.

### Forward y ruta aritmética

El diagrama de forward muestra el modelo de simulación [`motor_matvec`](acelerador/motor_matvec.sv). En placa, `motor_dl` coordina esta operación con los estados `F_*`.

![Flujo del modelo de validación del forward](../docu/images/forward.png)

Cada pasada empieza cargando el sesgo en el acumulador de cada lane activa. La memoria de activaciones distribuye una entrada común y cada lane la multiplica por su peso local. Después de la última entrada, `F_DRAIN` deja pasar tres ciclos para que terminen las operaciones pendientes del MAC.

![Multiplicación y acumulación dentro de una lane](../docu/images/MAC.png)

En forward, el MAC suma cada producto al acumulador y entrega el resultado en Q4.12. En backward, la lane entrega el producto `W × dz` al árbol sumador. En el RTL integrado, `op_sel` también reutiliza el multiplicador para actualizar los parámetros.

Los resultados del forward pasan uno por uno a una sigmoide compartida. La tabla guarda 1025 puntos entre −8 y 8. Los bits altos seleccionan dos puntos vecinos y los bits bajos indican dónde interpolar entre ellos. La activación resultante se guarda en Q0.16 para la siguiente capa.

![Tabla e interpolación de la sigmoide](../docu/images/LUT.png)

### Error y retropropagación

Después del forward, `delta_out` recorre las diez activaciones finales. Para cada una calcula la diferencia con el valor esperado y usa la derivada de la sigmoide para obtener el delta. En paralelo, suma los errores al cuadrado y conserva el índice de la activación mayor para comprobar si la predicción acertó.

![Cálculo de delta, error y clase predicha en la salida](../docu/images/delta.png)

En backward, el motor fija una columna de pesos y reúne los productos de todas las pasadas. Con 32 lanes, un árbol de cinco niveles reduce los productos de cada pasada. Una vez acumuladas todas las pasadas, el motor aplica la derivada de la sigmoide de la capa anterior y escribe el delta en el banco local de la lane correspondiente.

La figura siguiente corresponde al modelo de simulación [`motor_matvec_t`](acelerador/motor_matvec_t.sv). Las memorias de salida que aparecen allí pertenecen a ese modelo. En placa, la escritura va a los bancos locales que después usa `UPDATE`.

![Flujo de retropropagación en el modelo de validación](../docu/images/backward.png)

## Validación y medición

El banco integrado compara el entrenamiento con el emulador de punto fijo usando la misma precarga. En placa, Craft21 guarda los ciclos y las métricas de cada época en la RAM de historial. El host recupera esos datos por JTAG y cronometra por separado la carga del dataset y la recuperación de resultados.

```bash
make -C DL/rtl fpga-sim-train IMAGES=2
```

