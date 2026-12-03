"""Captura IMC alrededor de un comando ejecutado con la identidad original."""
import csv
import math
import os
import statistics
from pathlib import Path

from .comun import run, write_csv
from .estadistica import mean_interval

BYTE_SCALES = {"Bytes": 1, "B": 1, "KiB": 1024, "MiB": 1048576, "GiB": 1073741824}


def rates(seconds, flops, byte_count):
    return {
        "gflops": flops / seconds / 1e9 if seconds and flops is not None else None,
        "ancho_banda_GB_s": byte_count / seconds / 1e9 if seconds and byte_count is not None else None,
        "intensidad_flop_byte": flops / byte_count if byte_count and flops is not None else None,
    }


def imc_counts(path, events, *, periodic=False):
    counts = {}
    elapsed = None
    last_interval = 0
    for row in csv.reader(path.read_text().splitlines(), delimiter=";"):
        if len(row) < 3:
            continue
        if periodic:
            if row[0] != "summary":
                if len(row) >= 6 and row[3].strip() in events:
                    timestamp = float(row[0])
                    if math.isfinite(timestamp):
                        last_interval = max(last_interval, timestamp)
                continue
            row = row[1:]
        value, unit, name, *extra = row
        name = name.strip()
        if periodic and name == "duration_time":
            continue
        if name == "duration_time" or name in events:
            try:
                number = float(value)
            except ValueError as error:
                raise ValueError(f"{name} devolvió {value.strip()}. Consulta {path}.") from error
            if not math.isfinite(number) or number < 0:
                raise ValueError(f"Conteo inválido para {name} en {path}")
            if name == "duration_time":
                if unit.strip() not in ("", "ns") or elapsed is not None:
                    raise ValueError(f"Duración ambigua en {path}")
                elapsed = number / 1e9
            elif unit.strip() in BYTE_SCALES and name not in counts and len(extra) >= 2 and float(extra[1]) >= 99.9:
                counts[name] = number * BYTE_SCALES[unit.strip()]
            else:
                raise ValueError(f"Unidad o cobertura inválida para {name} en {path}")
    # perf emite una última muestra parcial al terminar el comando.
    # En modo periódico, duration_time puede quedar sin contar en el resumen.
    if periodic:
        elapsed = last_interval
    if set(counts) != set(events) or not elapsed:
        raise ValueError(f"Captura IMC incompleta en {path}")
    if all(event.endswith("/data_total/") for event in events):
        return elapsed, None, None, round(sum(counts.values()))
    read = round(sum(value for name, value in counts.items() if name.endswith("/data_read/")))
    written = round(sum(value for name, value in counts.items() if name.endswith("/data_write/")))
    return elapsed, read, written, read + written


def imc_run(command, cwd, env, path, events, *, interval_ms=None):
    # perf escribe sobre un archivo del usuario y setpriv reduce privilegios antes de ejecutar la carga.
    path.touch(exist_ok=False)
    settings = [f"{key}={value}" for key, value in env.items()
                if key.startswith(("DL_", "OCL_", "IGC_", "NEO", "ZE_")) or key == "LC_ALL"]
    sampling = ["-I", str(interval_ms), "--summary"] if interval_ms else []
    counters = events if interval_ms else [*events, "duration_time"]
    prefix = ["sudo", "-n", "--", "/usr/bin/env", "LC_ALL=C", "/usr/bin/perf", "stat",
              "-a", *sampling, "--no-big-num", "-x", ";", "-e", ",".join(counters),
              "-o", str(path), "--", "/usr/bin/setpriv", "--reuid", str(os.getuid()),
              "--regid", str(os.getgid()), "--groups", ",".join(map(str, os.getgroups() or [os.getgid()])),
              "--no-new-privs", "/usr/bin/env", *settings]
    output = run([*prefix, *command], cwd, env=env)
    return output, imc_counts(path, events, periodic=bool(interval_ms))


def imc_events(folder, cwd, env):
    instances = sorted(Path("/sys/bus/event_source/devices").glob("uncore_imc_free_running_*"))
    errors = []
    for kinds in (("data_read", "data_write"), ("data_total",)):
        if not instances or not all((p/"events"/kind).is_file() for p in instances for kind in kinds):
            continue
        events = [f"{p.name}/{kind}/" for p in instances for kind in kinds]
        try:
            imc_run(["/usr/bin/sleep", "0.1"], cwd, env, folder/f"imc-{kinds[0]}-preflight.csv", events)
        except ValueError as error:
            errors.append(str(error))
        else:
            return events
    if not errors:
        raise ValueError("El kernel no expone eventos válidos uncore_imc_free_running_*.")
    raise ValueError("IMC no disponible. Ejecuta sudo -v en la terminal antes de PERF_IMC=1. "
                     + "\n".join(errors))


def system_memory(counts, flops, events):
    seconds, read, written, total = counts
    return {"intervalo_s": seconds, "operaciones_fp": flops, "bytes_lectura": read,
            "bytes_escritura": written, "bytes_dram": total,
            "fuente_memoria": ", ".join(events), "alcance_temporal": "proceso completo (ventana perf IMC)",
            "alcance_memoria": "DRAM sistema", "nivel_memoria": "DRAM",
            "metodo_medicion": "perf stat IMC, tasas derivadas",
            "estado_medicion": "total IMC medido; desglose no disponible" if read is None else "IMC medido",
            **rates(seconds, flops, total)}


def write_rate_summary(path, rows):
    configs = {}
    for row in rows:
        configs.setdefault(row["config_id"], []).append(row)
    summary = []
    for config_id, samples in configs.items():
        for metric in ("gflops", "gflops_estimados", "ancho_banda_GB_s", "intensidad_flop_byte",
                       "intensidad_logica_flop_byte", "eficiencia_roofline_pct"):
            values = [float(row[metric]) for row in samples if row.get(metric) not in (None, "")]
            if values:
                low, high = mean_interval(values)
                summary.append({"config_id": config_id, "metrica": metric, "n": len(values),
                                "media": statistics.fmean(values),
                                "desviacion": statistics.stdev(values) if len(values) > 1 else None,
                                "ic95_inferior": low, "ic95_superior": high})
    write_csv(path, summary)


if __name__ == "__main__":
    import argparse
    import sys

    parser = argparse.ArgumentParser(description="Mide la DRAM del sistema durante la tríada FP64.")
    parser.add_argument("executable")
    parser.add_argument("cpu")
    parser.add_argument("output", type=Path)
    parser.add_argument("--gpu", action="store_true")
    args = parser.parse_args()
    folder = args.output.resolve()
    cwd = Path.cwd()
    try:
        events = imc_events(folder, cwd, os.environ)
        raw = folder/"stream-imc.csv"
        command = ([args.executable, "--memory"] if args.gpu else
                   ["taskset", "-c", args.cpu, args.executable, "--stream"])
        _, capture = imc_run(command, cwd, os.environ, raw, events)
    except (ValueError, OSError) as error:
        parser.exit(1, f"ERROR: {error}\n")
    seconds, read, written, total = capture
    summary = folder/"techo-dram.csv"
    write_csv(summary, [{"cpu": args.cpu, "precision": "FP64", "alcance_memoria": "DRAM sistema",
                         "intervalo_s": seconds, "bytes_lectura": read, "bytes_escritura": written,
                         "bytes_dram": total, "pico_GB_s": total / seconds / 1e9}])
    print(summary.read_text(), end="")
    print(raw.read_text(), end="", file=sys.stderr)
