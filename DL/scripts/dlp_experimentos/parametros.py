"""Prepara los pesos iniciales y compara los resultados numéricos."""
import math
import struct
import statistics as stats
from pathlib import Path

from .comun import LAYERS, sha


def prepare_initial(prefix, target):
    """Pasa la precarga de Q20 a FP64 en el orden de Eigen y devuelve los hashes de origen."""
    # La precarga FPGA almacena matrices por fila, Eigen las lee por columna.
    files = {}
    values = []
    for layer, (rows, cols) in enumerate(LAYERS, 1):
        for kind, count in (("W", rows * cols), ("b", rows), ("lf", rows)):
            name = f"{kind}{layer}"
            path = Path(f"{prefix}_{name}_pre.hex")
            words = [int(value, 16) for value in path.read_text().split()]
            bits = 32 if kind == "lf" else 24
            if len(words) != count or any(not 0 <= n < 2**bits for n in words):
                raise ValueError(f"Precarga inválida: {path}")
            files[name] = sha(path)
            if kind == "lf":
                for index, word in enumerate(words):
                    expected = (1 ^ (0x9E3779B1 * ((layer - 1)*1024 + index + 1))) & 0xffffffff
                    if word != (expected or 1):
                        raise ValueError(f"La precarga {path} no corresponde a la semilla 1")
                continue
            decoded = [(word - (1 << 24) if word >= 1 << 23 else word) / (1 << 20)
                       for word in words]
            if kind == "W":
                decoded = [decoded[row*cols + col] for col in range(cols) for row in range(rows)]
            values.extend(decoded)
    target.write_bytes(struct.pack(f"={len(values)}d", *values))
    return files


def doubles(path):
    count = sum(rows * (cols + 1) for rows, cols in LAYERS)
    data = path.read_bytes()
    if len(data) != count * 8:
        raise ValueError(f"Cantidad inesperada de parámetros: {path}")
    values = struct.unpack(f"={count}d", data)
    if not all(map(math.isfinite, values)):
        raise ValueError(f"Parámetros no finitos: {path}")
    return values


def compare_floating(reference, measured):
    return parameter_errors(doubles(reference), doubles(measured))


def parameter_errors(reference, measured):
    errors = {"pesos": [], "sesgos": []}
    result = {}
    offset = 0
    for layer, (rows, cols) in enumerate(LAYERS, 1):
        for kind, key, count in (("pesos", "W", rows * cols), ("sesgos", "b", rows)):
            end = offset + count
            differences = [abs(a-b) for a, b in zip(reference[offset:end], measured[offset:end])]
            errors[kind].extend(differences)
            result.update({f"mae_{key}{layer}": stats.fmean(differences),
                           f"max_abs_{key}{layer}": max(differences)})
            offset = end
    for kind, differences in errors.items():
        result.update({f"mae_{kind}_final": stats.fmean(differences),
                       f"max_abs_{kind}_final": max(differences)})
    return result


def numerical(initial, seq, fixed, raw):
    """Verifica los parámetros FPGA antes de comparar con Sequential."""
    seq_values, fixed_values = doubles(seq), doubles(fixed)
    data = raw.read_bytes()
    if len(data) != len(seq_values) * 4:
        raise ValueError("Cantidad inesperada de parámetros FPGA")
    words = struct.unpack(f"<{len(seq_values)}i", data)
    device = []
    offset = 0
    for rows, cols in LAYERS:
        weights = words[offset:offset+rows*cols]
        device.extend(weights[row*cols + col]/2**20 for col in range(cols) for row in range(rows))
        offset += rows*cols
        device.extend(word/2**20 for word in words[offset:offset+rows])
        offset += rows
    if tuple(device) != fixed_values:
        raise ValueError("Los parámetros FPGA difieren del emulador fijo")
    return {**parameter_errors(seq_values, device),
            "mae_pesos_inicial": 0.0, "mae_sesgos_inicial": 0.0,
            "inicial_fuente": "precarga Q20 común; restauración contrastada por checksum final",
            "inicial_sha256": sha(initial)}
