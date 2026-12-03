"""Capturas auxiliares GPU separadas de los tiempos de campaña."""
import csv
import json
import math
import os
import re
import shutil
import statistics
import subprocess
import time
from pathlib import Path

from .comun import DL, WARMUP_EPOCHS, WARMUP_IMAGES, write_csv
from .gpu import GPU, GPU_GROUP, GPU_LOCAL

VTUNE_METRICS = ("ocupacion_hilos", "xve_activo", "xve_bloqueado", "xve_inactivo",
                 "causas_espera", "cache_gpu", "bytes_lectura_gpu", "bytes_escritura_gpu",
                 "ancho_banda_gpu", "latencia_gpu", "frecuencia_gpu", "flops_fp64_gpu")
VTUNE_PERCENT = {"ocupacion_hilos": ("xve threads occupancy", "eu threads occupancy", "thread occupancy"),
                 "xve_activo": ("xve array:active", "eu array active"),
                 "xve_bloqueado": ("xve array:stalled", "eu array stalled"),
                 "xve_inactivo": ("xve array:idle", "eu array idle")}


def record(command, log, **kwargs):
    result = subprocess.run(command, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                            text=True, **kwargs)
    log.write_text(result.stdout)
    return result.returncode


def task_percentages(path):
    """Extrae columnas verificadas de una fila inequívoca de train."""
    lines = path.read_text().splitlines()
    for index, line in enumerate(lines):
        found = re.search(r"Computing Task([\t,])", line)
        if found:
            break
    else:
        return {}
    rows = list(csv.DictReader([line[found.start():], *lines[index+1:]], delimiter=found[1]))
    matches = [row for row in rows if any("computing task" in name.lower()
               and value and value.strip() == "train" for name, value in row.items() if name)]
    if len(matches) != 1:
        return {}
    available = {}
    for name, value in matches[0].items():
        if not name or not value:
            continue
        header, value = name.lower(), value.strip()
        number = re.fullmatch(r"(\d+(?:\.\d+)?)\s*%?", value)
        if not number:
            continue
        for metric, aliases in VTUNE_PERCENT.items():
            if any(header.startswith(alias+"(") for alias in aliases) and "%" in header and float(number[1]) <= 100:
                available[metric] = float(number[1]), name, "%"
        if header.startswith("xve stall reasons:") and "%" in header:
            available[name] = float(number[1]), name, "%"
        if header in ("gpu l3:miss ratio(%)", "instruction cache miss ratio(%)"):
            available[name] = float(number[1]), name, "%"
        if header.startswith(("gpu l3:average bandwidth, gb/s", "gpu memory bandwidth, gb/sec")):
            available[name] = float(number[1]), name, "GB/s"
        if header.startswith("xve instructions:"):
            available[name] = int(number[1]), name, "instrucciones XVE"
        if header == "computing task:simd width":
            available[name] = int(number[1]), name, "carriles"
    return available


def device_timeline(path):
    """Conserva solo eventos de dispositivo con duración explícita en la traza."""
    rows = []
    for event in json.loads(path.read_text()).get("traceEvents", []):
        name, duration = event.get("name", ""), event.get("dur")
        if (event.get("cat") != "gpu_op" or event.get("ph") != "X"
                or not isinstance(duration, (int, float)) or not math.isfinite(duration) or duration <= 0):
            continue
        if re.fullmatch(r"train(?:\d+)?(?:_\d+_\d+)?", name):
            category = "kernel train"
        elif name in ("clEnqueueReadBuffer", "clEnqueueWriteBuffer", "clEnqueueCopyBuffer"):
            category = "transferencia OpenCL"
        else:
            continue
        info = event.get("args", {})
        rows.append({"categoria": category, "evento": name, "inicio_traza_us": event.get("ts"),
                     "duracion_us": duration, "cola": info.get("queue_id"),
                     "correlacion": info.get("correlation_id"), "dispositivo": info.get("gpu_alias")})
    return rows


def engine_diagnostic(folder, executable, env, epochs):
    """Relaciona el adaptador y el motor con el cliente DRM del proceso OpenCL."""
    values = {}
    frequency = []
    clocks = {}
    start = time.monotonic()
    with (folder/"xe-cliente.log").open("w") as log:
        with subprocess.Popen([str(executable), str(epochs)], cwd=GPU, env=env,
                              stdout=log, stderr=subprocess.STDOUT) as child:
            while child.poll() is None:
                for descriptor in Path(f"/proc/{child.pid}/fdinfo").glob("*"):
                    try:
                        info = descriptor.read_text()
                    except (FileNotFoundError, PermissionError, ProcessLookupError):
                        continue
                    if "drm-driver:\txe" not in info:
                        continue
                    client = re.search(r"^drm-client-id:\s*(\d+)", info, re.M)
                    device = re.search(r"^drm-pdev:\s*(\S+)", info, re.M)
                    if not client or not device:
                        continue
                    for engine, value, unit in re.findall(
                            r"^(drm-(?:total-)?cycles-[^:\s]+|drm-engine-[^:\s]+):[ \t]*(\d+)(?:[ \t]+(\S+))?[ \t]*$",
                            info, re.M):
                        key = device[1], client[1], engine, unit
                        ticks = int(value)
                        if engine == "drm-cycles-ccs" and ticks > values.get(key, ticks):
                            pci = device[1]
                            if pci not in clocks:
                                clocks[pci] = sorted(Path(f"/sys/bus/pci/devices/{pci}").glob("tile*/gt*/freq*/act_freq"))
                            for clock in clocks[pci]:
                                try:
                                    mhz = int(clock.read_text())
                                except (OSError, ValueError):
                                    continue
                                frequency.append({"pci": pci, "segundos": time.monotonic()-start,
                                                  "frecuencia_MHz": mhz, "fuente": str(clock),
                                                  "alcance": "GT global; muestra con avance del cliente CCS"})
                        values[key] = ticks
                time.sleep(.01)
    rows = [{"pci": device, "cliente_drm": client, "contador": counter, "unidad": unit,
             "ultima_muestra": value, "alcance": "cliente DRM OpenCL; captura corta"}
            for (device, client, counter, unit), value in values.items()]
    write_csv(folder/"xe-cliente.csv", rows)
    write_csv(folder/"xe-frecuencia-activa.csv", frequency)
    active = {counter.removeprefix("drm-cycles-") for (_, _, counter, _), value in values.items()
              if counter.startswith("drm-cycles-") and value}
    return {device for device, _, _, _ in values}, active, child.returncode


def diagnose(folder, executable, initial, device, vtune_override, *, vtune_images=100, vtune_epochs=2, vtune_repetitions=1):
    diagnostics = folder/"gpu-auxiliar"
    diagnostics.mkdir()
    rows = []
    env = {key: value for key, value in os.environ.items() if not key.startswith("DL_")}
    env.update(DL_SAMPLES=str(WARMUP_IMAGES), DL_SEED="1", DL_H1="128", DL_H2="64",
               DL_QUIET="1", DL_INITIAL_PARAMS=str(initial), DL_LOCAL=str(GPU_LOCAL),
               DL_GROUP=str(GPU_GROUP), DL_TRAINING_CSV=str(diagnostics/"xe-training.csv"))

    def status(tool, metric, state, reason, **values):
        rows.append({"herramienta": tool, "metrica": metric, "estado": state,
                     "motivo": reason, "dispositivo": device, **values})

    try:
        xe_env = {**env, "DL_SAMPLES": str(vtune_images)}
        pci, active, code = engine_diagnostic(diagnostics, executable, xe_env, vtune_epochs)
        status("fdinfo xe", "motor del cliente", "capturado" if pci and not code else "no medido",
               "xe-cliente.csv contiene los contadores observados del cliente; la prueba incluye setup y copias"
               if pci and not code else "El cliente no expuso contadores DRM válidos")
        if (diagnostics/"xe-frecuencia-activa.csv").is_file() and not code:
            status("sysfs Xe", "frecuencia_gpu_durante_actividad_ccs", "capturado",
                   "xe-frecuencia-activa.csv; reloj del GT con avance del cliente OpenCL")
        pmus = [pmu for pmu in Path("/sys/bus/event_source/devices").glob("xe_*")
                if pmu.name.removeprefix("xe_").replace("_", ":") in pci]
        for pmu in pmus:
            xe_pmu(diagnostics, pmu, active, executable, env, status)
        if not pmus:
            for metric in ("engine-active-ticks", "engine-total-ticks", "gt-actual-frequency",
                           "gt-requested-frequency", "gt-c6-residency"):
                status("perf Xe", metric, "no medido", "No se identificó una PMU Xe del cliente OpenCL")
    except (OSError, ValueError) as error:
        status("Xe", "diagnóstico", "no medido", str(error))

    vtune = (shutil.which(vtune_override or "vtune") or
             (str(p) if (p := Path("/opt/intel/oneapi/vtune/latest/bin64/vtune")).is_file() else None))
    for rep in range(1, vtune_repetitions + 1 if vtune else 2):
        target = diagnostics/f"vtune-{rep}"
        target.mkdir()
        initial_row = len(rows)
        vtune_capture(target, executable, env.copy(), vtune, vtune_images, vtune_epochs, status)
        for row in rows[initial_row:]:
            row.update(imagenes=vtune_images, epocas=vtune_epochs, repeticion=rep,
                       ruta=str(target.relative_to(folder)))
    write_csv(diagnostics/"estado.csv", rows)
    grouped = {}
    for row in rows:
        if row["herramienta"] == "VTune" and "valor" in row:
            grouped.setdefault((row["metrica"], row["unidad"]), []).append(row["valor"])
    write_csv(diagnostics/"vtune-resumen.csv", [
        {"metrica": metric, "unidad": unit, "capturas_validas": len(values),
         "mediana": statistics.median(values), "minimo": min(values), "maximo": max(values)}
        for (metric, unit), values in grouped.items()
    ])


def vtune_capture(diagnostics, executable, env, vtune, vtune_images, vtune_epochs, status):
    reason = "VTune independiente no está instalado o no es ejecutable"
    percentages = {}
    events = []
    timeline_reason = reason
    if vtune:
        try:
            env["DL_SAMPLES"] = str(vtune_images)
            env["DL_TRAINING_CSV"] = str(diagnostics/"vtune-training.csv")
            mdapi = DL/"resultados-generados/vtune-libs"
            if (mdapi/"libigdmd.so").is_file():
                inherited = env.get("LD_LIBRARY_PATH")
                env["LD_LIBRARY_PATH"] = str(mdapi) + (f":{inherited}" if inherited else "")
            code = record([vtune, "-collect", "gpu-hotspots",
                           "-knob", "collect-programming-api=true",
                           "-knob", "characterization-mode=overview",
                           "-result-dir", str(diagnostics/"vtune"),
                           "--", str(executable), str(vtune_epochs)],
                          diagnostics/"vtune-captura.log", cwd=GPU, env=env, timeout=180)
            if code:
                reason = "gpu-hotspots falló; consulta vtune-captura.log"
                timeline_reason = reason
            else:
                code = record([vtune, "-report", "hotspots", "-group-by", "computing-task",
                               "-format", "csv", "-result-dir", str(diagnostics/"vtune")],
                              diagnostics/"vtune-reporte.csv", env=env, timeout=180)
                reason = ("Captura guardada; requiere validar contador, unidad y atribución a train"
                          if not code else "No se pudo exportar el informe por tarea")
                if not code:
                    percentages = task_percentages(diagnostics/"vtune-reporte.csv")
                trace = diagnostics/"vtune-timeline.json"
                timeline_code = record([vtune, "-report", "timeline", "-format", "json",
                                        "-report-output", str(trace),
                                        "-result-dir", str(diagnostics/"vtune")],
                                       diagnostics/"vtune-timeline.log", env=env, timeout=180)
                timeline_reason = ("Traza disponible para verificar eventos de dispositivo por invocación"
                                   if not timeline_code and trace.is_file()
                                   else "La versión no exportó la traza; consultar la vista Graphics de VTune y el log")
                if not timeline_code and trace.is_file():
                    events = device_timeline(trace)
                    write_csv(diagnostics/"vtune-eventos-dispositivo.csv", events)
        except (OSError, ValueError, subprocess.TimeoutExpired) as error:
            reason = str(error)
            timeline_reason = reason
    captured_groups = {"causas_espera": "xve stall reasons:",
                       "cache_gpu": "gpu l3:miss ratio",
                       "ancho_banda_gpu": "gpu memory bandwidth"}
    for metric in dict.fromkeys((*VTUNE_METRICS, *percentages)):
        if metric in percentages:
            value, column, unit = percentages[metric]
            status("VTune", metric, "medido en diagnóstico corto", "vtune-reporte.csv",
                   valor=value, unidad=unit, alcance="tarea OpenCL train", contador=column)
        elif metric in captured_groups and any(key.lower().startswith(captured_groups[metric])
                                               for key in percentages):
            status("VTune", metric, "medido en diagnóstico corto", "Ver los contadores desglosados en este CSV",
                   alcance="tarea OpenCL train")
        else:
            detail = "Overview no entregó una medida validada de latencia por acceso atribuible a train" \
                if metric == "latencia_gpu" and percentages else reason
            status("VTune", metric, "no medido en la campaña", detail)
    for metric, category in (("duraciones_individuales_train", "kernel train"),
                             ("tiempos_transferencia_opencl", "transferencia OpenCL")):
        selected = [event for event in events if event["categoria"] == category]
        if selected:
            status("VTune", metric, "medido en diagnóstico corto", "vtune-eventos-dispositivo.csv",
                   valor=sum(event["duracion_us"] for event in selected), unidad="us acumulados",
                   eventos=len(selected), alcance="eventos de dispositivo de la traza")
        else:
            status("VTune", metric, "no medido en la campaña", timeline_reason)


def xe_pmu(folder, pmu, active, executable, env, status):
    """Prueba selectores Xe y mide los que se pueden abrir durante una carga corta."""
    supported = []
    motors = {"rcs": 0, "ccs": 4}
    selectors = [f",engine_class={motors[name]},engine_instance=0"
                 for name in sorted(active & motors.keys())]
    event_specs = ("engine-active-ticks", "engine-total-ticks", "gt-actual-frequency",
                   "gt-requested-frequency", "gt-c6-residency")
    perf = ["sudo", "-n", "--", "env", "LC_ALL=C", "perf", "stat", "-a", "--no-big-num", "-x", ";"]
    for event in event_specs:
        applicable = selectors if event.startswith("engine-") else [""]
        if not applicable or not (pmu/"events"/event).is_file():
            status("perf Xe", event, "no medido", "Evento ausente o sin motor de cómputo identificado")
            continue
        for selector in applicable:
            spec = f"{pmu.name}/{event}{selector}/"
            log = folder/f"preflight-{event}{selector.replace(',', '-')}.csv"
            code = record([*perf, "-e", spec, "--", "sleep", "0.25"], log)
            if not code and re.search(r"(?m)^\s*\d+(?:\.\d+)?;", log.read_text()):
                supported.append(spec)
            else:
                status("perf Xe", spec, "no medido", f"Preflight inválido: {log.name}")
    if not supported:
        return
    log = folder/"xe-pmu.csv"
    groups = ",".join(map(str, os.getgroups() or [os.getgid()]))
    settings = {**env, "DL_TRAINING_CSV": str(folder/"xe-pmu-training.csv")}
    args = [f"{key}={value}" for key, value in settings.items()
            if key.startswith(("DL_", "OCL_", "IGC_", "NEO", "ZE_"))]
    code = record([*perf, "-e", ",".join(supported), "-o", str(log), "--",
                   "setpriv", "--reuid", str(os.getuid()), "--regid", str(os.getgid()),
                   "--groups", groups, "--no-new-privs", "env", *args, str(executable), str(WARMUP_EPOCHS)],
                  folder/"xe-pmu.log", cwd=GPU)
    observed = {}
    if log.is_file():
        for row in csv.reader(log.read_text().splitlines(), delimiter=";"):
            if len(row) >= 5 and re.fullmatch(r"\d+(?:\.\d+)?", row[0].strip()):
                if row[4].strip() and float(row[4]) >= 99.9:
                    observed[row[2].strip()] = (row[0].strip(), row[1].strip())
    for spec in supported:
        value = observed.get(spec)
        if not value or code:
            status("perf Xe", spec, "no medido", "Captura corta inválida; consulta xe-pmu.log y xe-pmu.csv")
        else:
            status("perf Xe", spec, "medido en diagnóstico corto", "xe-pmu.csv",
                   valor=value[0], unidad=value[1], alcance="motor o dispositivo global")
