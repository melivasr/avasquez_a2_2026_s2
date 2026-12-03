"""Generación de resúmenes y datos para la presentación."""
import json
import math

from .comun import DL, RESULTS, read_csv, write_csv
from .estadistica import groups, summarize
from .parametros import compare_floating


def compare_gpu_fpga(data):
    """Compara validaciones que comparten carga, precarga y referencia Sequential."""
    fpga = {}
    for item in data["fpga"]:
        for row in item.get("validation", []):
            path = DL / item["folder"].removeprefix("../") / f'final-{row["repeticion"]}.bin'
            if row.get("sequential_final_sha256") and path.is_file():
                fpga[row["config_id"], row["sequential_final_sha256"], row["repeticion"]] = (path, row["campana"])
    for item in data["gpu"]:
        folder = DL / item["folder"].removeprefix("../")
        pairs = []
        for row in item.get("validation", []):
            key = row["config_id"], row.get("sequential_final_sha256"), row["repeticion"]
            path = folder / f'final-{row["repeticion"]}.bin'
            if key in fpga and path.is_file():
                reference, campaign = fpga[key]
                pairs.append({"campana_gpu": row["campana"], "campana_fpga": campaign,
                              "config_id": key[0], "repeticion": key[2],
                              **compare_floating(reference, path)})
        if pairs:
            write_csv(folder/"validation_gpu_fpga.csv", pairs)
            item["validation_gpu_fpga"] = pairs


def roofline_ceilings():
    """Selecciona el último par completo de techos por núcleo."""
    ceilings = {}
    for dram_path in sorted((DL/"resultados-generados/roofline").glob("*/techo-dram.csv")):
        compute_path = dram_path.with_name("techos-computo.csv")
        if not compute_path.is_file():
            continue
        dram = next(iter(read_csv(dram_path)), {})
        compute = next(iter(read_csv(compute_path)), {})
        if dram.get("alcance_memoria") == "DRAM sistema" and dram.get("precision") == compute.get("precision") == "FP64":
            resource = compute.get("gpu_modelo") or dram["cpu"]
            ceilings[resource, "FP64"] = (compute, dram, str(dram_path.parent.relative_to(DL)))
    return ceilings


def roofline_points_data():
    """Fija los techos de las campañas comparadas."""
    root = DL/"resultados-generados"/"roofline"
    ceilings = {}
    for name in ("cpu-0-20261202T173356Z-QFWYjP", "gpu-20261202T173957Z-WLinSp"):
        path = root/name
        compute, = read_csv(path/"techos-computo.csv")
        dram, = read_csv(path/"techo-dram.csv")
        ceilings[compute.get("gpu_modelo") or dram["cpu"], "FP64"] = (
            compute, dram, str(path.relative_to(DL)))
    return ceilings


def reviewed_ceilings(folder, reference, model, gpu):
    device = gpu or "0"
    compute, dram, _ = reference[device, "FP64"]
    kind = "gpu" if gpu else "cpu"
    if gpu:
        key = "pico_gflops"
    elif model == "simd":
        key = "pico_avx2_fma_gflops"
    else:
        key = "pico_escalar_fma_gflops"
    samples = [float(row["gflops"]) for row in read_csv(folder/f"computo-{kind}.csv")
               if row["modo"] == model]
    if len(samples) != 5:
        raise ValueError(f"Se requieren cinco muestras de cómputo válidas para {model}")
    memory = folder/f"imc-{kind}"/"resumen.csv"
    rates = [float(row["GB_s"]) for row in read_csv(memory)] if memory.is_file() else []
    if len(rates) == 5:
        dram = {**dram, "pico_GB_s": max(rates)}
    return {(device, "FP64"): ({**compute, key: max(samples)}, dram, str(folder))}, len(rates) == 5


def roofline_points(model, profiles, ceilings, gpu=None):
    peak_key = "pico_avx2_fma_gflops" if model == "simd" else "pico_escalar_fma_gflops"
    if gpu:
        peak_key = "pico_gflops"
    points = []
    for row in profiles:
        cpu = row.get("cpu")
        ceiling = ceilings.get((gpu or (str(cpu) if cpu is not None else None), row.get("precision")))
        if not ceiling or row.get("alcance_memoria") != "DRAM sistema":
            continue
        compute, dram, source = ceiling
        values = [row.get("gflops"), row.get("intensidad_flop_byte"), compute.get(peak_key), dram.get("pico_GB_s")]
        if not all(values):
            continue
        gflops, intensity, peak, bandwidth = map(float, values)
        if not all(math.isfinite(value) and value > 0 for value in (gflops, intensity, peak, bandwidth)):
            continue
        transition = peak / bandwidth
        attainable = min(peak, bandwidth * intensity)
        points.append({**row, "pico_gflops": peak, "pico_GB_s": bandwidth,
                       "fuente_techos": source, "punto_transicion": transition,
                       "rendimiento_alcanzable_gflops": attainable,
                       "eficiencia_roofline_pct": 100 * gflops / attainable,
                       "region_roofline": "Memory bound" if intensity < transition else "Compute bound"})
    return points


def complete_profile(path, require_metadata=False):
    metadata = path.with_name("metadata.json")
    if not metadata.is_file():
        return not require_metadata
    return json.loads(metadata.read_text()).get("completa", True)


def report():
    """Toma las ejecuciones terminadas y actualiza los resúmenes y el archivo data.js que usa la vista de defensa."""
    data = {model: [] for model in ("sequential", "simd", "gpu", "fpga")}
    baseline = {}
    ceilings = roofline_ceilings()
    for model in data:
        for metadata in sorted((RESULTS/model).glob("*/metadata.json")):
            folder = metadata.parent
            meta = json.loads(metadata.read_text())
            if not meta["completa"]:
                continue
            item = {"metadata": meta, "folder": "../" + str(folder.relative_to(DL)),
                    "rows": [], "summary": [], "convergence": []}
            if not meta["validacion"]:
                measured = read_csv(folder/"benchmark.csv")
                if model == "sequential":
                    baseline.update(groups(measured))
                reference = groups(measured) if model == "sequential" else baseline
                raw, summary, convergence = summarize(measured, reference)
                write_csv(folder/"summary.csv", summary)
                write_csv(folder/"convergence.csv", convergence)
                if meta["experimento"] == "B":
                    write_csv(folder/"scalability.csv", summary)
                item.update(rows=raw, summary=summary, convergence=convergence)
            for filename in ("training", "profiling", "jtag", "resources", "validation", "kernels", "roofline"):
                if (folder/f"{filename}.csv").exists():
                    item[filename] = read_csv(folder/f"{filename}.csv")
            if model in ("sequential", "simd"):
                profiles = sorted(folder.glob("profiles/*/profiling.csv"))
                valid = [path for path in profiles if complete_profile(path)]
                if valid:
                    item["profiling"] = read_csv(valid[-1])
                    analytical = valid[-1].with_name("analitico.csv")
                    if analytical.is_file():
                        item["analitico"] = read_csv(analytical)
                    roofline = valid[-1].with_name("roofline.csv")
                    if roofline.is_file():
                        item["roofline"] = read_csv(roofline)
            if model == "gpu":
                profiles = sorted(folder.glob("gpu-profiles/*/kernels.csv"))
                valid = [path for path in profiles if complete_profile(path, require_metadata=True)]
                if valid:
                    item["kernels"] = item["profiling"] = read_csv(valid[-1])
                    for name in ("end_to_end", "analitico", "roofline"):
                        path = valid[-1].with_name(f"{name}.csv")
                        if path.is_file():
                            item[name] = read_csv(path)
            counters = sorted(folder.glob("contadores/*/contadores.csv"))
            if counters:
                item["contadores"] = read_csv(counters[-1])
                if not item.get("roofline"):
                    item["roofline"] = [row for row in item["contadores"] if row["pico_gflops"] and row["pico_GB_s"]]
            if model in ("sequential", "simd") and not item.get("roofline"):
                points = roofline_points(model, item.get("profiling", []), ceilings)
                if points:
                    item["roofline"] = points
            if model == "gpu" and not item.get("roofline") and meta.get("gpu_modelo"):
                points = roofline_points(model, item.get("end_to_end", []), ceilings, meta["gpu_modelo"])
                if points:
                    item["roofline"] = points
            data[model].append(item)
    compare_gpu_fpga(data)
    output = DL / "defensa/data.js"
    output.write_text("window.METRICAS = " + json.dumps(data, ensure_ascii=False) + ";\n")
    print(output)
