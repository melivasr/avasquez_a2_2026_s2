"""Corre el binario OpenCL con la misma carga que el resto de los modelos."""
import os
from time import perf_counter

from .comun import DL, event, read_csv, run
from .memoria import imc_run

GPU = DL / "gpu"
GPU_LOCAL = 128
GPU_GROUP = 100


def gpu_measure(images, epochs, initial, folder, executable, *, final=None, profile_log=None,
                imc_path=None, memory_events=(), interval_ms=None):
    path = folder / "gpu-training.csv"
    env = {**os.environ, "DL_SEED": "1", "DL_SAMPLES": str(images), "DL_QUIET": "1",
           "DL_H1": "128", "DL_H2": "64", "DL_INITIAL_PARAMS": str(initial),
           "DL_TRAINING_CSV": str(path), "DL_LOCAL": str(GPU_LOCAL), "DL_GROUP": str(GPU_GROUP)}
    for name in ("DL_PARAMS", "DL_REF", "DL_SYNC", "DL_TRACE", "DL_PROFILE", "DL_FP32"):
        env.pop(name, None)
    if final is not None:
        env["DL_PARAMS"] = str(final)
    if profile_log is not None:
        env["DL_PROFILE"] = "1"
    command = [str(executable), str(epochs)]
    if imc_path is not None:
        output, capture = imc_run(command, GPU, env, imc_path, memory_events, interval_ms=interval_ms)
    else:
        start = perf_counter()
        output = run(command, GPU, env=env)
        capture = (perf_counter() - start, None, None, None)
    if profile_log is not None:
        profile_log.write_text(output)
    device, precision = event(output, r"^GPU: (.+) \| precision: (?:double|float) \((fp64|fp32)\)$")
    duration = int(event(output, r"^Tiempo total: (\d+) us")[0]) / 1000
    result = read_csv(path), duration, (device, precision.upper())
    return (*result, capture) if profile_log is not None else result
