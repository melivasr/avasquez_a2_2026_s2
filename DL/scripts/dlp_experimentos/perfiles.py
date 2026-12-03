"""Guarda los perfiles de OpenCL y los contadores exportados por el equipo."""
import json
import math
import os
import re
from datetime import datetime, timezone

from .comun import (DATA, RESULTS, WARMUP_EPOCHS, WARMUP_IMAGES, event, read_csv, run, save_meta,
                    sha, warmup_metadata, warmup_runs, write_csv)
from .cpu import cpu_analytical
from .gpu import GPU, gpu_measure
from .memoria import imc_events, rates, system_memory, write_rate_summary


def find_campaign(args):
    for path in sorted((RESULTS/args.model).glob("*/metadata.json"), reverse=True):
        meta = json.loads(path.read_text())
        if not meta.get("completa") or meta.get("validacion"):
            continue
        if args.campaign:
            matches = meta["campana"] == args.campaign
        else:
            matches = (meta["experimento"] == args.experiment and meta["epocas"] == args.epochs
                       and meta["imagenes"] == ([args.images] if args.experiment == "A" else list(args.images_list)))
        if matches:
            return path.parent, meta
    raise ValueError("Primero mide una campaña compatible o indica CAMPAIGN.")


def new_folder(campaign, kind):
    stamp = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%S%fZ")
    folder = campaign/kind/stamp
    folder.mkdir(parents=True)
    return folder


def configuration(row):
    return {key: row[key] for key in ("campana", "modelo", "config_id", "imagenes_por_epoca", "epocas")}


class InvalidKernelTiming(ValueError):
    """La ejecución terminó, pero la captura OpenCL no es utilizable."""


def kernel_metrics(output):
    resolution, launches, anomalies = map(int, event(
        output, r"^PROF resolucion timer: (\d+) ns \| lanzamientos: (\d+) \| anomalias: (\d+)$"))
    number = r"([\d.eE+\-]+)"
    kernel, gap, wall = map(float, event(output, rf"^PROF suma kernels: {number} us \| suma huecos: {number} us \| total reloj pared: {number} us$"))
    host = float(event(output, rf"^PROF lanzamiento host: {number} us$")[0])
    quality = re.search(r"^PROF calidad: duraciones_invalidas=(\d+) huecos_invalidos=(\d+)$", output, re.M)
    if quality:
        bad_duration, bad_gap = map(int, quality.groups())
    else:
        # El formato anterior mezclaba duración inválida y orden inválido.
        bad_duration, bad_gap = anomalies, anomalies
    if (bad_duration or launches < 1 or not all(map(math.isfinite, (kernel, wall, host)))
            or not (kernel > 0 and 0 <= host <= wall and wall > 0)):
        raise InvalidKernelTiming(f"OpenCL devolvió duraciones inválidas ({bad_duration} anomalías).")
    margin_us = resolution * (launches + 1) / 1e3 + 100  # resolución y redondeo del log legado
    if not math.isfinite(gap) or gap < 0 or kernel + gap > wall + margin_us:
        bad_gap = max(bad_gap, 1)
    return {"kernel": "train", "resolucion_timer_ns": resolution, "lanzamientos": launches,
            "tiempo_acumulado_s": kernel/1e6, "huecos_entre_kernels_s": None if bad_gap else gap/1e6,
            "huecos_invalidos": bad_gap, "tiempo_total_s": wall/1e6,
            "tiempo_promedio_us": kernel/launches, "lanzamiento_host_us": host/launches,
            "overhead_lanzamiento_pct": host/wall*100}


def train_arithmetic(row, topology):
    """Cuenta operaciones del código OpenCL de train, sin contar exp."""
    inputs, h1, h2, outputs = topology
    first_weights = inputs * h1
    later_weights = h1 * h2 + h2 * outputs
    forward = 2 * (first_weights + later_weights) + 2 * (h1 + h2 + outputs)
    output_gradient_and_metrics = 10 * outputs + 3
    hidden_backprop = 5 * later_weights + 5 * (h1 + h2)
    first_update = h1 + 2 * first_weights
    flops_per_image = forward + output_gradient_and_metrics + hidden_backprop + first_update
    flops = flops_per_image * int(row["imagenes_por_epoca"]) * int(row["epocas"])
    return {"operaciones_fp_estimadas": flops,
            "gflops_estimados": flops / (float(row["tiempo_acumulado_s"]) * 1e9)}


def analytic_flops(model, meta, row):
    if model == "gpu":
        return train_arithmetic({**row, "tiempo_acumulado_s": 1}, meta["topologia"])["operaciones_fp_estimadas"]
    return cpu_analytical(row, meta["topologia"], model)["operaciones_fp_estimadas"] + 3 * int(row["epocas"])


def train_logical_memory(row, topology):
    """Accesos globales expresados en el código, antes de cachés y optimizaciones."""
    inputs, h1, h2, outputs = topology
    first_weights = inputs * h1
    later_weights = h1 * h2 + h2 * outputs
    activations = h1 + h2 + outputs
    reads = (2 * (first_weights + later_weights) + activations  # forward
             + 12 * outputs + 2  # gradiente de salida, sesgo y métricas
             + 5 * later_weights + 4 * (h1 + h2)  # backprop y actualización
             + h1 + 2 * first_weights)  # g reutilizado en cada fila
    writes = activations + 2 * outputs + 2 + later_weights + 2 * (h1 + h2) + first_weights
    scalar_bytes = {"FP64": 8, "FP32": 4}[row["precision"]]
    scale = scalar_bytes * int(row["imagenes_por_epoca"]) * int(row["epocas"])
    total = (reads + writes) * scale
    return {"bytes_lectura_logicos": reads * scale, "bytes_escritura_logicos": writes * scale,
            "bytes_memoria_logicos": total,
            "intensidad_logica_flop_byte": row["operaciones_fp_estimadas"] / total}


def profile_gpu(args, build):
    if args.repetitions < 1:
        raise ValueError("Las repeticiones deben ser positivas.")
    campaign, meta = find_campaign(args)
    executable = build/"mlp_gpu"
    run(["make", "-C", str(GPU), f"BUILD_DIR={build}", executable])
    if sha(executable) != meta["gpu_sha256"]:
        raise ValueError("El binario GPU difiere del de la campaña. Corre de nuevo su benchmark o escalabilidad.")
    if any(sha(DATA/name) != checksum for name, checksum in meta["dataset"].items()):
        raise ValueError("El dataset cambió desde la campaña.")
    initial = campaign/"inicial-f64.bin"
    expected = meta["gpu_modelo"], meta["precision"]
    folder = new_folder(campaign, "gpu-profiles")
    configs = {row["config_id"]: configuration(row) for row in read_csv(campaign/"benchmark.csv")}
    for _ in warmup_runs(args.warmup, "gpu"):
        _, _, identity = gpu_measure(WARMUP_IMAGES, WARMUP_EPOCHS, initial, build, executable)
        if identity != expected:
            raise ValueError("El dispositivo o la precisión difieren de la campaña GPU.")
    memory_events = imc_events(folder, GPU, os.environ) if args.perf_imc else []
    rows, end_to_end, analytical = [], [], []
    for config in configs.values():
        images, epochs = (int(config[key]) for key in ("imagenes_por_epoca", "epocas"))
        for repetition in range(1, args.repetitions + 1):
            print(f"Perfil GPU | {images} × {epochs} | repetición {repetition}", flush=True)
            stem = f"{images}-{epochs}-{repetition}"
            for attempt in range(1, 4):
                suffix = "" if attempt == 1 else f"-intento-{attempt}"
                log = folder/f"{stem}{suffix}.log"
                final = folder/f"{images}-{epochs}-final.bin" if repetition == 1 else None
                result = gpu_measure(images, epochs, initial, build, executable, profile_log=log, final=final,
                                     imc_path=log.with_suffix(".imc.csv") if memory_events else None,
                                     memory_events=memory_events)
                history, duration, identity = result[:3]
                if identity != expected:
                    raise ValueError("El dispositivo o la precisión difieren de la campaña GPU.")
                try:
                    timing = kernel_metrics(log.read_text())
                except InvalidKernelTiming as error:
                    if attempt == 3:
                        raise InvalidKernelTiming(f"{error} Tres intentos fallidos. Consulta {log}.") from error
                    print(f"{error} Reintento {attempt + 1}/3 de la repetición {repetition}.", flush=True)
                else:
                    if timing["huecos_invalidos"]:
                        print("Huecos OpenCL inválidos. Se conservan las duraciones válidas.", flush=True)
                    break
            write_csv(folder/f"{stem}-training.csv", history)
            row = {**config, "repeticion_perfil": repetition, "precision": identity[1],
                   "tiempo_entrenamiento_perfil_ms": duration, "fuente": "eventos OpenCL",
                   "intento_perfil": attempt, **timing}
            arithmetic = train_arithmetic(row, meta["topologia"])
            rows.append({**row, **arithmetic, "alcance_temporal": "kernel train",
                         "estado_medicion": "DRAM atribuible a train no capturada por OpenCL"})
            analytical.append({**config, "repeticion_perfil": repetition, "precision": identity[1],
                               "kernel": "train", "nivel_memoria": "global lógica OpenCL",
                               "metodo_medicion": "análisis del código OpenCL",
                               **arithmetic, **train_logical_memory({**row, **arithmetic}, meta["topologia"])})
            flops = arithmetic["operaciones_fp_estimadas"]
            if memory_events:
                whole_process = system_memory(result[3], flops, memory_events)
            else:
                seconds = result[3][0]
                whole_process = {"intervalo_s": seconds, "operaciones_fp": flops,
                                 "alcance_temporal": "proceso completo (reloj del host)",
                                 "estado_medicion": "IMC desactivado", **rates(seconds, flops, None)}
            end_to_end.append({**config, "repeticion_perfil": repetition, "precision": identity[1],
                               "fuente_fp": "operaciones estimadas del kernel train, sin exp",
                               **whole_process})
    write_csv(folder/"end_to_end.csv", end_to_end)
    write_csv(folder/"analitico.csv", analytical)
    write_rate_summary(folder/"resumen_kernel.csv", rows)
    write_rate_summary(folder/"resumen_end_to_end.csv", end_to_end)
    write_rate_summary(folder/"resumen_analitico.csv", analytical)
    write_csv(folder/"kernels.csv", rows)
    save_meta(folder, {"completa": True, "campana": meta["campana"], "gpu_sha256": meta["gpu_sha256"],
                       "diagnostico_opencl": os.environ.get("DL_PROFILE_DIAG") == "1",
                       "consulta_eventos": "diferida" if "DL_PROFILE_DEFERRED" in os.environ else "temprana",
                       "repeticiones": args.repetitions, "calentamiento": warmup_metadata(args.warmup)})
    print(folder)


def optional_number(row, key, minimum=0):
    value = (row.get(key) or "").strip()
    if not value:
        return None
    value = float(value)
    if not math.isfinite(value) or value < minimum:
        raise ValueError(f"Valor inválido en {key}.")
    return value


TIMING_FIELDS = ("kernel_s", "coordinacion_s", "transferencias_s", "sincronizacion_otros_s")


def exclusive_timings(row, model):
    parts = {key: optional_number(row, key) for key in TIMING_FIELDS}
    total = optional_number(row, "tiempo_total_s")
    exclusive = row.get("intervalos_excluyentes")
    if total is None and all(value is None for value in parts.values()) and not exclusive:
        return {}
    if (model != "gpu" or exclusive != "1" or not total
            or any(value is None for value in parts.values())
            or not math.isclose(sum(parts.values()), total, rel_tol=.001)):
        raise ValueError("La distribución GPU requiere cuatro intervalos exclusivos que sumen el tiempo total.")
    return {**parts, "tiempo_total_s": total, "intervalos_excluyentes": 1}


def import_counters(args):
    """Calcula las tasas con contadores que cubren el mismo intervalo de medición."""
    if not args.campaign or args.profile_csv is None:
        raise ValueError("Indica CAMPAIGN y PROFILE_CSV para importar los contadores.")
    campaign, meta = find_campaign(args)
    configs = {row["config_id"]: configuration(row) for row in read_csv(campaign/"benchmark.csv")}
    expected_precision = meta.get("precision", "FP64")
    rows = []
    seen = set()
    signature = None
    for row in read_csv(args.profile_csv):
        config = configs.get(row.get("config_id"))
        repetition = int(row.get("repeticion_perfil") or "0")
        key = row.get("config_id"), repetition
        source = (row.get("fuente") or "").strip()
        scope = (row.get("alcance_memoria") or "").strip()
        if not config or repetition < 1 or key in seen or not source:
            raise ValueError("Cada fila requiere un config_id de la campaña, repetición única y fuente.")
        if row.get("precision") != expected_precision:
            raise ValueError(f"La precisión debe coincidir con la campaña ({expected_precision}).")
        level = (row.get("nivel_memoria") or "DRAM").strip()
        if scope not in ("DRAM sistema", "DRAM proceso", "DRAM GPU", "GPU"):
            raise ValueError("Indica el alcance de memoria: DRAM sistema, DRAM proceso, DRAM GPU o GPU.")
        if (scope == "GPU") == (level == "DRAM"):
            raise ValueError("El nivel DRAM requiere un alcance DRAM y otros niveles requieren alcance GPU.")
        if args.model != "gpu" and scope in ("GPU", "DRAM GPU"):
            raise ValueError("El alcance DRAM GPU requiere una campaña GPU.")
        temporal = (row.get("alcance_temporal") or ("kernel train" if args.model == "gpu"
                                                   else "proceso completo")).strip()
        if args.model == "gpu" and temporal == "kernel train" and scope == "DRAM sistema":
            raise ValueError("Los bytes del sistema completo no se pueden atribuir a train.")
        current_signature = source, scope, level, temporal
        if signature is not None and signature != current_signature:
            raise ValueError("Usa una sola fuente, ventana, alcance y nivel por archivo.")
        signature = current_signature
        seen.add(key)
        timings = exclusive_timings(row, args.model)
        latency = optional_number(row, "latencia_memoria_ns")
        seconds = optional_number(row, "intervalo_s")
        flops = optional_number(row, "operaciones_fp")
        read_bytes = optional_number(row, "bytes_lectura")
        write_bytes = optional_number(row, "bytes_escritura")
        dram_bytes = optional_number(row, "bytes_dram")
        memory_bytes = optional_number(row, "bytes_memoria")
        if level != "DRAM" and dram_bytes is not None:
            raise ValueError("Reserva bytes_dram para tráfico físico DRAM.")
        totals = [value for value in (dram_bytes, memory_bytes) if value is not None]
        if read_bytes is not None and write_bytes is not None:
            totals.append(read_bytes + write_bytes)
        average_bandwidth = optional_number(row, "ancho_banda_GB_s")
        if average_bandwidth is not None:
            if not seconds:
                raise ValueError("El ancho de banda promedio requiere la duración de su intervalo.")
            if not totals:
                totals.append(average_bandwidth * seconds * 1e9)
        if totals and any(not math.isclose(value, totals[0], rel_tol=1e-6) for value in totals):
            raise ValueError("Los totales de bytes no coinciden.")
        byte_count = totals[0] if totals else None
        occupancy = optional_number(row, "ocupacion_pct")
        compute_peak = optional_number(row, "pico_gflops")
        bandwidth_peak = optional_number(row, "pico_GB_s")
        if any(value is not None for value in (flops, byte_count, occupancy)) and not seconds:
            raise ValueError("Los contadores requieren un intervalo positivo.")
        if not timings and all(value is None for value in (flops, byte_count, occupancy, latency)):
            raise ValueError("Indica al menos una métrica observada.")
        if occupancy is not None and (args.model != "gpu" or occupancy > 100):
            raise ValueError("La ocupación requiere GPU y un porcentaje entre 0 y 100.")
        if (compute_peak is not None or bandwidth_peak is not None) and not (
            compute_peak and bandwidth_peak and flops and byte_count
        ):
            raise ValueError("Roofline requiere ambos techos positivos, FLOP y bytes del mismo intervalo.")
        measured_rates = rates(seconds, flops, byte_count)
        if any(value is not None and not math.isfinite(value) for value in measured_rates.values()):
            raise ValueError("Los contadores producen una tasa fuera de rango.")
        roof = {}
        if compute_peak and bandwidth_peak:
            transition = compute_peak / bandwidth_peak
            intensity = measured_rates["intensidad_flop_byte"]
            attainable = min(compute_peak, bandwidth_peak * intensity)
            roof = {"punto_transicion": transition, "rendimiento_alcanzable_gflops": attainable,
                    "eficiencia_roofline_pct": 100 * measured_rates["gflops"] / attainable,
                    "region_roofline": "Memory bound" if intensity < transition else "Compute bound"}
        rows.append({**config, "repeticion_perfil": repetition, "fuente": source,
                     "alcance_memoria": scope, "nivel_memoria": level, "precision": expected_precision,
                     "kernel": "train" if args.model == "gpu" and temporal == "kernel train" else None,
                     "alcance_temporal": temporal, "fuente_fp": row.get("fuente_fp") or source,
                     "fuente_memoria": row.get("fuente_memoria") or source,
                     "metodo_medicion": row.get("metodo_medicion") or "contadores importados",
                     "estado_medicion": row.get("estado_medicion") or "importado",
                     "intervalo_s": seconds, "operaciones_fp": flops,
                     "bytes_dram": byte_count if level == "DRAM" else None,
                     "bytes_memoria": byte_count if level != "DRAM" else None,
                     "bytes_lectura": read_bytes, "bytes_escritura": write_bytes,
                     "ocupacion_pct": occupancy, "pico_gflops": compute_peak, "pico_GB_s": bandwidth_peak,
                     "latencia_memoria_ns": latency, **timings, **measured_rates, **roof})
    if not rows:
        raise ValueError("El archivo no contiene mediciones.")
    folder = new_folder(campaign, "contadores")
    (folder/"origen.csv").write_bytes(args.profile_csv.read_bytes())
    write_rate_summary(folder/"resumen_metricas.csv", rows)
    write_csv(folder/"contadores.csv", rows)
    print(folder)
