"""Punto de entrada para medir, perfilar y reportar campañas DLP."""
import argparse
import fcntl
import tempfile
from pathlib import Path

from dlp_experimentos.mediciones import measure
from dlp_experimentos.comun import BOARD, POINTS, RESTORE, RESULTS, SCALABILITY_EPOCHS, SIZES
from dlp_experimentos.cpu import profile_cpu
from dlp_experimentos.perfiles import import_counters, profile_gpu
from dlp_experimentos.reporte import report


def numbers(text):
    return tuple(map(int, text.split(",")))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("operation", choices=("measure", "validate", "profile", "import-profile", "report"))
    parser.add_argument("--model", choices=("sequential", "simd", "gpu", "fpga"), default="fpga")
    parser.add_argument("--experiment", choices=("A", "B"), default="A")
    parser.add_argument("--images", type=int, default=10000)
    parser.add_argument("--images-list", type=numbers, default=SIZES)
    parser.add_argument("--epochs", type=int)
    parser.add_argument("--repetitions", type=int, default=20)
    parser.add_argument("--gpu-p", type=int)
    parser.add_argument("--gpu-p-basis")
    parser.add_argument("--warmup", "--gpu-warmup", type=int, default=1)
    parser.add_argument("--checkpoints", type=numbers, default=POINTS)
    parser.add_argument("--restore", type=Path, default=RESTORE)
    parser.add_argument("--sof", type=Path, default=BOARD/"output_files/de1_soc_craft21.sof")
    parser.add_argument("--timeout-ms", type=int, default=900000)
    parser.add_argument("--campaign")
    parser.add_argument("--profile-csv", type=Path)
    parser.add_argument("--cpu", type=int)
    parser.add_argument("--perf-events", default="cycles,instructions,cache-references,cache-misses")
    parser.add_argument("--perf-fp64", action="store_true")
    parser.add_argument("--perf-imc", action="store_true")
    args = parser.parse_args()
    if args.warmup < 0:
        parser.error("El número de corridas de calentamiento no puede ser negativo")
    if args.gpu_p is not None or args.gpu_p_basis is not None:
        if (args.model != "gpu" or args.operation != "measure" or not args.gpu_p
                or args.gpu_p < 1 or not (args.gpu_p_basis or "").strip()):
            parser.error("GPU_P requiere un entero positivo y GPU_P_BASIS con su justificación")
    if args.epochs is None:
        args.epochs = SCALABILITY_EPOCHS if args.experiment == "B" else 30
    try:
        if args.operation == "report":
            report()
        else:
            args.validate = args.operation == "validate"
            if args.validate and (args.model == "sequential" or args.experiment != "A"):
                parser.error("La validación compara SIMD, GPU o FPGA con Sequential en el experimento A")
            RESULTS.mkdir(exist_ok=True)
            with (RESULTS/".benchmark.lock").open("a") as lock:
                try:
                    fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
                except BlockingIOError as error:
                    raise ValueError("Hay otra campaña de medición en curso") from error
                with tempfile.TemporaryDirectory() as build_dir:
                    if args.operation == "import-profile":
                        if args.model == "fpga":
                            parser.error("Importa contadores con sequential, simd o gpu")
                        import_counters(args)
                    elif args.operation == "profile":
                        if args.model == "gpu":
                            profile_gpu(args, Path(build_dir))
                        elif args.model in ("sequential", "simd"):
                            profile_cpu(args, Path(build_dir))
                        else:
                            parser.error("Usa profile con GPU, Sequential o SIMD")
                    else:
                        measure(args, Path(build_dir))
    except (ValueError, OSError, IndexError) as error:
        parser.exit(1, f"ERROR: {error}\n")

if __name__ == "__main__":
    main()
