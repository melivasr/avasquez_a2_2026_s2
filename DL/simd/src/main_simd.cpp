#include <iostream>
#include <chrono>
#include <cstdlib>
#include <fstream>
#include <iomanip>
#include <stdexcept>
#include <vector>
#include "checksum.h"
#include "runtime.h"
#include "mnist.h"
#include "entrenamiento.h"

using std::cout;

// Carga los pesos y sesgos FP64 en el orden W1, b1, W2, b2, W3, b3.
static void cargar_pesos(Red& red, const char* ruta) {
    std::ifstream archivo(ruta, std::ios::binary);
    if (!archivo) throw std::runtime_error(std::string("No se pudo abrir ") + ruta);

    auto leer = [&archivo](auto& matriz) {
        archivo.read(reinterpret_cast<char*>(matriz.data()),
                     matriz.size() * sizeof(double));
    };
    leer(red.W1);
    leer(red.b1);
    leer(red.W2);
    leer(red.b2);
    leer(red.W3);
    leer(red.b3);
    if (!archivo || archivo.peek() != std::char_traits<char>::eof()) {
        throw std::runtime_error(std::string("Tamaño inválido de pesos iniciales en ") + ruta);
    }
}

// Prepara MNIST y la red, ejecuta el entrenamiento y presenta los resultados.
int run(int argc, char** argv) {
    dl::initialize();

    // Configuracion de entrenamiento: learning rate, numero de muestras y epocas

    const double learning_rate = 0.1;
    const int num_muestras = dl::env_int("DL_SAMPLES", 1000);
    const int epochs = (argc > 1) ? dl::integer(argv[1]) : 1000;
    int conteo_clases[10] = {0};

    Red red = crear_red();
    const char* inicial = std::getenv("DL_INITIAL_PARAMS");
    if (!inicial) inicial = std::getenv("DL_INIT_PARAMS");
    if (inicial) cargar_pesos(red, inicial);
    const bool evaluar = dl::env_int("DL_EVALUATE_ONLY", 0, 0) == 1;

    // Lectura de MNIST (imagenes y etiquetas) y carga de muestras

    std::ifstream image_file("../data/mnist/train-images-idx3-ubyte", std::ios::binary);

    std::ifstream label_file("../data/mnist/train-labels-idx1-ubyte", std::ios::binary);

    if (!image_file || !label_file) {
        std::cerr << "No se pudieron abrir los archivos MNIST\n";
        return 1;
    }

    std::vector<Sample> muestras;

    for (int i = 0; i < num_muestras; i++){
        muestras.push_back(load_sample(image_file, label_file, i));
    }

    // Inicia el cronómetro con los datos y la red ya preparados.

    std::vector<MedicionEpoca> historial;
    historial.reserve(epochs);
    auto start = std::chrono::steady_clock::now();
    entrenar(red, muestras, epochs, learning_rate, conteo_clases, historial, start, evaluar);
    auto end = std::chrono::steady_clock::now();

    auto elapsed = std::chrono::duration_cast<std::chrono::microseconds>(end - start);

    if (const char* ruta = std::getenv("DL_TRAINING_CSV")) {
        std::ofstream salida(ruta);
        salida << std::setprecision(17) << "epoca,tiempo_acumulado_ms,mse,accuracy_pct\n";
        for (size_t i = 0; i < historial.size(); ++i) {
            const auto& m = historial[i];
            salida << i + 1 << ',' << m.ms << ',' << m.mse << ',' << m.accuracy << '\n';
        }
        if (!salida) throw std::runtime_error("No se pudieron guardar las métricas SIMD");
    }
    if (!dl::quiet()) {
        for (const auto& m : historial)
            cout << "MSE promedio: " << m.mse << " | Accuracy: " << m.accuracy << "%\n";
    }

    // Resultados: checksum de los parámetros y distribución de clases

    dl::finish(red.W1, red.b1, red.W2, red.b2, red.W3, red.b3);

    uint64_t h = CHECKSUM_INICIAL;

    h = hash_params(red.W1, h); 
    h = hash_params(red.b1, h);
    h = hash_params(red.W2, h); 
    h = hash_params(red.b2, h);
    h = hash_params(red.W3, h); 
    h = hash_params(red.b3, h);

    cout << "\nChecksum parametros: " << std::hex << h << std::dec << "\n";

    if (!dl::quiet()) {
        cout << "\nDistribución de clases:\n";
        for (int i = 0; i < 10; i++) {
            cout << "Clase " << i << ": " << conteo_clases[i] << "\n";
        }
    }
    
    cout << "\nSIMD (AVX2)\n";
    cout << "\nTiempo total: " << elapsed.count() << " us\n";

    return 0;
}

// Llama a run y muestra cualquier error de ejecución en la terminal.
int main(int argc, char** argv) {
    try { return run(argc, argv); }
    catch (const std::exception& error) {
        std::cerr << "Error: " << error.what() << "\n";
        return 1;
    }
}
