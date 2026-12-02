"""Mediciones de Sequential y SIMD, y captura opcional de contadores perf."""
import csv
import json
import os
import subprocess
from datetime import datetime, timezone
from pathlib import Path

from .comun import RESULTS, SIMD, SRC, event, read_csv, run, save_meta, sha, write_csv
from .estadistica import groups


def cpu_measure(images, epochs, initial, folder, executable, evaluate=False, final=None, cwd=SRC):
    """Ejecuta Sequential o SIMD y devuelve el historial por época y el tiempo de entrenamiento en ms."""
    path = folder / "cpu-training.csv"
    env = {**os.environ, "DL_SEED": "1", "DL_SAMPLES": str(images), "DL_QUIET": "1",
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
    perf_counts(probe)
    executable = build/("main_simd" if model == "simd" else "main")
    run(["make", "-C", str(cpu_dir), f"BUILD_DIR={build}", executable])
    if sha(executable) != meta.get(f"{model}_sha256"):
        raise ValueError("El binario actual difiere de la campaña. Requiera una corrida con el mismo ejecutable.")
    initial = campaign/"inicial-f64.bin"
    if not initial.is_file():
        raise ValueError("Falta la precarga de la campaña")
    measured = []
    for config in groups(read_csv(campaign/"benchmark.csv")).values():
        row = config[0]
        images, epochs = row["imagenes_por_epoca"], row["epocas"]
        env_run = {**env,"DL_SEED":"1","DL_SAMPLES":images,"DL_QUIET":"1",
                   "DL_EVALUATE_ONLY":"0","DL_INITIAL_PARAMS":str(initial)}
        env_run.pop("DL_PARAMS",None)
        # Guardamos las métricas en un CSV temporal para evitar que el programa vuelque los pesos.
        env_run["DL_TRAINING_CSV"] = str(build/"perfil-temporal.csv")
        for repetition in range(1,args.repetitions+1):
            raw = folder/f"{images}-{epochs}-{repetition}.csv"
            run([*command,"-o",str(raw),"--",str(executable),epochs], cpu_dir, env=env_run)
            measured.append({**{k:row[k] for k in ("campana","modelo","config_id","imagenes_por_epoca","epocas")},
                             "repeticion_perfil":repetition,"cpu":cpu,"pmu":pmu,"alcance":"proceso",
                             **perf_counts(raw)})
    save_meta(folder,{"campana":meta["campana"],"perf":run(["perf","--version"]).strip(),
                      "cpu":cpu,"pmu":pmu,"eventos":events,"ejecutable_sha256":sha(executable),
                      "alcance":"proceso completo, incluye preparación y salida",
                      "completa":True})
    write_csv(folder/"profiling.csv",measured)
    print(folder)
