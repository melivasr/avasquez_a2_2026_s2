"""Rutas del proyecto y utilidades de archivos y procesos."""
import csv
import hashlib
import json
import re
import subprocess
import tempfile
from pathlib import Path

DL = Path(__file__).resolve().parents[2]
RTL = DL / "rtl"
BOARD = RTL / "board"
SRC = DL / "src"
SIMD = DL / "simd"
RESULTS = DL / "resultados"
DATA = DL / "data/mnist"
RESTORE = DL / "resultados-generados/referencia/m2_hist/m2_hist"
SIZES = (100, 500, 1000, 2500, 5000, 10000, 20000, 30000, 60000)
SCALABILITY_EPOCHS = 5
WARMUP_IMAGES = 100
WARMUP_EPOCHS = 2
POINTS = (1, 5, 10, 15, 20, 25, 30)
LAYERS = ((128, 784), (64, 128), (10, 64))
PHASES = ("loadx", "forward", "delta", "backward", "update")


def warmup_runs(repetitions, model):
    """Anuncia el calentamiento y devuelve las corridas previas a la medición."""
    if repetitions:
        print(f"Calentamiento {model}: {repetitions} × {WARMUP_IMAGES} imágenes × {WARMUP_EPOCHS} épocas",
              flush=True)
    return range(repetitions)


def warmup_metadata(repetitions):
    return {"corridas": repetitions, "imagenes": WARMUP_IMAGES, "epocas": WARMUP_EPOCHS}


def run(command, cwd=DL, **kwargs):
    result = subprocess.run(command, cwd=cwd, text=True, stdout=subprocess.PIPE,
                            stderr=subprocess.STDOUT, **kwargs)
    if result.returncode:
        raise ValueError(f"{' '.join(map(str, command))}\n{result.stdout}")
    return result.stdout


def sha(path):
    h = hashlib.sha256()
    with path.open("rb") as file:
        for part in iter(lambda: file.read(1 << 20), b""):
            h.update(part)
    return h.hexdigest()


def digest(data):
    return hashlib.sha256(json.dumps(data, sort_keys=True).encode()).hexdigest()


def read_csv(path):
    with path.open(newline="") as file:
        return list(csv.DictReader(file))


def write_csv(path, rows):
    """Guarda todas las columnas y reemplaza el CSV cuando el nuevo archivo ya está completo."""
    if not rows:
        return
    fields = list(dict.fromkeys(key for row in rows for key in row))
    with tempfile.NamedTemporaryFile(mode="w", dir=path.parent, newline="", delete=False) as file:
        temp = Path(file.name)
        writer = csv.DictWriter(file, fields)
        writer.writeheader()
        writer.writerows(rows)
    temp.replace(path)


def event(output, pattern):
    """Busca el dato en la salida del comando y avisa si el patrón no aparece."""
    match = re.search(pattern, output, re.MULTILINE)
    if not match:
        raise ValueError(f"No se encontró la métrica {pattern} en la salida")
    return match.groups()


def save_meta(folder, meta):
    """Reemplaza metadata.json después de guardar todos los datos de la corrida."""
    tmp = folder / ".metadata.tmp"
    tmp.write_text(json.dumps(meta, indent=2, ensure_ascii=False) + "\n")
    tmp.replace(folder / "metadata.json")
