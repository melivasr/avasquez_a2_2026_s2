// ============================================================
// gpu_main.cpp  --  MLP 784-128-64-10 (MNIST) entrenada en GPU con OpenCL
//
// Funcionalidad minima segun la Propuesta P2 (Algoritmo 2):
//   * 1 kernel, 1 solo work-group (global = local = P hilos).
//   * Cada lanzamiento procesa G imagenes en orden (SGD por imagen).
//   * Las 7 fases de cada imagen se separan con barrier().
//   * Mismos pesos iniciales que main.cpp (Eigen Random + DL_SEED).
//   * Al final: checksum, MSE/accuracy por epoca y, opcionalmente,
//     diferencia numerica contra los parametros del baseline (DL_REF).
//
// Compilar (Linux):
//   make -C DL/gpu   (desde la raíz del repo)
//
// Ejecutar (desde DL/gpu, para que ../data/mnist exista):
//   ./mlp_gpu [epocas]
//
// Variables de entorno (las mismas del baseline + algunas propias):
//   DL_SAMPLES  cantidad de imagenes (def. 1000)
//   DL_SEED     semilla de Eigen::Random (def. 1)
//   DL_QUIET=1  silencia la salida por epoca
//   DL_PARAMS   archivo binario donde guardar W1 b1 W2 b2 W3 b3 (double)
//   DL_REF      archivo DL_PARAMS del baseline para calcular diferencia
//   DL_GROUP    imagenes por lanzamiento de kernel (def. 100)
//   DL_LOCAL    hilos del work-group P (def. 128)
//   DL_H1       neuronas de la 1a capa oculta (def. 128)
//   DL_H2       neuronas de la 2a capa oculta (def. 64)
//   DL_PROFILE  activa el profiling de la cola (tiempo por kernel, a stderr)
//   DL_FP32=1   fuerza float (por defecto usa double si la GPU lo soporta)
// ============================================================

#define CL_TARGET_OPENCL_VERSION 300
#include <CL/cl.h>

#include <Eigen/Dense>
#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <fstream>
#include <iomanip>
#include <iostream>
#include <stdexcept>
#include <string>
#include <vector>

#include "runtime.h"
#include "mnist.h"

// (solo para poder compilar; el valor no sera comparable con el del baseline).
#if __has_include("checksum.h")
#include "checksum.h"
#else
static const uint64_t CHECKSUM_INICIAL = 1469598103934665603ULL;
template <class M>
uint64_t hash_params(const M& m, uint64_t h) {
    const unsigned char* p = reinterpret_cast<const unsigned char*>(m.data());
    for (size_t i = 0; i < m.size() * sizeof(double); ++i) {
        h ^= p[i];
        h *= 1099511628211ULL;
    }
    return h;
}
#endif

using Eigen::MatrixXd;
using Eigen::VectorXd;
using std::cout;

// Verificacion de llamadas OpenCL
#define CK(call)                                                              \
    do {                                                                      \
        cl_int e_ = (call);                                                   \
        if (e_ != CL_SUCCESS)                                                 \
            throw std::runtime_error(std::string(#call) +                     \
                                     " fallo, codigo OpenCL " +               \
                                     std::to_string(e_));                     \
    } while (0)

// ============================================================
// KERNEL OpenCL (un work-group; cada hilo procesa filas/columnas)
// Pesos en la GPU: ROW-MAJOR  W[i*cols + j]  (fila i = neurona i)
// REAL se define al compilar: double o float
// ============================================================
static const char* KERNEL_SRC = R"CLC(
#ifdef USE_FP64
#pragma OPENCL EXTENSION cl_khr_fp64 : enable
#endif

inline REAL sigm(REAL z) { return (REAL)1 / ((REAL)1 + exp(-z)); }

#define FENCE (CLK_GLOBAL_MEM_FENCE | CLK_LOCAL_MEM_FENCE)

__kernel void train(
    __global REAL* W1, __global REAL* b1,
    __global REAL* W2, __global REAL* b2,
    __global REAL* W3, __global REAL* b3,
    __global const REAL* X, __global const REAL* Y,
    __global REAL* a1, __global REAL* a2, __global REAL* a3,
    __global REAL* dZ1, __global REAL* dZ2, __global REAL* dZ3,
    __global REAL* metrics,
    const int epoch, const int start, const int count, const REAL lr)
{
    // N_IN, N_H1, N_H2, N_OUT llegan como -D al compilar (ancho de las capas)
    const int t = get_local_id(0);     // id del hilo dentro del work-group
    const int P = get_local_size(0);   // numero de hilos

    for (int s = start; s < start + count; s++) {      // imagenes en orden (SGD)
        __global const REAL* x = X + (size_t)s * N_IN;
        __global const REAL* y = Y + (size_t)s * N_OUT;

        // ---- Fase 1: forward capa 1 (N_IN -> N_H1), hilo = fila ----
        for (int i = t; i < N_H1; i += P) {
            REAL z = b1[i];
            for (int j = 0; j < N_IN; j++) z += W1[i * N_IN + j] * x[j];
            a1[i] = sigm(z);
        }
        barrier(FENCE);

        // ---- Fase 2: forward capa 2 (N_H1 -> N_H2) ----
        for (int i = t; i < N_H2; i += P) {
            REAL z = b2[i];
            for (int j = 0; j < N_H1; j++) z += W2[i * N_H1 + j] * a1[j];
            a2[i] = sigm(z);
        }
        barrier(FENCE);

        // ---- Fase 3: forward capa 3 (N_H2 -> N_OUT) ----
        for (int i = t; i < N_OUT; i += P) {
            REAL z = b3[i];
            for (int j = 0; j < N_H2; j++) z += W3[i * N_H2 + j] * a2[j];
            a3[i] = sigm(z);
        }
        barrier(FENCE);

        // ---- Fase 4: salida. dZ3, b3 (y metricas en el hilo 0) ----
        for (int i = t; i < N_OUT; i += P) {
            REAL dA = (REAL)0.2 * (a3[i] - y[i]);
            dZ3[i] = dA * a3[i] * ((REAL)1 - a3[i]);
            b3[i] -= lr * dZ3[i];
        }
        if (t == 0) {                       // MSE y acierto (10 valores: barato)
            REAL m = 0; int pred = 0, real = 0;
            for (int i = 0; i < N_OUT; i++) {
                REAL d = a3[i] - y[i];
                m += d * d;
                if (a3[i] > a3[pred]) pred = i;
                if (y[i]  > y[real])  real = i;
            }
            metrics[2 * epoch]     += m / (REAL)N_OUT;
            metrics[2 * epoch + 1] += (pred == real) ? (REAL)1 : (REAL)0;
        }
        barrier(FENCE);

        // ---- Fase 5: backprop capa 2, hilo = columna j de W3 ----
        // dA se calcula con la columna ANTES de actualizarla
        for (int j = t; j < N_H2; j += P) {
            REAL dA = 0;
            for (int i = 0; i < N_OUT; i++) dA += W3[i * N_H2 + j] * dZ3[i];
            dZ2[j] = dA * a2[j] * ((REAL)1 - a2[j]);
            for (int i = 0; i < N_OUT; i++) W3[i * N_H2 + j] -= lr * dZ3[i] * a2[j];
            b2[j] -= lr * dZ2[j];
        }
        barrier(FENCE);

        // ---- Fase 6: backprop capa 1, hilo = columna k de W2 ----
        for (int k = t; k < N_H1; k += P) {
            REAL dA = 0;
            for (int i = 0; i < N_H2; i++) dA += W2[i * N_H1 + k] * dZ2[i];
            dZ1[k] = dA * a1[k] * ((REAL)1 - a1[k]);
            for (int i = 0; i < N_H2; i++) W2[i * N_H1 + k] -= lr * dZ2[i] * a1[k];
            b1[k] -= lr * dZ1[k];
        }
        barrier(FENCE);

        // ---- Fase 7: actualizar W1, hilo = fila i ----
        for (int i = t; i < N_H1; i += P) {
            REAL g = lr * dZ1[i];
            for (int j = 0; j < N_IN; j++) W1[i * N_IN + j] -= g * x[j];
        }
        barrier(FENCE);   // antes de la siguiente imagen
    }
}
)CLC";

// ============================================================
// Utilidades de conversion Eigen (col-major, double) <-> GPU (row-major)
// ============================================================
static std::vector<char> pack(const MatrixXd& m, bool fp64) {
    const size_t es = fp64 ? 8 : 4;
    std::vector<char> out(m.size() * es);
    for (int i = 0; i < m.rows(); i++)
        for (int j = 0; j < m.cols(); j++) {
            const size_t k = (size_t)i * m.cols() + j;
            if (fp64) { double v = m(i, j); std::memcpy(&out[k * es], &v, 8); }
            else      { float  v = (float)m(i, j); std::memcpy(&out[k * es], &v, 4); }
        }
    return out;
}

static void unpack(const std::vector<char>& raw, MatrixXd& m, bool fp64) {
    const size_t es = fp64 ? 8 : 4;
    for (int i = 0; i < m.rows(); i++)
        for (int j = 0; j < m.cols(); j++) {
            const size_t k = (size_t)i * m.cols() + j;
            if (fp64) { double v; std::memcpy(&v, &raw[k * es], 8); m(i, j) = v; }
            else      { float  v; std::memcpy(&v, &raw[k * es], 4); m(i, j) = v; }
        }
}

// ============================================================
int run(int argc, char** argv) {
    dl::initialize();

    const int num_muestras = dl::env_int("DL_SAMPLES", 1000);
    const int epochs = (argc > 1) ? dl::integer(argv[1]) : 1000;
    int G = dl::env_int("DL_GROUP", 100);
    int P = dl::env_int("DL_LOCAL", 128);
    const int H1 = dl::env_int("DL_H1", 128);   // 1a capa oculta
    const int H2 = dl::env_int("DL_H2", 64);    // 2a capa oculta
    if (G > num_muestras) G = num_muestras;
    const double learning_rate = 0.1;

    // ---------- Pesos iniciales: MISMO orden de Random que main.cpp ----------
    MatrixXd W1 = MatrixXd::Random(H1, 784) * 0.1;
    MatrixXd b1 = MatrixXd::Zero(H1, 1);
    MatrixXd W2 = MatrixXd::Random(H2, H1) * 0.1;
    MatrixXd b2 = MatrixXd::Zero(H2, 1);
    MatrixXd W3 = MatrixXd::Random(10, H2) * 0.1;
    MatrixXd b3 = MatrixXd::Zero(10, 1);
    if (const char* path = std::getenv("DL_INITIAL_PARAMS")) {
        std::ifstream initial(path, std::ios::binary);
        for (auto* parameter : {&W1, &b1, &W2, &b2, &W3, &b3})
            initial.read(reinterpret_cast<char*>(parameter->data()), parameter->size() * sizeof(double));
        if (!initial || initial.peek() != std::char_traits<char>::eof())
            throw std::runtime_error("Precarga de parámetros GPU inválida");
    }
    const char* metrics = std::getenv("DL_TRAINING_CSV");
    std::vector<double> epoch_ms;
    if (metrics) epoch_ms.reserve(epochs);

    // ---------- Datos MNIST (igual que el baseline) ----------
    std::ifstream image_file("../data/mnist/train-images-idx3-ubyte", std::ios::binary);
    std::ifstream label_file("../data/mnist/train-labels-idx1-ubyte", std::ios::binary);
    if (!image_file || !label_file) {
        std::cerr << "No se pudieron abrir los archivos MNIST\n";
        return 1;
    }
    MatrixXd Xm(num_muestras, 784), Ym(num_muestras, 10);
    for (int i = 0; i < num_muestras; i++) {
        Sample s = load_sample(image_file, label_file, i);
        Xm.row(i) = s.x.transpose();
        Ym.row(i) = s.y.transpose();
    }

    // ---------- OpenCL: plataforma, dispositivo GPU, contexto, cola ----------
    cl_device_id dev = nullptr;
    {
        cl_uint np = 0;
        CK(clGetPlatformIDs(0, nullptr, &np));
        std::vector<cl_platform_id> ps(np);
        CK(clGetPlatformIDs(np, ps.data(), nullptr));
        for (auto p : ps) {
            cl_uint nd = 0;
            if (clGetDeviceIDs(p, CL_DEVICE_TYPE_GPU, 1, &dev, &nd) == CL_SUCCESS && nd > 0) break;
            dev = nullptr;
        }
    }
    if (!dev) throw std::runtime_error("No se encontro ninguna GPU OpenCL (instalar intel-opencl-icd / compute-runtime)");

    char name[256] = {0}, exts[8192] = {0};
    CK(clGetDeviceInfo(dev, CL_DEVICE_NAME, sizeof(name), name, nullptr));
    CK(clGetDeviceInfo(dev, CL_DEVICE_EXTENSIONS, sizeof(exts), exts, nullptr));
    const bool fp64 = std::strstr(exts, "cl_khr_fp64") && !std::getenv("DL_FP32");
    const size_t es = fp64 ? 8 : 4;
    std::cerr << "GPU: " << name << " | precision: " << (fp64 ? "double (fp64)" : "float (fp32)") << "\n";
    if (!fp64)
        std::cerr << "AVISO: en fp32 el resultado NO sera bit a bit igual al baseline (double); "
                     "comparar por diferencia numerica, MSE y accuracy.\n";

    cl_int err;
    cl_context ctx = clCreateContext(nullptr, 1, &dev, nullptr, nullptr, &err); CK(err);
    // Profiling de cola solo con DL_PROFILE (para no perturbar medir.sh)
    const bool prof = std::getenv("DL_PROFILE") != nullptr;
    cl_queue_properties qprops[] = {CL_QUEUE_PROPERTIES, CL_QUEUE_PROFILING_ENABLE, 0};
    cl_command_queue q = clCreateCommandQueueWithProperties(ctx, dev, prof ? qprops : nullptr, &err); CK(err);

    // ---------- Compilar el kernel ----------
    cl_program prog = clCreateProgramWithSource(ctx, 1, &KERNEL_SRC, nullptr, &err); CK(err);
    std::string opts = std::string(fp64 ? "-DREAL=double -DUSE_FP64" : "-DREAL=float") +
                       " -DN_IN=784 -DN_H1=" + std::to_string(H1) +
                       " -DN_H2=" + std::to_string(H2) + " -DN_OUT=10";
    if (clBuildProgram(prog, 1, &dev, opts.c_str(), nullptr, nullptr) != CL_SUCCESS) {
        size_t n = 0;
        clGetProgramBuildInfo(prog, dev, CL_PROGRAM_BUILD_LOG, 0, nullptr, &n);
        std::string log(n, '\0');
        clGetProgramBuildInfo(prog, dev, CL_PROGRAM_BUILD_LOG, n, &log[0], nullptr);
        throw std::runtime_error("Error compilando kernel:\n" + log);
    }
    cl_kernel kern = clCreateKernel(prog, "train", &err); CK(err);

    // Ajustar P al maximo permitido por el dispositivo/kernel
    size_t maxwg = 0;
    CK(clGetKernelWorkGroupInfo(kern, dev, CL_KERNEL_WORK_GROUP_SIZE, sizeof(maxwg), &maxwg, nullptr));
    if ((size_t)P > maxwg) P = (int)maxwg;
    std::cerr << "Work-group: P=" << P << " hilos (max " << maxwg << "), G=" << G
              << " imagenes por kernel | capas 784-" << H1 << "-" << H2 << "-10\n";

    // ---------- Buffers ----------
    auto mk = [&](size_t bytes, const void* host) {
        cl_mem m = clCreateBuffer(ctx, CL_MEM_READ_WRITE | (host ? CL_MEM_COPY_HOST_PTR : 0),
                                  bytes, const_cast<void*>(host), &err);
        CK(err);
        return m;
    };
    auto pW1 = pack(W1, fp64), pb1 = pack(b1, fp64), pW2 = pack(W2, fp64),
         pb2 = pack(b2, fp64), pW3 = pack(W3, fp64), pb3 = pack(b3, fp64);
    // X e Y tambien en row-major (una imagen por fila)
    auto pX = pack(Xm, fp64), pY = pack(Ym, fp64);
    std::vector<char> zeros(std::max<size_t>((size_t)std::max({H1, H2, 10}) * es, (size_t)epochs * 2 * es), 0);

    cl_mem dW1 = mk(pW1.size(), pW1.data()), db1 = mk(pb1.size(), pb1.data());
    cl_mem dW2 = mk(pW2.size(), pW2.data()), db2 = mk(pb2.size(), pb2.data());
    cl_mem dW3 = mk(pW3.size(), pW3.data()), db3 = mk(pb3.size(), pb3.data());
    cl_mem dX = mk(pX.size(), pX.data()), dY = mk(pY.size(), pY.data());
    cl_mem da1 = mk((size_t)H1 * es, zeros.data()), da2 = mk((size_t)H2 * es, zeros.data()), da3 = mk(10 * es, zeros.data());
    cl_mem dz1 = mk((size_t)H1 * es, zeros.data()), dz2 = mk((size_t)H2 * es, zeros.data()), dz3 = mk(10 * es, zeros.data());
    cl_mem dM = mk((size_t)epochs * 2 * es, zeros.data());

    // Argumentos estaticos (los de epoch/start/count cambian en cada lanzamiento)
    cl_mem bufs[15] = {dW1, db1, dW2, db2, dW3, db3, dX, dY, da1, da2, da3, dz1, dz2, dz3, dM};
    for (int i = 0; i < 15; i++) CK(clSetKernelArg(kern, i, sizeof(cl_mem), &bufs[i]));
    const float  lr_f = (float)learning_rate;
    const double lr_d = learning_rate;
    CK(clSetKernelArg(kern, 18, es, fp64 ? (const void*)&lr_d : (const void*)&lr_f));

    // ---------- Entrenamiento (zona cronometrada) ----------
    std::vector<cl_event> evs;   // un evento por lanzamiento (solo con DL_PROFILE)
    std::vector<int> cnts;       // imagenes de cada lanzamiento
    double host_enqueue_us = 0;
    auto t0 = std::chrono::steady_clock::now();
    const size_t gsz = (size_t)P, lsz = (size_t)P;   // global = local -> 1 work-group
    for (int e = 0; e < epochs; e++) {
        CK(clSetKernelArg(kern, 15, sizeof(int), &e));
        for (int start = 0; start < num_muestras; start += G) {
            int count = std::min(G, num_muestras - start);
            CK(clSetKernelArg(kern, 16, sizeof(int), &start));
            CK(clSetKernelArg(kern, 17, sizeof(int), &count));
            auto l0 = std::chrono::steady_clock::now();
            cl_event ev = nullptr;
            CK(clEnqueueNDRangeKernel(q, kern, 1, nullptr, &gsz, &lsz, 0, nullptr, prof ? &ev : nullptr));
            if (prof) {
                host_enqueue_us += std::chrono::duration<double, std::micro>(
                    std::chrono::steady_clock::now() - l0).count();
                evs.push_back(ev);
                cnts.push_back(count);
            }
            if (std::getenv("DL_SYNC")) {
                CK(clFinish(q));
                if (std::getenv("DL_TRACE"))
                    std::cerr << "ep " << e << " start " << start << " us "
                            << std::chrono::duration_cast<std::chrono::microseconds>(
                                    std::chrono::steady_clock::now() - l0).count() << "\n";
            }
        }
        if (metrics) {
            CK(clFinish(q));
            epoch_ms.push_back(std::chrono::duration<double, std::milli>(
                std::chrono::steady_clock::now() - t0).count());
        }
    }
    if (!metrics) CK(clFinish(q));
    auto t1 = std::chrono::steady_clock::now();
    auto elapsed = std::chrono::duration_cast<std::chrono::microseconds>(t1 - t0);

    // ---------- Profiling: tiempo por kernel vs tiempo total (stderr) ----------
    if (prof) {
        auto ts = [&](cl_event e, cl_profiling_info p) {
            cl_ulong v = 0;
            CK(clGetEventProfilingInfo(e, p, sizeof(v), &v, nullptr));
            return v;
        };
        size_t res = 0;
        CK(clGetDeviceInfo(dev, CL_DEVICE_PROFILING_TIMER_RESOLUTION, sizeof(res), &res, nullptr));
        std::vector<double> per_img;
        double sum_k = 0, sum_gap = 0;
        cl_ulong prev_end = 0;
        size_t bad = 0;
        for (size_t i = 0; i < evs.size(); i++) {
            cl_ulong st = ts(evs[i], CL_PROFILING_COMMAND_START);
            cl_ulong en = ts(evs[i], CL_PROFILING_COMMAND_END);
            if (en <= st || st < prev_end) bad++;          // timestamps sospechosos
            double k = en > st ? (en - st) / 1e3 : 0;                    // us
            sum_k += k;
            per_img.push_back(k / cnts[i]);
            if (i && st >= prev_end) sum_gap += (st - prev_end) / 1e3;
            prev_end = en;
            clReleaseEvent(evs[i]);
        }
        if (!per_img.empty()) {
            std::vector<double> sv = per_img;
            std::sort(sv.begin(), sv.end());
            std::cerr << "PROF resolucion timer: " << res << " ns | lanzamientos: " << evs.size()
                      << " | anomalias: " << bad << "\n"
                      << "PROF suma kernels: " << sum_k << " us | suma huecos: " << sum_gap
                      << " us | total reloj pared: " << elapsed.count() << " us\n"
                      << "PROF lanzamiento host: " << host_enqueue_us << " us\n"
                      << "PROF us/imagen (kernel) min/mediana/max: "
                      << sv.front() << " / " << sv[sv.size() / 2] << " / " << sv.back() << "\n";
        }
    }

    // ---------- Leer resultados ----------
    auto rd = [&](cl_mem m, size_t bytes) {
        std::vector<char> v(bytes);
        CK(clEnqueueReadBuffer(q, m, CL_TRUE, 0, bytes, v.data(), 0, nullptr, nullptr));
        return v;
    };
    unpack(rd(dW1, pW1.size()), W1, fp64); unpack(rd(db1, pb1.size()), b1, fp64);
    unpack(rd(dW2, pW2.size()), W2, fp64); unpack(rd(db2, pb2.size()), b2, fp64);
    unpack(rd(dW3, pW3.size()), W3, fp64); unpack(rd(db3, pb3.size()), b3, fp64);
    auto mraw = rd(dM, (size_t)epochs * 2 * es);

    // Las métricas se escriben después de cerrar el cronómetro.
    std::ofstream history;
    if (metrics) {
        history.open(metrics);
        history << std::setprecision(17) << "epoca,tiempo_acumulado_ms,mse,accuracy_pct\n";
    }
    for (int e = 0; e < epochs; e++) {
        double mse, hit;
        if (fp64) { std::memcpy(&mse, &mraw[(2 * e) * 8], 8); std::memcpy(&hit, &mraw[(2 * e + 1) * 8], 8); }
        else { float a, b; std::memcpy(&a, &mraw[(2 * e) * 4], 4); std::memcpy(&b, &mraw[(2 * e + 1) * 4], 4); mse = a; hit = b; }
        cout << "MSE promedio: " << mse / num_muestras
             << " | Accuracy: " << hit / num_muestras * 100.0 << "%\n";
        if (metrics)
            history << e + 1 << ',' << epoch_ms[e] << ',' << mse / num_muestras
                    << ',' << hit / num_muestras * 100.0 << '\n';
    }
    if (metrics && !history) throw std::runtime_error("No se pudo guardar el historial GPU");

    // ---------- Checksum (mismo orden/tipos que el baseline) ----------
    VectorXd vb1 = b1.col(0), vb2 = b2.col(0), vb3 = b3.col(0);
    dl::finish(W1, vb1, W2, vb2, W3, vb3);     // escribe DL_PARAMS si esta definida
    uint64_t h = CHECKSUM_INICIAL;
    h = hash_params(W1, h); h = hash_params(vb1, h);
    h = hash_params(W2, h); h = hash_params(vb2, h);
    h = hash_params(W3, h); h = hash_params(vb3, h);
    cout << "\nChecksum parametros: " << std::hex << h << std::dec << "\n";

    // ---------- Diferencia numerica contra el baseline (opcional) ----------
    if (const char* ref = std::getenv("DL_REF")) {
        const size_t total = (size_t)H1 * 784 + H1 + (size_t)H2 * H1 + H2 + 10 * (size_t)H2 + 10;
        std::vector<double> r(total);
        std::ifstream f(ref, std::ios::binary);
        f.read(reinterpret_cast<char*>(r.data()), total * sizeof(double));
        if (!f) {
            std::cerr << "No se pudo leer DL_REF=" << ref << "\n";
        } else {
            const double* mine[6] = {W1.data(), vb1.data(), W2.data(), vb2.data(), W3.data(), vb3.data()};
            const size_t len[6] = {(size_t)H1 * 784, (size_t)H1, (size_t)H2 * H1, (size_t)H2, 10 * (size_t)H2, 10};
            const char* nm[6] = {"W1", "b1", "W2", "b2", "W3", "b3"};
            size_t off = 0;
            cout << "\nDiferencia numerica vs baseline (max |GPU - CPU|):\n";
            for (int k = 0; k < 6; k++) {
                double md = 0;
                for (size_t i = 0; i < len[k]; i++) md = std::max(md, std::abs(mine[k][i] - r[off + i]));
                cout << "  " << nm[k] << ": " << md << "\n";
                off += len[k];
            }
        }
    }

    cout << "\n=== GPU OpenCL (" << name << ") ===\n";
    cout << "\nTiempo total: " << elapsed.count() << " us\n";

    for (cl_mem m : bufs) clReleaseMemObject(m);
    clReleaseKernel(kern); clReleaseProgram(prog);
    clReleaseCommandQueue(q); clReleaseContext(ctx);
    return 0;
}

int main(int argc, char** argv) {
    try { return run(argc, argv); }
    catch (const std::exception& error) {
        std::cerr << "Error: " << error.what() << "\n";
        return 1;
    }
}
