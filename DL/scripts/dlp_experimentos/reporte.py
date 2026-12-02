"""Generación de resúmenes y datos para la presentación."""
import json

from .comun import DL, RESULTS, read_csv, write_csv
from .estadistica import groups, summarize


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
            data[model].append(item)
    output = DL / "defensa/data.js"
    output.write_text("window.METRICAS = " + json.dumps(data, ensure_ascii=False) + ";\n")
    print(output)
