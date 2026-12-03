"""Campañas de perfilado con los ejecutables y entradas verificados del benchmark."""
import csv
import json
import json
import math
import os
import re
import statistics
import sys
import tempfile
from pathlib import Path

from .comun import (DATA, DL, RESULTS, SIMD, SRC, WARMUP_EPOCHS, WARMUP_IMAGES,
                    event, read_csv, run, save_meta, sha, warmup_runs, write_csv)
from .cpu import FP64_EVENTS, add_fp64_metrics, cpu_analytical, perf_counts
from .gpu import GPU, GPU_GROUP, GPU_LOCAL, gpu_measure
from .estadistica import mean_interval
from .memoria import BYTE_SCALES, imc_events, imc_run, system_memory, write_rate_summary
from .perfiles import analytic_flops, configuration, find_campaign, kernel_metrics, new_folder, train_logical_memory
from .reporte import reviewed_ceilings, roofline_points, roofline_points_data

DEFAULT_CAMPAIGNS = {"sequential": "A-20261202T062829860757Z",
                     "simd": "A-20261202T070419659310Z", "gpu": "A-20261202T162642490377Z"}
PRELOAD = "f145327e10b5f439902063e6667a5416811fede765ca469c31ed792123275c0c"
INTERVAL_MS = 500


def campaign_ceiling(model, device):
    root = DL/"resultados-generados"
    reference, measured_dram = reviewed_ceilings(root/"validacion-techos-B1Kn3Gj2",
                                                  roofline_points_data(), model, device)
    key = (device or "0", "FP64")
    _, dram, _ = reference[key]
    if model == "gpu":
        folder, file, field = "saturacion-techos-gbpogy66", "computo-gpu.csv", "pico_gflops"
    else:
        folder, file = "saturacion-cpu-verificada-WTnCQL4j", "computo-cpu.csv"
        field = "pico_avx2_fma_gflops" if model == "simd" else "pico_escalar_fma_gflops"
    rows = read_csv(root/folder/file)
    fma = [float(row["gflops"]) for row in rows if row["modo"] == model and row["operacion"] == "FMA"
           and (not device or row["dispositivo"] == device)]
    if not fma or not all(math.isfinite(value) and value > 0 for value in fma):
        raise ValueError(f"Faltan tasas de cómputo FMA verificadas en {folder}/{file}")
    dram_source = "validacion-techos-B1Kn3Gj2" if measured_dram else "roofline archivado"
    sweep = root/"saturacion-techos-4ptkf3fb"/f"meseta-dram-{'gpu' if device else 'cpu'}.csv"
    if sweep.is_file():
        plateau, = read_csv(sweep)
        if plateau["meseta_observada"] == "True":
            rate = float(plateau["pico_observado_GB_s"])
            if math.isfinite(rate) and rate > 0:
                dram = {**dram, "pico_GB_s": rate}
                dram_source = str(sweep.relative_to(root))
    return {key: ({field: max(fma)}, dram, f"cómputo: {folder}/{file}, DRAM: {dram_source}")}


def archive_inputs(args):
    if not args.campaign and (args.images, args.epochs, args.experiment) == (10000, 30, "A"):
        args.campaign = DEFAULT_CAMPAIGNS[args.model]
    campaign, meta = find_campaign(args)
    sizes = [args.images] if args.experiment == "A" else list(args.images_list)
    if (meta["experimento"], meta["imagenes"], meta["epocas"]) != (args.experiment, sizes, args.epochs):
        raise ValueError("La carga solicitada no coincide con la campaña seleccionada")
    if (meta["topologia"], meta["seed"], meta["learning_rate"], meta["orden"]) != (
            [784, 128, 64, 10], 1, .1, "primeras N imágenes, orden IDX"):
        raise ValueError("La campaña no tiene la topología, semilla, tasa y orden del protocolo")
    checksum = meta[f"{args.model}_sha256"]
    executable = (args.profile_bin or DL/"resultados-generados/binarios-originales"/
                  f"{args.model}-{checksum}").resolve()
    if not executable.is_file() or not os.access(executable, os.X_OK):
        raise ValueError(f"Binario original ausente o sin permiso de ejecución: {executable}. Usa PROFILE_BIN.")
    if sha(executable) != checksum:
        raise ValueError(f"SHA-256 del ejecutable no coincide: {executable}")
    initial = campaign/"inicial-f64.bin"
    if sha(initial) != meta.get("inicial_sha256", PRELOAD):
        raise ValueError(f"SHA-256 de la precarga no coincide: {initial}")
    names = {"train-images-idx3-ubyte", "train-labels-idx1-ubyte"}
    if set(meta["dataset"]) != names or any(sha(DATA/name) != meta["dataset"][name] for name in names):
        raise ValueError("El dataset difiere del utilizado en el benchmark")
    return campaign, meta, executable, initial


def validate_periodic(path, events, capture):
    """Contrasta cada contador con su resumen usando la precisión que imprimió perf."""
    windows, summaries = {}, {}
    for row in csv.reader(path.read_text().splitlines(), delimiter=";"):
        if len(row) < 6 or row[3].strip() not in events:
            continue
        stamp, value, unit, name, _, coverage = (field.strip() for field in row[:6])
        scale = BYTE_SCALES[unit]
        count = float(value)
        if not math.isfinite(count) or count < 0 or float(coverage) < 99.9:
            raise ValueError(f"Conteo o cobertura inválidos en {path}: {row}")
        # Cada valor impreso puede desviarse media unidad del último decimal.
        rounding = scale * 0.5 * 10**(-len(value.partition(".")[2]))
        if stamp == "summary":
            target = summaries
        else:
            time = float(stamp)
            if not math.isfinite(time) or time <= 0:
                raise ValueError(f"Marca temporal inválida en {path}: {stamp}")
            target = windows.setdefault(time, {})
        if name in target:
            raise ValueError(f"Evento duplicado en {path}: {name}")
        target[name] = count * scale, rounding
    if (not windows or set(summaries) != set(events)
            or any(set(window) != set(events) for window in windows.values())):
        raise ValueError(f"Serie IMC incompleta en {path}")
    delta, tolerance = 0., 0.
    rates = []
    previous = 0.
    for stamp, counts in sorted(windows.items()):
        rates.append(sum(value for value, _ in counts.values())/(stamp-previous)/1e9)
        previous = stamp
    for name, (summary, rounding) in summaries.items():
        total = math.fsum(window[name][0] for window in windows.values())
        bound = rounding + math.fsum(window[name][1] for window in windows.values())
        if abs(total-summary) > bound + 1e-3:
            raise ValueError(f"{name}: suma y resumen IMC difieren por encima del redondeo en {path}")
        delta += total-summary
        tolerance += bound
    return {"captura": path.name, "ventanas_validas": len(windows), "intervalo_s": capture[0],
            "bytes_dram": capture[3], "delta_suma_resumen_bytes": delta,
            "tolerancia_redondeo_bytes": tolerance, "mediana_GB_s": statistics.median(rates),
            "minimo_GB_s": min(rates), "maximo_GB_s": max(rates),
            "desviacion_GB_s": statistics.pstdev(rates)}


def cpu_launcher(args, executable, initial, folder):
    cpu = args.cpu
    cwd = SIMD if args.model == "simd" else SRC
    if cpu not in os.sched_getaffinity(0):
        raise ValueError(f"CPU {cpu} no está disponible")
    selected = ("cycles", "instructions", "cache-references", "cache-misses", *args.perf_events.split(","))
    events = [*(f"cpu_core/{name}/" if "/" not in name else name
                for name in selected if name),
              *(f"cpu_core/{name}/" for name in FP64_EVENTS), "duration_time", "task-clock"]
    perf = ["taskset", "-c", str(cpu), "perf", "stat", "--no-big-num", "-x", ";",
            "-e", ",".join(dict.fromkeys(events))]
    env = {**os.environ, "LC_ALL": "C", "DL_SEED": "1", "DL_QUIET": "1", "DL_H1": "128",
           "DL_H2": "64", "DL_EVALUATE_ONLY": "0", "DL_INITIAL_PARAMS": str(initial)}
    env.pop("DL_PARAMS", None)
    probe = folder/"cpu-preflight.csv"
    run([*perf, "-o", str(probe), "--", "true"], cwd, env=env)
    add_fp64_metrics(perf_counts(probe))
    for index in warmup_runs(args.warmup, args.model):
        warm = {**env, "DL_SAMPLES": str(WARMUP_IMAGES),
                "DL_TRAINING_CSV": str(folder/f"warmup-{index + 1}.csv")}
        run(["taskset", "-c", str(cpu), str(executable), str(WARMUP_EPOCHS)], cwd, env=warm)

    def measure(images, epochs, path, imc, final):
        raw = path/"perf-cpu.csv"
        history = path/"training.csv"
        sample = {**env, "DL_SAMPLES": str(images), "DL_TRAINING_CSV": str(history)}
        if final:
            sample["DL_PARAMS"] = str(final)
        output, capture = imc_run([*perf, "-o", str(raw), "--", str(executable), str(epochs)],
                                  cwd, sample, path/"imc.csv", imc, interval_ms=INTERVAL_MS)
        (path/"profile.log").write_text(output)
        counters = perf_counts(raw)
        add_fp64_metrics(counters)
        required = {"ciclos_cpu", "instrucciones", "referencias_cache", "fallos_cache", "tasa_fallos_cache_pct"}
        if not required.issubset(counters):
            raise ValueError(f"Faltan contadores de CPU en {raw}")
        counters["gflops_fp64_perf_proceso"] = counters.pop("gflops")
        for line in csv.reader(raw.read_text().splitlines(), delimiter=";"):
            if len(line) < 5:
                continue
            value, unit, name, _, coverage = line[:5]
            if (name.strip().split(":")[0] == "task-clock" and unit.strip() == "msec"
                    and value.strip() not in ("<not counted>", "<not supported>") and coverage.strip()
                    and float(coverage) >= 99.9):
                task_ms = float(value)
                if task_ms > 0:
                    counters["task_clock_ms"] = task_ms
                    counters["frecuencia_cpu_efectiva_GHz"] = counters["ciclos_cpu"]/task_ms/1e6
        duration = int(event(output, r"^Tiempo total: (\d+) us")[0])/1e6
        return read_csv(history), duration, capture, counters
    return measure


def gpu_launcher(args, executable, initial, folder, meta):
    expected = meta["gpu_modelo"], "FP64"
    if meta["precision"] != "FP64" or meta["gpu_configuracion"] != f"local={GPU_LOCAL}, grupo={GPU_GROUP}":
        raise ValueError("La configuración GPU no coincide con el protocolo FP64")
    for index in warmup_runs(args.warmup, "gpu"):
        warm = folder/f"warmup-{index + 1}"
        warm.mkdir()
        if gpu_measure(WARMUP_IMAGES, WARMUP_EPOCHS, initial, warm, executable)[2] != expected:
            raise ValueError("El dispositivo o la precisión no coinciden con el benchmark")

    def measure(images, epochs, path, imc, final):
        log = path/"profile.log"
        history, duration, identity, capture = gpu_measure(
            images, epochs, initial, path, executable, final=final, profile_log=log,
            imc_path=path/"imc.csv", memory_events=imc, interval_ms=INTERVAL_MS)
        if identity != expected:
            raise ValueError("El dispositivo o la precisión no coinciden con el benchmark")
        output = log.read_text()
        local, batch = map(int, event(output, r"^Work-group: P=(\d+) hilos .*G=(\d+) imagenes por kernel"))
        if (local, batch) != (GPU_LOCAL, min(images, GPU_GROUP)):
            raise ValueError("La geometría OpenCL medida difiere de la original")
        counters = kernel_metrics(output)
        if counters["lanzamientos"] != epochs * math.ceil(images / batch):
            raise ValueError("El número de invocaciones no coincide con el entrenamiento")
        labels = ("min", "mediana", "max")
        distribution = re.search(r"^PROF us/imagen \(kernel\) min/mediana/max: (\S+) / (\S+) / (\S+)", output, re.M)
        if distribution:
            counters.update({f"kernel_us_por_imagen_{label}": float(value)
                             for label, value in zip(labels, distribution.groups())})
        counters.update(gpu_local=local, gpu_grupo=batch, work_items=local, work_groups=1,
                        duraciones_individuales_estado="El binario original emite suma y estadísticos, no serie individual",
                        transferencias_estado="Sin tiempos de eventos de transferencia en el binario original")
        return history, duration/1000, capture, counters
    return measure


def training_stats(history, seconds, images, epochs):
    if len(history) != epochs or seconds <= 0:
        raise ValueError("Historial incompleto o tiempo de entrenamiento inválido")
    enriched = []
    previous = 0.
    for index, row in enumerate(history, 1):
        current = float(row["tiempo_acumulado_ms"])
        if int(row["epoca"]) != index or current <= previous or not all(
                math.isfinite(float(row[key])) for key in ("tiempo_acumulado_ms", "mse", "accuracy_pct")):
            raise ValueError("Historial de entrenamiento inválido")
        elapsed = current - previous
        enriched.append({**row, "tiempo_epoca_ms": elapsed, "tiempo_por_imagen_ms": elapsed/images,
                         "throughput_img_s": 1000*images/elapsed})
        previous = current
    total = images * epochs
    return enriched, {"tiempo_entrenamiento_perfil_ms": seconds*1000,
                      "tiempo_por_imagen_ms": seconds*1000/total, "throughput_img_s": total/seconds,
                      "mse": history[-1]["mse"], "accuracy_pct": history[-1]["accuracy_pct"]}


def summarize_metrics(folder, measured):
    fields = ("tiempo_entrenamiento_perfil_ms", "intervalo_s", "tiempo_por_imagen_ms", "throughput_img_s",
              "speedup_end_to_end", "eficiencia_paralela_end_to_end",
              "ciclos_cpu", "instrucciones", "ipc", "frecuencia_cpu_efectiva_GHz", "referencias_cache",
              "fallos_cache", "tasa_fallos_cache_pct", "fp64_escalar", "fp64_vector_128", "fp64_vector_256",
              "operaciones_fp64_perf", "fraccion_vectorizada_pct", "tiempo_acumulado_s", "lanzamientos",
              "tiempo_promedio_us", "lanzamiento_host_us", "huecos_entre_kernels_s", "operaciones_fp",
              "bytes_lectura", "bytes_escritura", "bytes_dram", "gflops", "ancho_banda_GB_s",
              "intensidad_flop_byte", "gflops_analiticos_entrenamiento", "eficiencia_roofline_pct",
              "porcentaje_pico_computo", "porcentaje_pico_memoria", "mse", "accuracy_pct")
    groups = {}
    for row in measured:
        groups.setdefault((row["modelo"], row["config_id"]), []).append(row)
    result = []
    for (model, config), rows in groups.items():
        for metric in fields:
            values = [float(row[metric]) for row in rows if row.get(metric) not in (None, "")]
            if not values:
                continue
            mean = statistics.fmean(values)
            std = statistics.stdev(values) if len(values) > 1 else None
            low, high = mean_interval(values)
            result.append({"modelo": model, "config_id": config, "metrica": metric, "n": len(values),
                           "media": mean, "mediana": statistics.median(values), "desviacion": std,
                           "minimo": min(values), "maximo": max(values),
                           "cv_pct": 100*std/abs(mean) if std is not None and mean else None,
                           "ic95_inferior": low, "ic95_superior": high})
    write_csv(folder/"estadisticas.csv", result)


def compare_completed(images, epochs):
    selected = {}
    identities = []
    for model in DEFAULT_CAMPAIGNS:
        kind = "gpu-profiles" if model == "gpu" else "profiles"
        profiles = sorted((RESULTS/model).glob(f"*/{kind}/*/metadata.json"),
                          key=lambda path: path.parent.name, reverse=True)
        for path in profiles:
            meta = json.loads(path.read_text())
            if (not meta.get("completa") or meta.get("repeticiones") != 20
                    or meta.get("protocolo") != "IMC-500-FP64"
                    or (meta.get("imagenes"), meta.get("epocas")) != (images, epochs)):
                continue
            rows = read_csv(path.with_name("roofline.csv"))
            if len(rows) == 20:
                selected[model] = rows
                identities.append((meta.get("precarga_sha256"), meta.get("dataset")))
                break
    if len(selected) != 3 or any(identity != identities[0] for identity in identities):
        return
    base = statistics.fmean(float(row["intervalo_s"]) for row in selected["sequential"])
    combined = []
    for model, lanes in (("sequential", 1), ("simd", 4), ("gpu", GPU_LOCAL)):
        for raw in selected[model]:
            row = {**raw, **{key: float(raw[key]) for key in (
                "intensidad_flop_byte", "gflops", "pico_gflops", "pico_GB_s")}}
            speedup = base/float(row["intervalo_s"])
            combined.append({**row, "speedup_end_to_end": speedup, "eficiencia_paralela_end_to_end": speedup/lanes,
                             "ventana_secuencial_media_s": base, "unidades_paralelas": lanes,
                             "recurso_paralelo": {"sequential":"hilo de referencia", "simd":"carril FP64 AVX2",
                                                  "gpu":"work-item lógico lanzado"}[model]})
    folder = Path(tempfile.mkdtemp(prefix="comparacion-perfiles-", dir=DL/"resultados-generados"))
    write_csv(folder/"roofline.csv", combined)
    summarize_metrics(folder, combined)
    print(folder/"roofline.csv", flush=True)


def profile(args):
    if args.repetitions < 1:
        raise ValueError("REPETITIONS debe ser positivo")
    gpu = args.model == "gpu"
    if gpu and (os.environ.get("DL_PROFILE_DIAG") == "1" or "DL_PROFILE_DEFERRED" in os.environ):
        raise ValueError("Deshabilita DL_PROFILE_DIAG y DL_PROFILE_DEFERRED en la campaña de producción")
    campaign, meta, executable, initial = archive_inputs(args)
    run(["sudo", "-n", "true"])
    smoke = args.profile_smoke
    if smoke:
        folder = Path(tempfile.mkdtemp(prefix=f"profile-prueba-{args.model}-", dir=DL/"resultados-generados"))
    else:
        folder = new_folder(campaign, "gpu-profiles" if gpu else "profiles")
    repetitions = 1 if smoke else args.repetitions
    print(folder, flush=True)
    if not gpu and args.cpu != 0:
        raise ValueError("Los techos FP64 verificados corresponden a CPU 0")
    ceiling = campaign_ceiling(args.model, meta.get("gpu_modelo") if gpu else None)
    info = {"completa": False, "campana": meta["campana"], "ejecutable": str(executable),
            "protocolo": "IMC-500-FP64" if args.experiment == "A" and args.warmup == 1 else "IMC-500-FP64-alternativo",
            "imagenes": args.images, "epocas": args.epochs,
            f"{args.model}_sha256": sha(executable), "precarga_sha256": sha(initial), "dataset": meta["dataset"],
            "repeticiones": repetitions, "cpu": None if gpu else args.cpu, "prueba_corta": smoke,
            "perf": run(["perf", "--version"]).strip(), "argv": sys.argv,
            "kernel": os.uname().release, "imc_intervalo_ms": INTERVAL_MS,
            "calentamiento": [args.warmup, WARMUP_IMAGES, WARMUP_EPOCHS],
            "referencia_techos": next(iter(ceiling.values()))[2],
            "gpu_configuracion": meta.get("gpu_configuracion")}
    save_meta(folder, info)
    imc = imc_events(folder, DL, os.environ)
    if not all(name.endswith(("/data_read/", "/data_write/")) for name in imc):
        raise ValueError("La campaña requiere contadores IMC de lecturas y escrituras")
    info["eventos_imc"] = imc
    save_meta(folder, info)
    measure = gpu_launcher(args, executable, initial, folder, meta) if gpu else cpu_launcher(args, executable, initial, folder)
    measured, kernels, analytical, timing, errors = [], [], [], [], []
    configs = {}
    for row in read_csv(campaign/"benchmark.csv"):
        configs.setdefault(row["config_id"], configuration(row))
    if smoke:
        configs = {"prueba": {"campana": meta["campana"], "modelo": args.model, "config_id": "prueba",
                             "imagenes_por_epoca": WARMUP_IMAGES, "epocas": WARMUP_EPOCHS}}
    if not configs:
        raise ValueError("La campaña no contiene configuraciones medidas")

    def idle(name):
        path = folder/f"reposo-{name}.csv"
        _, capture = imc_run(["/usr/bin/sleep", "1" if smoke else "30"], DL, os.environ, path, imc,
                             interval_ms=INTERVAL_MS)
        timing.append(validate_periodic(path, imc, capture))

    idle("antes")
    write_csv(folder/"diagnostico-temporal.csv", timing)
    for config in configs.values():
        images, epochs = (int(config[k]) for k in ("imagenes_por_epoca", "epocas"))
        flops = analytic_flops(args.model, meta, config)
        for repetition in range(1, repetitions + 1):
            print(f"{args.model} | {images} × {epochs} | repetición {repetition}/{repetitions}", flush=True)
            for attempt in range(1, 4):
                path = folder/f"{images}-{epochs}-{repetition}-{attempt}"
                path.mkdir()
                try:
                    history, seconds, capture, counters = measure(
                        images, epochs, path, imc, path/"final.bin" if repetition == 1 else None)
                    quality = validate_periodic(path/"imc.csv", imc, capture)
                    history, training = training_stats(history, seconds, images, epochs)
                    row = {**config, "precision": "FP64", "repeticion_perfil": repetition,
                           "intento_perfil": attempt, "cpu": None if gpu else args.cpu,
                           "fuente_fp": "FLOPs analíticos del entrenamiento",
                           "gflops_analiticos_entrenamiento": flops/seconds/1e9, **training}
                    sample = {**row, **counters, **system_memory(capture, flops, imc)}
                    if not math.isclose(sample["gflops"],
                                        sample["intensidad_flop_byte"] * sample["ancho_banda_GB_s"],
                                        rel_tol=1e-12):
                        raise ValueError("El punto Roofline no cumple GFLOP/s = intensidad × GB/s")
                    point, = roofline_points(args.model, [sample], ceiling, meta.get("gpu_modelo") if gpu else None)
                    point["porcentaje_pico_computo"] = 100*point["gflops"]/point["pico_gflops"]
                    point["porcentaje_pico_memoria"] = 100*point["ancho_banda_GB_s"]/point["pico_GB_s"]
                except (ValueError, OSError, KeyError) as error:
                    errors.append({"repeticion": repetition, "intento": attempt, "ruta": str(path), "error": str(error)})
                    write_csv(folder/"errores.csv", errors)
                    print(f"Captura inválida: {error}", file=sys.stderr, flush=True)
                    if attempt == 3:
                        raise ValueError(f"No se completó la repetición {repetition}; consulta {folder/'errores.csv'}") from error
                    continue
                break
            write_csv(path/"training-validado.csv", history)
            measured.append(point)
            timing.append({"repeticion": repetition, "ruta": str(path), **quality})
            if gpu:
                arithmetic = {"operaciones_fp_estimadas": flops,
                              "gflops_estimados": flops/counters["tiempo_acumulado_s"]/1e9}
                kernels.append({**row, **counters, **arithmetic, "fuente": "eventos OpenCL",
                                "alcance_temporal": "kernel train"})
                analytical.append({**row, **arithmetic, **train_logical_memory({**row, **arithmetic}, meta["topologia"]),
                                   "kernel": "train", "nivel_memoria": "global lógica OpenCL"})
            else:
                analytical.append({**row, **cpu_analytical(config, meta["topologia"], args.model),
                                   "operaciones_fp_estimadas": flops})
            write_csv(folder/("end_to_end.csv" if gpu else "capturas-validadas.csv"), measured)
            write_csv(folder/"diagnostico-temporal.csv", timing)
    idle("despues")
    write_csv(folder/"diagnostico-temporal.csv", timing)
    before, after = (timing[i]["mediana_GB_s"] for i in (0, -1))
    info["reposo_variacion_relativa"] = abs(after-before)/max(before, after) if max(before, after) else 0
    info["reposo_variable"] = info["reposo_variacion_relativa"] >= .25
    if info["reposo_variable"]:
        print("El tráfico de fondo cambió entre los controles de reposo; se conserva el tráfico global.", flush=True)
    write_csv(folder/"analitico.csv", analytical)
    write_rate_summary(folder/"resumen_analitico.csv", analytical)
    write_csv(folder/"roofline.csv", measured)
    summarize_metrics(folder, measured)
    if gpu:
        from .gpu_diagnostico import diagnose
        diagnose(folder, executable, initial, meta["gpu_modelo"], args.vtune,
                 vtune_images=100 if smoke else 1000, vtune_epochs=2 if smoke else 3,
                 vtune_repetitions=1 if smoke else 3)
        write_rate_summary(folder/"resumen_kernel.csv", kernels)
        write_rate_summary(folder/"resumen_end_to_end.csv", measured)
        write_csv(folder/"kernels.csv", kernels)
    else:
        pebs = DL/"resultados-generados/validacion-rubrica-sGwX254j/latencia"
        if (pebs/"resumen.csv").is_file():
            write_csv(folder/"pebs.csv", [{**row, "procedencia": str(pebs), "imagenes": 1000, "epocas": 2,
                      "cpu": 0, "evento": "perf mem record -U -t load --ldlat 30"}
                      for row in read_csv(pebs/"resumen.csv") if row["modelo"] == args.model])
        info["latencia_pebs"] = str(pebs) if (folder/"pebs.csv").is_file() else "sin captura archivada"
        write_csv(folder/"disponibilidad.csv", [
            {"metrica": "frecuencia_cpu_efectiva_GHz",
             "estado": "medida" if all("frecuencia_cpu_efectiva_GHz" in row for row in measured) else "captura incompleta",
             "motivo": "ciclos / task-clock; ventanas de proceso"},
            {"metrica": "latencia_uso_PEBS", "estado": "reutilizada" if (folder/"pebs.csv").is_file() else "no disponible",
             "motivo": info["latencia_pebs"]},
            {"metrica": "cache_por_nivel", "estado": "no medido", "motivo": "eventos genéricos de caché en la campaña"},
            {"metrica": "utilizacion_temporal_unidades", "estado": "no medido",
             "motivo": "FP64 empaquetado caracteriza operaciones, no ciclos de actividad"},
        ])
        write_rate_summary(folder/"resumen_metricas.csv", measured)
        write_csv(folder/"profiling.csv", measured)
    save_meta(folder, {**info, "completa": True})
    print(folder/"roofline.csv", flush=True)
    if not smoke and repetitions == 20 and args.experiment == "A":
        compare_completed(args.images, args.epochs)
