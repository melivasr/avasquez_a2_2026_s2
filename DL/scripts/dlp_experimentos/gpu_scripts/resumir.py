#!/usr/bin/env python3
"""Lee <dir>/crudo.csv y escribe <dir>/resumen.csv.

Uso: python3 resumir.py [directorio=DL/resultados/gpu] [umbral_us_por_imagen=550]

* Speedup S = Ts/Tp contra el baseline (version cpu) del MISMO experimento, N y
  ancho de capas; se da con minimo/minimo y mediana/mediana. Eficiencia E = S/P.
* us_img = tiempo / (N * epocas).
* Regimen (rapido/lento): solo para la config GPU por defecto (H=128,64; P=128; G=100),
  segun us_img < umbral. n_rapido/n_lento cuentan las repeticiones de cada regimen.
* gflops_est_min = FLOP estimados por imagen (conteo del algoritmo, NO medido)
  por N*epocas, entre el tiempo minimo. Es una ESTIMACION.
"""
import csv, statistics, sys
from collections import defaultdict
from pathlib import Path

d = sys.argv[1] if len(sys.argv) > 1 else Path(__file__).resolve().parents[3] / "resultados/gpu"
umbral = float(sys.argv[2]) if len(sys.argv) > 2 else 550.0

tiempos, kern, epocas = defaultdict(list), defaultdict(list), {}
for r in csv.DictReader(open(f"{d}/crudo.csv")):
    if r["tiempo_us"] == "NA":
        continue
    k = (r["exp"], r["version"], int(r["N"]), int(r["P"]), int(r["G"]),
         int(r["H1"]), int(r["H2"]))
    tiempos[k].append(float(r["tiempo_us"]))
    epocas[k] = int(r["epocas"])
    if r["kernel_us"] != "NA":
        kern[k].append(float(r["kernel_us"]))

base = {}
for (exp, ver, n, p, g, h1, h2), v in tiempos.items():
    if ver == "cpu":
        base[(exp, n, h1, h2)] = (min(v), statistics.median(v))

def flop_img(h1, h2):
    macs = 784 * h1 + h1 * h2 + h2 * 10
    return 4 * macs + 2 * (h2 * 10 + h1 * h2)

cols = ["exp", "version", "N", "P", "G", "H1", "H2", "reps", "min_us", "mediana_us",
        "max_us", "us_img_min", "us_img_med", "speedup_min", "speedup_med",
        "eficiencia_min", "eficiencia_med", "n_rapido", "n_lento",
        "gflops_est_min", "kernel_mediana_us"]
with open(f"{d}/resumen.csv", "w", newline="") as f:
    w = csv.writer(f)
    w.writerow(cols)
    for k, v in sorted(tiempos.items()):
        exp, ver, n, p, g, h1, h2 = k
        e = epocas[k]
        mn, md, mx = min(v), statistics.median(v), max(v)
        s_min = s_med = e_min = e_med = ""
        b = base.get((exp, n, h1, h2))
        if ver == "gpu" and b:
            s_min, s_med = b[0] / mn, b[1] / md
            e_min, e_med = s_min / p, s_med / p
        nr = nl = ""
        if ver == "gpu" and (h1, h2, p, g) == (128, 64, 128, 100):
            ui = [t / (n * e) for t in v]
            nr, nl = sum(u < umbral for u in ui), sum(u >= umbral for u in ui)
        gf = flop_img(h1, h2) * n * e / mn / 1e3
        km = statistics.median(kern[k]) if kern.get(k) else ""
        w.writerow([exp, ver, n, p, g, h1, h2, len(v), mn, md, mx,
                    mn / (n * e), md / (n * e), s_min, s_med, e_min, e_med,
                    nr, nl, round(gf, 4), km])
print(f"Escrito {d}/resumen.csv")
