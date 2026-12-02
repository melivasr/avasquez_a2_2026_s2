"""Generación de resúmenes y datos para la presentación."""
import json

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


def report():
    """Toma las ejecuciones terminadas y actualiza los resúmenes y el archivo data.js que usa la vista de defensa."""
    data = {model: [] for model in ("sequential", "simd", "gpu", "fpga")}
    baseline = {}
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
                if profiles:
                    item["profiling"] = read_csv(profiles[-1])
            if model == "gpu":
                profiles = sorted(folder.glob("gpu-profiles/*/kernels.csv"))
                valid = [path for path in profiles if (path.parent/"metadata.json").is_file()]
                if valid:
                    item["kernels"] = item["profiling"] = read_csv(valid[-1])
            counters = sorted(folder.glob("contadores/*/contadores.csv"))
            if counters:
                item["contadores"] = read_csv(counters[-1])
                item["roofline"] = [row for row in item["contadores"] if row["pico_gflops"] and row["pico_GB_s"]]
            data[model].append(item)
    compare_gpu_fpga(data)
    output = DL / "defensa/data.js"
    output.write_text("window.METRICAS = " + json.dumps(data, ensure_ascii=False) + ";\n")
    print(output)
