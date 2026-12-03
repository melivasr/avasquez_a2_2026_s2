#pragma once

#include <CL/cl.h>

#include <algorithm>
#include <array>
#include <cstddef>
#include <deque>
#include <iostream>
#include <vector>

class OpenClProfile {
    struct Pending { cl_event event; int images; };
    struct Sample {
        int images;
        std::array<cl_ulong, 4> timestamp{};
        std::array<cl_int, 4> status{};
    };
    std::deque<Pending> pending;
    std::vector<Sample> samples;
    bool diagnostic;

public:
    explicit OpenClProfile(bool diagnostic) : diagnostic(diagnostic) {}
    OpenClProfile(const OpenClProfile&) = delete;
    OpenClProfile& operator=(const OpenClProfile&) = delete;
    ~OpenClProfile() {
        for (const auto& item : pending) clReleaseEvent(item.event);
    }

    void add(cl_event event, int images) { pending.push_back({event, images}); }

    void collect(bool complete = false) {
        while (!pending.empty()) {
            const auto item = pending.front();
            if (!complete) {
                cl_int state = CL_QUEUED;
                if (clGetEventInfo(item.event, CL_EVENT_COMMAND_EXECUTION_STATUS,
                                   sizeof(state), &state, nullptr) != CL_SUCCESS || state > CL_COMPLETE)
                    break;
            }
            Sample sample{item.images};
            constexpr std::array<cl_profiling_info, 4> keys = {
                CL_PROFILING_COMMAND_QUEUED, CL_PROFILING_COMMAND_SUBMIT,
                CL_PROFILING_COMMAND_START, CL_PROFILING_COMMAND_END
            };
            for (std::size_t i = diagnostic ? 0 : 2; i < keys.size(); ++i) {
                sample.status[i] = clGetEventProfilingInfo(item.event, keys[i], sizeof(cl_ulong),
                                                           &sample.timestamp[i], nullptr);
            }
            samples.push_back(sample);
            clReleaseEvent(item.event);
            pending.pop_front();
        }
    }

    void correlate(cl_device_id device, const char* phase) const {
        if (!diagnostic) return;
        cl_ulong device_ns = 0, host_ns = 0;
        const cl_int status = clGetDeviceAndHostTimer(device, &device_ns, &host_ns);
        std::cerr << "PROF reloj fase=" << phase << " rc=" << status;
        if (status == CL_SUCCESS)
            std::cerr << " device_ns=" << device_ns << " host_ns=" << host_ns;
        std::cerr << '\n';
    }

    void report(std::size_t resolution, double wall_us, double enqueue_us) const {
        double kernel_us = 0, gap_us = 0;
        std::size_t bad_duration = 0, bad_gap = 0;
        const auto valid = [](const Sample& s) {
            return s.status[2] == CL_SUCCESS && s.status[3] == CL_SUCCESS &&
                   s.timestamp[3] > s.timestamp[2];
        };
        std::vector<bool> suspect(samples.size());
        std::vector<double> per_image;
        for (std::size_t i = 0; i < samples.size(); ++i) {
            const auto& s = samples[i];
            const auto start = s.timestamp[2], end = s.timestamp[3];
            const bool duration_ok = valid(s) && (end - start) / 1e3 <= wall_us;
            if (duration_ok) {
                const double duration_us = (end - start) / 1e3;
                kernel_us += duration_us;
                per_image.push_back(duration_us / s.images);
            } else {
                ++bad_duration;
            }
            bool gap_ok = true;
            if (i) {
                const auto& previous = samples[i - 1];
                const auto previous_end = previous.timestamp[3];
                gap_ok = valid(previous) && duration_ok && start >= previous_end &&
                         (start - previous_end) / 1e3 <= wall_us;
                if (gap_ok) gap_us += (start - previous_end) / 1e3;
                else {
                    ++bad_gap;
                    suspect[i - 1] = true;
                }
            }
            suspect[i] = suspect[i] || !duration_ok || !gap_ok;
        }
        // Se comparan relojes independientes. El margen es de un tick por intervalo.
        const double margin_us = resolution * (samples.size() + 1.0) / 1e3;
        if (kernel_us > wall_us + margin_us) ++bad_duration;
        if (kernel_us + gap_us > wall_us + margin_us) ++bad_gap;
        if (diagnostic) {
            for (std::size_t i = 0; i < samples.size(); ++i) {
                if (!suspect[i] && !(i && suspect[i - 1]) &&
                    !(i + 1 < samples.size() && suspect[i + 1])) continue;
                const auto& s = samples[i];
                std::cerr << "PROF evento indice=" << i << " imagenes=" << s.images;
                constexpr const char* names[] = {"queued", "submit", "start", "end"};
                for (std::size_t field = 0; field < s.timestamp.size(); ++field)
                    std::cerr << ' ' << names[field] << "_ns=" << s.timestamp[field]
                              << " rc_" << names[field] << '=' << s.status[field];
                std::cerr << '\n';
            }
        }
        std::cerr << "PROF resolucion timer: " << resolution << " ns | lanzamientos: " << samples.size()
                  << " | anomalias: " << bad_duration + bad_gap << '\n'
                  << "PROF calidad: duraciones_invalidas=" << bad_duration
                  << " huecos_invalidos=" << bad_gap << '\n'
                  << "PROF suma kernels: " << kernel_us << " us | suma huecos: " << gap_us
                  << " us | total reloj pared: " << wall_us << " us\n"
                  << "PROF lanzamiento host: " << enqueue_us << " us\n";
        if (!bad_duration && !per_image.empty()) {
            std::sort(per_image.begin(), per_image.end());
            std::cerr << "PROF us/imagen (kernel) min/mediana/max: "
                      << per_image.front() << " / " << per_image[per_image.size() / 2]
                      << " / " << per_image.back() << '\n';
        }
    }
};
