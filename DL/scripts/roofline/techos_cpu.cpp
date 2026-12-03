#include <algorithm>
#include <chrono>
#include <cmath>
#include <immintrin.h>
#include <iostream>
#include <iomanip>
#include <stdexcept>
#include <string>
#include <string_view>
#include <vector>

using Clock = std::chrono::steady_clock;

template<bool Vector, int Chains = 8, bool Fma = true>
__attribute__((optimize("no-tree-vectorize","fp-contract=off")))
double compute_peak(int iterations = 8000000) {
    const auto fill = [](double x) {
        if constexpr (Vector) return _mm256_set1_pd(x);
        else return x;
    };
    using Value = decltype(fill(0));
    Value sums[Chains];
    for (int lane = 0; lane < Chains; ++lane) {
        sums[lane] = fill(lane);
        // Conserva incluso una cadena cuyo valor inicial sea un punto fijo.
        asm volatile("" : "+x"(sums[lane]));
    }
    const Value factor = fill(0.999999), addend = fill(0.000001);
    const auto start = Clock::now();
    for (int i = 0; i < iterations; ++i) {
        #pragma GCC unroll 16
        for (auto& sum : sums) {
            if constexpr (Fma && Vector) sum = _mm256_fmadd_pd(sum, factor, addend);
            else if constexpr (Fma) sum = std::fma(sum, factor, addend);
            else if constexpr (Vector) sum = _mm256_add_pd(_mm256_mul_pd(sum, factor), addend);
            else sum = sum * factor + addend;
        }
    }
    const double seconds = std::chrono::duration<double>(Clock::now() - start).count();
    for (const auto& sum : sums) asm volatile("" : : "x"(sum));
    return iterations * Chains * 2.0 * (Vector ? 4 : 1) / seconds / 1e9;
}

template<bool Vector, int Chains, bool Fma = true>
void compute_sweep() {
    constexpr int iterations = 16000000;
    const double flops = iterations * Chains * 2.0 * (Vector ? 4 : 1);
    compute_peak<Vector, Chains, Fma>(iterations);
    for (int repetition = 1; repetition <= 5; ++repetition) {
        const auto rate = compute_peak<Vector, Chains, Fma>(iterations);
        std::cout << (Vector ? "simd" : "sequential") << ',' << (Fma ? "FMA" : "MUL+ADD")
                  << ',' << Chains << ',' << repetition << ',' << flops << ','
                  << flops / (rate * 1e9) << ',' << rate << '\n';
    }
}

__attribute__((noinline))
void triad(double* __restrict dest, const double* __restrict a, const double* __restrict b, std::size_t n) {
    for (std::size_t i = 0; i < n; ++i) dest[i] = a[i] + 1.1 * b[i];
}

int main(int argc, char** argv) {
    const auto mode = argc > 1 ? std::string_view(argv[1]) : std::string_view{};
    if (mode == "--compute-sweep") {
        std::cout << "modo,operacion,cadenas,repeticion,flops,segundos,gflops\n" << std::setprecision(12);
        compute_sweep<false, 1>(); compute_sweep<false, 2>(); compute_sweep<false, 4>();
        compute_sweep<false, 8>(); compute_sweep<false, 12>(); compute_sweep<false, 8, false>();
        compute_sweep<true, 1>(); compute_sweep<true, 2>(); compute_sweep<true, 4>();
        compute_sweep<true, 8>(); compute_sweep<true, 12>(); compute_sweep<true, 8, false>();
        return 0;
    }
    if (mode == "--compute-samples") {
        constexpr int iterations = 64000000;
        constexpr int samples = 5;
        std::cout << "modo,repeticion,flops,segundos,gflops\n" << std::setprecision(12);
        for (bool vector : {false, true}) {
            const auto sample = [=] { return vector ? compute_peak<true>(iterations)
                                                    : compute_peak<false>(iterations); };
            sample();
            const double flops = iterations * 8.0 * 2 * (vector ? 4 : 1);
            for (int i = 1; i <= samples; ++i) {
                const double gflops = sample();
                std::cout << (vector ? "simd" : "sequential") << ',' << i << ',' << flops
                          << ',' << flops / (gflops * 1e9) << ',' << gflops << '\n';
            }
        }
        return 0;
    }
    const bool stream_only = mode == "--stream";
    const bool stream_samples = mode == "--stream-samples" || mode == "--memory-sweep";
    const std::size_t n = mode == "--memory-sweep" && argc == 4 ? std::stoull(argv[2]) : 8 * 1024 * 1024;
    std::vector<double> a(n, 1), b(n, 2), dest(n);
    triad(dest.data(), a.data(), b.data(), n);
    double best = 0;
    double total_seconds = 0;
    const int passes = mode == "--memory-sweep" && argc == 4 ? std::stoi(argv[3])
                  : stream_only || stream_samples ? 160 : 8;
    if (n == 0 || passes < 1) throw std::invalid_argument("n y pasadas deben ser positivos");
    for (int sample = 0; sample < passes; ++sample) {
        const auto start = Clock::now();
        triad(dest.data(), a.data(), b.data(), n);
        const double seconds = std::chrono::duration<double>(Clock::now() - start).count();
        total_seconds += seconds;
        best = std::max(best, 3 * n * sizeof(double) / seconds / 1e9);
        asm volatile("" : : "r"(dest.data()) : "memory");
    }
    if (stream_samples) {
        const auto bytes = passes * (3 * n * sizeof(double));
        std::cout << "iteraciones,bytes_utiles,segundos_activos,GB_s_utiles\n"
                  << passes << ',' << bytes << ',' << std::setprecision(12)
                  << total_seconds << ',' << bytes / total_seconds / 1e9 << '\n';
    }
    if (stream_only || stream_samples) return 0;
    std::cout << "precision,pico_escalar_fma_gflops,pico_avx2_fma_gflops,triad_bytes_utiles_GB_s\n"
              << "FP64," << compute_peak<false>() << ',' << compute_peak<true>() << ',' << best << '\n';
}
