"""Guarda los perfiles de OpenCL y los contadores exportados por el equipo."""
import json
import math
from datetime import datetime, timezone

from .comun import (DATA, RESULTS, WARMUP_EPOCHS, WARMUP_IMAGES, event, read_csv, run, save_meta,
                    sha, warmup_metadata, warmup_runs, write_csv)
from .gpu import GPU, gpu_measure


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


def kernel_metrics(output):
    resolution, launches, anomalies = map(int, event(
        output, r"^PROF resolucion timer: (\d+) ns \| lanzamientos: (\d+) \| anomalias: (\d+)$"))
    number = r"([\d.eE+\-]+)"
    kernel, gap, wall = map(float, event(output, rf"^PROF suma kernels: {number} us \| suma huecos: {number} us \| total reloj pared: {number} us$"))
    host = float(event(output, rf"^PROF lanzamiento host: {number} us$")[0])
    if (anomalies or launches < 1 or not all(map(math.isfinite, (kernel, gap, wall, host)))
            or not (kernel > 0 and gap >= 0 and 0 <= host <= wall and wall > 0)):
        raise ValueError("OpenCL devolvió tiempos de perfilado inválidos.")
    return {"kernel": "train", "resolucion_timer_ns": resolution, "lanzamientos": launches,
            "tiempo_acumulado_s": kernel/1e6, "huecos_entre_kernels_s": gap/1e6,
            "tiempo_total_s": wall/1e6, "tiempo_promedio_us": kernel/launches,
            "lanzamiento_host_us": host/launches, "overhead_lanzamiento_pct": host/wall*100}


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
    rows = []
    for config in configs.values():
        images, epochs = (int(config[key]) for key in ("imagenes_por_epoca", "epocas"))
        for repetition in range(1, args.repetitions + 1):
            print(f"Perfil GPU | {images} × {epochs} | repetición {repetition}", flush=True)
            log = folder/f"{images}-{epochs}-{repetition}.log"
            _, _, identity = gpu_measure(images, epochs, initial, build, executable, profile_log=log)
            if identity != expected:
                raise ValueError("El dispositivo o la precisión difieren de la campaña GPU.")
            rows.append({**config, "repeticion_perfil": repetition, "precision": identity[1],
                         "fuente": "eventos OpenCL", **kernel_metrics(log.read_text())})
    write_csv(folder/"kernels.csv", rows)
    save_meta(folder, {"completa": True, "campana": meta["campana"], "gpu_sha256": meta["gpu_sha256"],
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
        if scope not in ("DRAM sistema", "DRAM proceso", "DRAM GPU"):
            raise ValueError("Indica el alcance de DRAM: sistema, proceso o GPU.")
        if args.model != "gpu" and scope == "DRAM GPU":
            raise ValueError("El alcance DRAM GPU requiere una campaña GPU.")
        if signature is not None and signature != (source, scope):
            raise ValueError("Usa una sola fuente y alcance por archivo.")
        signature = source, scope
        seen.add(key)
        timings = exclusive_timings(row, args.model)
        latency = optional_number(row, "latencia_memoria_ns")
        seconds = optional_number(row, "intervalo_s")
        flops = optional_number(row, "operaciones_fp")
        byte_count = optional_number(row, "bytes_dram")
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
        rates = {
            "gflops": (flops/1e9)/seconds if flops is not None else None,
            "ancho_banda_GB_s": (byte_count/1e9)/seconds if byte_count is not None else None,
            "intensidad_flop_byte": flops/byte_count if flops is not None and byte_count else None,
        }
        if any(value is not None and not math.isfinite(value) for value in rates.values()):
            raise ValueError("Los contadores producen una tasa fuera de rango.")
        rows.append({**config, "repeticion_perfil": repetition, "fuente": source,
                     "alcance_memoria": scope, "precision": expected_precision,
                     "kernel": "train" if args.model == "gpu" else None,
                     "intervalo_s": seconds, "operaciones_fp": flops, "bytes_dram": byte_count,
                     "ocupacion_pct": occupancy, "pico_gflops": compute_peak, "pico_GB_s": bandwidth_peak,
                     "latencia_memoria_ns": latency, **timings, **rates})
    if not rows:
        raise ValueError("El archivo no contiene mediciones.")
    folder = new_folder(campaign, "contadores")
    (folder/"origen.csv").write_bytes(args.profile_csv.read_bytes())
    write_csv(folder/"contadores.csv", rows)
    print(folder)
