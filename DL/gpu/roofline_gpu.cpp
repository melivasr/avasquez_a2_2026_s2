#define CL_TARGET_OPENCL_VERSION 300
#include <CL/cl.h>
#include <algorithm>
#include <iomanip>
#include <iostream>
#include <stdexcept>
#include <string>
#include <vector>

static void check(cl_int code) {
    if (code != CL_SUCCESS) throw std::runtime_error("OpenCL rc=" + std::to_string(code));
}

int main(int argc, char** argv) try {
    const std::string mode = argc > 1 ? argv[1] : "";
    const bool stream_samples = mode == "--memory-samples" || mode == "--memory-sweep";
    const bool memory = mode == "--memory" || stream_samples;
    const bool sweep = mode == "--compute-sweep";
    const bool compute_samples = mode == "--compute-samples" || sweep;
    const bool separate = sweep && argc == 5 && std::string(argv[4]) == "muladd";
    const char* source = R"CLC(
#pragma OPENCL EXTENSION cl_khr_fp64 : enable
#pragma OPENCL FP_CONTRACT OFF
__kernel void compute(__global double *out) {
    size_t i = get_global_id(0);
    double8 x = (double8)(i, i+1, i+2, i+3, i+4, i+5, i+6, i+7);
    for (int j = 0; j < 4096; ++j)
        x = fma(x, (double8)(0.9999999), (double8)(0.0000001));
    vstore8(x,i,out);
}
__kernel void compute_muladd(__global double *out) {
    size_t i = get_global_id(0);
    double8 x = (double8)(i, i+1, i+2, i+3, i+4, i+5, i+6, i+7);
    for (int j = 0; j < 4096; ++j)
        x = x * (double8)(0.9999999) + (double8)(0.0000001);
    vstore8(x,i,out);
}
__kernel void stream(__global const double *a, __global const double *b, __global double *c) {
    size_t i = get_global_id(0);
    c[i] = a[i] + 1.1 * b[i];
}
)CLC";
    cl_uint count = 0;
    check(clGetPlatformIDs(0, nullptr, &count));
    std::vector<cl_platform_id> platforms(count);
    check(clGetPlatformIDs(count, platforms.data(), nullptr));
    cl_device_id device = nullptr;
    for (auto platform : platforms) {
        if (clGetDeviceIDs(platform, CL_DEVICE_TYPE_GPU, 1, &device, nullptr) == CL_SUCCESS) break;
    }
    if (!device) throw std::runtime_error("No hay GPU OpenCL");
    char name[256]{};
    check(clGetDeviceInfo(device, CL_DEVICE_NAME, sizeof(name), name, nullptr));
    cl_int status;
    auto context = clCreateContext(nullptr, 1, &device, nullptr, nullptr, &status);
    check(status);
    const cl_queue_properties props[] = {CL_QUEUE_PROPERTIES, CL_QUEUE_PROFILING_ENABLE, 0};
    auto queue = clCreateCommandQueueWithProperties(context, device, props, &status);
    check(status);
    auto program = clCreateProgramWithSource(context, 1, &source, nullptr, &status);
    check(status);
    check(clBuildProgram(program, 1, &device, nullptr, nullptr, nullptr));
    auto kernel = clCreateKernel(program, memory ? "stream" : separate ? "compute_muladd" : "compute", &status);
    check(status);
    const size_t work = (sweep || mode == "--memory-sweep") && argc >= 4 ? std::stoull(argv[2])
                          : memory ? 8 * 1024 * 1024 : 32768;
    const size_t local = sweep && argc >= 4 ? std::stoull(argv[3]) : 0;
    const int passes = mode == "--memory-sweep" && argc == 4 ? std::stoi(argv[3]) : memory ? 128 : 5;
    if (!work || passes < 1 || (sweep && (!local || work % local)))
        throw std::invalid_argument("Carga, grupo local o número de pasadas inválido");
    const size_t bytes = work * (memory ? 1 : 8) * sizeof(double);
    std::vector<cl_mem> buffers;
    for (cl_uint i = 0; i < (memory ? 3U : 1U); ++i) {
        auto buffer = clCreateBuffer(context, CL_MEM_READ_WRITE, bytes, nullptr, &status);
        check(status);
        check(clSetKernelArg(kernel, i, sizeof(buffer), &buffer));
        buffers.push_back(buffer);
        if (memory && i < 2) {
            const double value = i + 1;
            check(clEnqueueFillBuffer(queue, buffer, &value, sizeof(value), 0, bytes, 0, nullptr, nullptr));
        }
    }
    double peak = 0;
    cl_ulong active_ns = 0;
    if (compute_samples)
        std::cout << "modo,repeticion,flops,segundos,gflops,dispositivo"
                  << (sweep ? ",work_items,work_items_locales,work_groups,operacion" : "")
                  << '\n' << std::setprecision(12);
    for (int i = 0; i <= passes; ++i) {
        cl_event event = nullptr;
        check(clEnqueueNDRangeKernel(queue, kernel, 1, nullptr, &work, local ? &local : nullptr, 0, nullptr, &event));
        check(clWaitForEvents(1, &event));
        cl_ulong begin = 0, end = 0;
        check(clGetEventProfilingInfo(event, CL_PROFILING_COMMAND_START, sizeof(begin), &begin, nullptr));
        check(clGetEventProfilingInfo(event, CL_PROFILING_COMMAND_END, sizeof(end), &end, nullptr));
        check(clReleaseEvent(event));
        if (end <= begin) throw std::runtime_error("Duración OpenCL inválida");
        if (!i) continue;
        active_ns += end - begin;
        if (!memory) {
            const double flops = work * 4096.0 * 8 * 2;
            const double gflops = flops / (end - begin);
            peak = std::max(peak, gflops);
            if (compute_samples) {
                std::cout << "gpu," << i << ',' << flops << ',' << (end - begin) / 1e9
                          << ',' << gflops << ',' << name;
                if (sweep)
                    std::cout << ',' << work << ',' << local << ',' << work/local
                              << ',' << (separate ? "MUL+ADD" : "FMA");
                std::cout << '\n';
            }
        }
    }
    if (stream_samples) {
        const auto useful_bytes = passes * 3 * bytes;
        std::cout << "iteraciones,bytes_utiles,segundos_activos,GB_s_utiles\n"
                  << passes << ',' << useful_bytes << ',' << std::setprecision(12)
                  << active_ns / 1e9 << ',' << static_cast<double>(useful_bytes) / active_ns << '\n';
    } else if (!memory && !compute_samples)
        std::cout << "gpu_modelo,precision,pico_gflops\n" << name << ",FP64," << peak << '\n';
    for (auto buffer : buffers) clReleaseMemObject(buffer);
    clReleaseKernel(kernel);
    clReleaseProgram(program);
    clReleaseCommandQueue(queue);
    clReleaseContext(context);
    return 0;
} catch (const std::exception& error) {
    std::cerr << error.what() << '\n';
    return 1;
}
