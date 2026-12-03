# Entrenamiento SIMD en CPU

Esta implementación entrena una red de tres capas densas (784 -> 128 -> 64 -> 10) para clasificar imágenes MNIST. Usa doble precisión y descenso de gradiente estocástico (SGD) con tasa de aprendizaje de 0,1. Cada imagen se procesa en orden y actualiza la red antes de pasar a la siguiente. El paralelismo se aplica dentro de la imagen, sobre grupos de cuatro valores FP64.

## Organización del código

| Archivo | Responsabilidad |
|---|---|
| [main_simd.cpp](src/main_simd.cpp) | Configura la corrida, carga MNIST y los parámetros iniciales, cronometra el entrenamiento y exporta métricas y checksum. |
| [entrenamiento.cpp](src/entrenamiento.cpp) | Crea la red y coordina el forward, el error, la retropropagación y la actualización por imagen. |
| [capas.cpp](src/capas.cpp) | Implementa el forward por columnas y la retropropagación de una capa. |
| [kernels_avx2.cpp](src/kernels_avx2.cpp) | Contiene las operaciones vectoriales de multiplicación, acumulación, producto punto y actualización de pesos. |
| [include/](include/) | Declara las interfaces de la red, las capas y los kernels. |

## Cómo se organizan los datos

Las matrices de pesos se guardan en `Eigen::MatrixXd` con el almacenamiento por columnas predeterminado. Así, `W.col(j).data()` apunta a pesos contiguos que conectan la misma entrada con distintas neuronas de salida. El kernel toma cuatro pesos consecutivos y replica el valor de esa entrada en los cuatro carriles de un registro de 256 bits.

| Matriz | Filas × columnas | Recorrido por columna |
|---|---:|---|
| `W1` | 128 × 784 | 32 bloques de cuatro valores. |
| `W2` | 64 × 128 | 16 bloques de cuatro valores. |
| `W3` | 10 × 64 | Dos bloques de cuatro valores y un resto de dos. |

Las cargas y escrituras usan `_mm256_loadu_pd` y `_mm256_storeu_pd`, de modo que cada columna puede empezar en una dirección que no esté alineada a 32 bytes. El programa trabaja directamente sobre las columnas, sin crear una copia transpuesta ni rellenar las filas sobrantes. Los vectores de activación y de deltas, junto con el acumulador del forward, se reservan antes del bucle de entrenamiento y se reutilizan.

## Recorrido de una imagen

![Flujo general del entrenamiento SIMD](../docu/images/flujo_entrenamiento_simd.png)

El diagrama resume la ejecución normal. En el código, la comparación de la clase predicha y el conteo de aciertos ocurren justo después del forward, antes de calcular `dZ3`. Al final de la primera época se completa el conteo de imágenes por clase, que se actualiza después del paso SGD de cada imagen. Con `DL_EVALUATE_ONLY=1`, se calculan el error y los aciertos y se pasa directamente a la siguiente imagen.

1. **Forward.** `columna_por_escalar` inicializa el acumulador con la primera columna multiplicada por la primera entrada. Luego `acumular_columna` recorre las demás columnas en orden y suma su aporte. Al final, `forward_capa` añade el sesgo y aplica la sigmoide de forma escalar.
2. **Error de salida.** Se calcula el MSE sobre las diez salidas y se compara la clase predicha con la etiqueta. El bucle de salida calcula los deltas y actualiza los sesgos de la última capa.
3. **Retropropagación.** `backprop_capa` calcula el producto punto de cada columna con el delta actual antes de modificar sus pesos. A partir de ese resultado obtiene el delta anterior y actualiza los pesos de la columna y el sesgo correspondiente. Se ejecuta primero en `W3` y luego en `W2`.
4. **Primera capa.** Con `dZ1` disponible, `actualizar_columna` recorre `W1` y aplica `w -= lr × (dz × entrada)`. Con esto termina el paso SGD de la imagen.

## Detalles de los kernels

- **Multiplicación y acumulación.** Se procesan cuatro filas a la vez. La multiplicación y la suma se ejecutan por separado, con `-mavx2 -mno-fma -ffp-contract=off`.
- **Actualización de pesos.** El kernel replica la entrada y la tasa de aprendizaje en los carriles y aplica dos multiplicaciones y una resta por peso. El resto de dos filas de `W3` se procesa de forma escalar.
- **Producto punto.** Acumula cuatro sumas parciales y combina las mitades de 128 bits. Si quedan dos valores, incorpora ese par antes de la suma horizontal. Un último elemento impar se suma de forma escalar. Este orden se eligió para reproducir la reducción de referencia de Eigen. El kernel requiere al menos cuatro filas y las capas de la red cumplen esa condición.
- **Activación y derivadas.** La sigmoide usa `std::exp` por neurona. El cálculo de las derivadas y las actualizaciones individuales de sesgos se expresan de forma escalar en el código.

### Inicialización del acumulador

![Inicialización de z con cuatro productos por bloque y un resto escalar](../docu/images/columna_por_escalar_simd.png)

### Acumulación de las columnas siguientes

![Suma del aporte de una columna al acumulador del forward](../docu/images/acumular_columna_simd.png)

### Producto punto

![Reducción del producto punto de cuatro carriles a dos y luego a un escalar](../docu/images/producto_punto_simd.png)

### Actualización de pesos por columna

![Actualización de los pesos en bloques de cuatro valores y un resto escalar](../docu/images/actualizar_columna_simd.png)

## Ejecución, validación y perfilado

Desde la raíz, con MNIST en `DL/data/mnist/`, Eigen disponible y un procesador compatible con AVX2:

```bash
make -C DL/simd
make validate-simd IMAGES=101 EPOCHS=2
make benchmark-simd IMAGES=10000 EPOCHS=30 REPETITIONS=20
```

El reloj interno empieza después de cargar MNIST y los parámetros iniciales. Incluye el entrenamiento y sus métricas por época. La exportación de CSV, el volcado de parámetros y el checksum se hacen después de ese intervalo. La validación usa condiciones comunes con Secuencial y compara los parámetros y las métricas de ambas ejecuciones.

Para volver a perfilar una medición archivada, el flujo verifica el SHA-256 del ejecutable y usa el binario original correspondiente. `CPU` selecciona el núcleo de la captura. Verifica el núcleo de la medición que quieres reproducir antes de lanzar el comando.

```bash
sudo -v
make profile-simd CPU=0 IMAGES=10000 EPOCHS=30 REPETITIONS=20
```

El perfil usa `perf` para obtener ciclos, instrucciones, referencias y fallos de caché, y eventos FP64 compatibles. El controlador de memoria integrado (IMC) mide tráfico físico global de DRAM durante la ventana de captura. La fracción de FLOPs FP64 empaquetados caracteriza el trabajo vectorial medido. La eficiencia Roofline compara el rendimiento con la envolvente del modelo.
