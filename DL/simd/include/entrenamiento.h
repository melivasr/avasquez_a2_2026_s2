#ifndef ENTRENAMIENTO_H
#define ENTRENAMIENTO_H

#include <Eigen/Dense>
#include <chrono>
#include <vector>
#include "mnist.h"

// Agrupa los pesos (W) y sesgos (b) de las 3 capas
struct Red {
    Eigen::MatrixXd W1, W2, W3;
    Eigen::VectorXd b1, b2, b3;
};

// Crea la red con sus valores iniciales
Red crear_red();

struct MedicionEpoca {
    double ms, mse, accuracy;
};

// Guarda MSE, accuracy y tiempo por época. En modo evaluación no actualiza pesos.
void entrenar(Red& red, const std::vector<Sample>& muestras, int epochs, 
    double learning_rate, int conteo_clases[10], std::vector<MedicionEpoca>& historial,
    std::chrono::steady_clock::time_point inicio, bool evaluar);

#endif
