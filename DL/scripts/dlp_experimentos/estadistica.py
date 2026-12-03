"""Agrupación de observaciones, intervalos de confianza y resúmenes."""
import math
import random
import statistics as stats


def groups(rows):
    """Agrupa las repeticiones por identificador de configuración experimental."""
    result = {}
    for row in rows:
        result.setdefault(row["config_id"], []).append(row)
    return result


def quantile(values, q):
    ordered = sorted(values)
    index = q*(len(ordered)-1)
    low, high = math.floor(index), math.ceil(index)
    return ordered[low] + (index-low)*(ordered[high]-ordered[low])


def interval(values):
    return (quantile(values, .025), quantile(values, .975))


def bootstrap(current, baseline, same=False):
    """Toma muestras de las repeticiones del modelo y la referencia para estimar cuánto varía el speedup."""
    rng = random.Random(1234)
    speedups = []
    for _ in range(5000):
        time = stats.fmean(rng.choices(current, k=len(current)))
        if baseline:
            speedups.append(1.0 if same else stats.fmean(rng.choices(baseline, k=len(baseline)))/time)
    return speedups


def mean_interval(values):
    """IC t bilateral; tabla para muestras pequeñas y expansión para df > 30."""
    df = len(values) - 1
    if df < 1:
        return None, None
    critical = (12.7062, 4.30265, 3.18245, 2.77645, 2.57058, 2.44691, 2.36462,
                2.30600, 2.26216, 2.22814, 2.20099, 2.17881, 2.16037, 2.14479,
                2.13145, 2.11991, 2.10982, 2.10092, 2.09302, 2.08596, 2.07961,
                2.07387, 2.06866, 2.06390, 2.05954, 2.05553, 2.05183, 2.04841,
                2.04523, 2.04227)
    z = 1.959963984540054
    t = (critical[df-1] if df <= len(critical) else
         z + (z**3+z)/(4*df) + (5*z**5+16*z**3+3*z)/(96*df**2))
    margin = t * stats.stdev(values) / math.sqrt(len(values))
    mean = stats.fmean(values)
    return mean - margin, mean + margin


def summarize(rows, baseline):
    """Arma el resumen por configuración y calcula cómo cambia el promedio al sumar repeticiones."""
    raw, summary, convergence = [], [], []
    for config_id, group in groups(rows).items():
        first = group[0]
        identity = {key: first[key] for key in ("campana", "modelo", "config_id", "experimento",
                    "unidades_paralelas", "imagenes_por_epoca", "epocas", "muestras_procesadas")}
        times = [float(row["tiempo_total_ms"]) for row in group]
        base = baseline.get(config_id, [])
        base_times = [float(row["tiempo_total_ms"]) for row in base]
        n, p = len(times), int(first["unidades_paralelas"] or 0)
        same = first["modelo"] == "sequential"
        boot_speedups = bootstrap(times, base_times, same)
        mean = stats.fmean(times)
        median = stats.median(times)
        base_mean = stats.fmean(base_times) if base_times else None
        base_median = stats.median(base_times) if base_times else None
        speed = base_mean / mean if base_mean is not None else None
        speed_median = base_median / median if base_median is not None else None
        speed_lo, speed_hi = interval(boot_speedups) if n > 1 and len(base_times) > 1 else (None, None)
        time_lo, time_hi = mean_interval(times)
        samples = {key: [float(row[key]) for row in group]
                   for key in ("throughput_img_s", "latencia_ms", "mse", "accuracy_pct")}
        throughput_lo, throughput_hi = mean_interval(samples["throughput_img_s"])
        base_mse = stats.fmean(float(row["mse"]) for row in base) if base else None
        base_acc = stats.fmean(float(row["accuracy_pct"]) for row in base) if base else None
        for index, row in enumerate(group, 1):
            raw.append({**row, "tiempo_secuencial_ms": base_mean,
                        "speedup": speed, "eficiencia_paralela": speed/p if speed is not None and p else None,
                        "mse_diferencia_absoluta": abs(float(row["mse"])-base_mse) if base else None,
                        "mse_diferencia_relativa": abs(float(row["mse"])-base_mse)/base_mse if base_mse else None,
                        "accuracy_diferencia_pp": float(row["accuracy_pct"])-base_acc if base else None})
            convergence.append({**identity, "repeticiones": index,
                                "tiempo_media_ms": stats.fmean(times[:index])})
        summary.append({**identity, "repeticiones": n, "tiempo_total_media_ms": mean,
                        "tiempo_total_mediana_ms": median,
                        "tiempo_total_min_ms": min(times), "tiempo_total_max_ms": max(times),
                        "tiempo_total_desviacion_ms": stats.stdev(times) if n > 1 else None,
                        "tiempo_total_ic95_inferior": time_lo, "tiempo_total_ic95_superior": time_hi,
                        "throughput_ic95_inferior": throughput_lo, "throughput_ic95_superior": throughput_hi,
                        "baseline_campana": base[0]["campana"] if base else None,
                        "tiempo_secuencial_media_ms": base_mean, "speedup_media": speed,
                        "tiempo_secuencial_mediana_ms": base_median, "speedup_mediana": speed_median,
                        "speedup_desviacion": stats.stdev(boot_speedups) if speed_lo is not None else None,
                        "speedup_ic95_inferior": speed_lo, "speedup_ic95_superior": speed_hi,
                        "eficiencia_media": speed/p if speed is not None and p else None,
                        "eficiencia_mediana": speed_median/p if speed_median is not None and p else None,
                        "eficiencia_desviacion": stats.stdev(boot_speedups)/p if speed_lo is not None and p else None,
                        "eficiencia_ic95_inferior": speed_lo/p if speed_lo is not None and p else None,
                        "eficiencia_ic95_superior": speed_hi/p if speed_hi is not None and p else None,
                        **{f"{key}_media": stats.fmean(values) for key, values in samples.items()},
                        **{f"{key}_mediana": stats.median(values) for key, values in samples.items()}})
    return raw, summary, convergence
