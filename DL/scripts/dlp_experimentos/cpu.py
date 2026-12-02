"""Mediciones de Sequential y SIMD, y captura opcional de contadores perf."""
import csv
import json
import os
import subprocess
from datetime import datetime, timezone
from pathlib import Path

from .comun import (RESULTS, SIMD, SRC, WARMUP_EPOCHS, WARMUP_IMAGES, event, read_csv, run,
                    save_meta, sha, warmup_metadata, warmup_runs, write_csv)
from .estadistica import groups

FP64_EVENTS = {
    "fp_arith_ops_retired.scalar_double": ("fp64_escalar", 1),
    "fp_arith_ops_retired.128b_packed_double": ("fp64_vector_128", 2),
    "fp_arith_ops_retired.256b_packed_double": ("fp64_vector_256", 4),
}


def cpu_measure(images, epochs, initial, folder, executable, evaluate=False, final=None, cwd=SRC):
    """Ejecuta Sequential o SIMD y devuelve el historial por época y el tiempo de entrenamiento en ms."""
    path = folder / "cpu-training.csv"
    env = {**os.environ, "DL_SEED": "1", "DL_SAMPLES": str(images), "DL_QUIET": "1", "DL_H1": "128", "DL_H2": "64",
           "DL_INITIAL_PARAMS": str(initial), "DL_TRAINING_CSV": str(path),
           "DL_EVALUATE_ONLY": str(int(evaluate))}
    env.pop("DL_PARAMS", None)
    if final:
        env["DL_PARAMS"] = str(final)
    output = run([str(executable), str(epochs)], cwd, env=env)
    return read_csv(path), int(event(output, r"^Tiempo total: (\d+) us")[0]) / 1000


def perf_counts(path):
    """Lee la salida de perf stat y calcula el IPC y la tasa de fallos con contadores válidos."""
    fields = dict(zip(("cycles", "instructions", "cache-references", "cache-misses"),
                      ("ciclos_cpu", "instrucciones", "referencias_cache", "fallos_cache")))
    fields.update({event: field for event, (field, _) in FP64_EVENTS.items()})
    fields["duration_time"] = "duracion_perf_ns"
    measured = {}
    for row in csv.reader(path.read_text().splitlines(), delimiter=";"):
        if len(row) < 5:
            continue
        value, _, event, _, running = row[:5]
        name = event.strip().split(":")[0].split("/")
        key = fields.get(name[1] if len(name) >= 3 else name[0])
        if key is None or not value.strip().isdigit():
            continue
        if key in measured or not running or float(running.strip().rstrip("%")) < 99.9:
            raise ValueError(f"Contador multiplexado o ambiguo: {event}")
        measured[key] = int(value)
    if not measured:
        raise ValueError(f"Sin contadores utilizables en {path}")
    if measured.get("ciclos_cpu") and "instrucciones" in measured:
        measured["ipc"] = measured["instrucciones"]/measured["ciclos_cpu"]
    if measured.get("referencias_cache") and "fallos_cache" in measured:
        measured["tasa_fallos_cache_pct"] = 100*measured["fallos_cache"]/measured["referencias_cache"]
    return measured


def add_fp64_metrics(measured):
    """Usa los eventos FP64 y la duración de la misma corrida de perf."""
    if not all(field in measured for field, _ in FP64_EVENTS.values()) or not measured.get("duracion_perf_ns"):
        raise ValueError("perf no devolvió los tres contadores FP64 y la duración de la corrida")
    flops = sum(measured[field]*lanes for field, lanes in FP64_EVENTS.values())
    measured["operaciones_fp64_perf"] = flops
    measured["gflops"] = flops/measured["duracion_perf_ns"]
    if flops:
        measured["fraccion_vectorizada_pct"] = 100*(flops-measured["fp64_escalar"])/flops
    return measured


def profile_cpu(args, build):
    """Corre perf en una CPU fija y usa SHA-256 para comprobar que el ejecutable sea el mismo."""
    model = args.model
    cpu_dir = SIMD if model == "simd" else SRC
    folders = sorted((RESULTS/model).glob("*/metadata.json"), reverse=True)
    campaign = None
    for file in folders:
        meta = json.loads(file.read_text())
        if meta.get("completa") and not meta.get("validacion") and (
            meta["campana"] == args.campaign if args.campaign else
            meta["epocas"] == args.epochs and meta["imagenes"] == [args.images]
        ):
            campaign = file.parent
            break
    if campaign is None:
        raise ValueError("No hay una campaña compatible para perf")
    if args.repetitions < 1:
        raise ValueError("Repeticiones debe ser positivo")
    cpu = args.cpu
    allowed = os.sched_getaffinity(0)
    pmu_root = Path("/sys/bus/event_source/devices")
    hybrid = (pmu_root/"cpu_core").exists() and (pmu_root/"cpu_atom").exists()
    if cpu is None:
        if hybrid:
            raise ValueError("Procesador híbrido. Seleccione CPU y, si hace falta, PERF_EVENTS.")
        cpu = min(allowed)
    if cpu not in allowed:
        raise ValueError(f"CPU {cpu} fuera de la afinidad disponible")
    pmu = "cpu"
    if hybrid:
        for kind in ("cpu_core", "cpu_atom"):
            ranges = (pmu_root/kind/"cpus").read_text().strip().split(",")
            if any(int(bounds[0]) <= cpu <= int(bounds[-1]) for bounds in (r.split("-") for r in ranges)):
                pmu = kind
                break
        if pmu == "cpu":
            raise ValueError(f"No se identificó la PMU de la CPU {cpu}")
    events = args.perf_events
    if hybrid:
        events = ",".join(event if "/" in event else f"{pmu}/{event}/" for event in events.split(","))
        if any(not event.startswith(pmu+"/") for event in events.split(",")):
            raise ValueError(f"Los eventos deben corresponder a la PMU {pmu}")
    if args.perf_fp64:
        if pmu != "cpu_core":
            raise ValueError("PERF_FP64 requiere un P-core con los eventos FP64 de Intel Lunar Lake")
        events += "," + ",".join(f"{pmu}/{event}/" for event in FP64_EVENTS) + ",duration_time"

    stamp = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%S%fZ")
    folder = campaign/"profiles"/stamp
    folder.mkdir(parents=True)
    command = ["taskset", "-c", str(cpu), "perf", "stat", "--no-big-num", "-x", ";",
               "-e", events]
    env = {**os.environ, "LC_ALL": "C"}
    probe = folder/"preflight.csv"
    output = subprocess.run([*command,"-o",str(probe),"--","true"], cwd=cpu_dir,
                            env=env, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    (folder/"preflight.log").write_text(output.stdout)
    if output.returncode:
        raise ValueError(f"perf no puede abrir los contadores. Consulte {folder/'preflight.log'}")
    counters = perf_counts(probe)
    if args.perf_fp64:
        add_fp64_metrics(counters)
    executable = build/("main_simd" if model == "simd" else "main")
    run(["make", "-C", str(cpu_dir), f"BUILD_DIR={build}", executable])
    if sha(executable) != meta.get(f"{model}_sha256"):
        raise ValueError("El binario actual difiere de la campaña. Requiera una corrida con el mismo ejecutable.")
    initial = campaign/"inicial-f64.bin"
    if not initial.is_file():
        raise ValueError("Falta la precarga de la campaña")
    env_run = {**env,"DL_SEED":"1","DL_QUIET":"1","DL_H1":"128","DL_H2":"64",
               "DL_EVALUATE_ONLY":"0","DL_INITIAL_PARAMS":str(initial)}
    env_run.pop("DL_PARAMS",None)
    env_run["DL_TRAINING_CSV"] = str(build/"perfil-temporal.csv")
    for _ in warmup_runs(args.warmup, model):
        warm_env = {**env_run, "DL_SAMPLES": str(WARMUP_IMAGES)}
        run(["taskset","-c",str(cpu),str(executable),str(WARMUP_EPOCHS)], cpu_dir, env=warm_env)
    measured = []
    for config in groups(read_csv(campaign/"benchmark.csv")).values():
        row = config[0]
        images, epochs = row["imagenes_por_epoca"], row["epocas"]
        env_run["DL_SAMPLES"] = images
        for repetition in range(1,args.repetitions+1):
            raw = folder/f"{images}-{epochs}-{repetition}.csv"
            run([*command,"-o",str(raw),"--",str(executable),epochs], cpu_dir, env=env_run)
            counters = perf_counts(raw)
            if args.perf_fp64:
                add_fp64_metrics(counters)
            measured.append({**{k:row[k] for k in ("campana","modelo","config_id","imagenes_por_epoca","epocas")},
                             "repeticion_perfil":repetition,"cpu":cpu,"pmu":pmu,"alcance":"proceso",
                             **counters})
    save_meta(folder,{"campana":meta["campana"],"perf":run(["perf","--version"]).strip(),
                      "cpu":cpu,"pmu":pmu,"eventos":events,"ejecutable_sha256":sha(executable),
                      "alcance":"proceso completo, incluye preparación y salida",
                      "calentamiento":warmup_metadata(args.warmup), "completa":True})
    write_csv(folder/"profiling.csv",measured)
    print(folder)
