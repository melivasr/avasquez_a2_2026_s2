"""Prepara los pesos iniciales y compara los resultados numéricos."""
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


def numerical(initial, seq, fixed, raw):
    """Compara los parámetros de FPGA con el emulador de punto fijo y calcula el MAE respecto a Sequential."""
    def doubles(path):
        data = path.read_bytes()
        return struct.unpack(f"={len(data)//8}d", data)

    seq_values, fixed_values = doubles(seq), doubles(fixed)
    data = raw.read_bytes()
    fpga_words = struct.unpack(f"<{len(data)//4}i", data)
    device = []
    errors = {"pesos": [], "sesgos": []}
    offset = 0
    layer_errors = {}
    for layer, (rows, cols) in enumerate(LAYERS, 1):
        weights = fpga_words[offset:offset+rows*cols]
        device.extend(weights[row*cols + col]/2**20 for col in range(cols) for row in range(rows))
        offset += rows*cols
        device.extend(word/2**20 for word in fpga_words[offset:offset+rows])
        for name, start, end in (("pesos", offset-rows*cols, offset), ("sesgos", offset, offset+rows)):
            differences = [abs(device[i]-seq_values[i]) for i in range(start, end)]
            errors[name].extend(differences)
            key = "W" if name == "pesos" else "b"
            layer_errors[f"mae_{key}{layer}"] = stats.fmean(differences)
        offset += rows
    if not len(seq_values) == len(fixed_values) == len(fpga_words) == offset:
        raise ValueError("Cantidad inesperada de parámetros")
    if tuple(device) != fixed_values:
        raise ValueError("Los parámetros FPGA difieren del emulador fijo")
    return {**layer_errors, "mae_pesos_final": stats.fmean(errors["pesos"]),
            "mae_sesgos_final": stats.fmean(errors["sesgos"]),
            "mae_pesos_inicial": 0.0, "mae_sesgos_inicial": 0.0,
            "inicial_fuente": "precarga Q20 común; restauración contrastada por checksum final",
            "inicial_sha256": sha(initial)}
