"""Punto de entrada para medir, perfilar y reportar campañas DLP."""
import argparse
import fcntl
import tempfile
from pathlib import Path

from dlp_experimentos.mediciones import measure
from dlp_experimentos.comun import BOARD, POINTS, RESTORE, RESULTS, SIZES
from dlp_experimentos.cpu import profile_cpu
from dlp_experimentos.reporte import report


def numbers(text):
    return tuple(map(int, text.split(",")))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("operation", choices=("measure", "validate", "profile", "report"))
    parser.add_argument("--model", choices=("sequential", "simd", "fpga"), default="fpga")
    parser.add_argument("--experiment", choices=("A", "B"), default="A")
    parser.add_argument("--images", type=int, default=10000)
    parser.add_argument("--images-list", type=numbers, default=SIZES)
    parser.add_argument("--epochs", type=int, default=30)
    parser.add_argument("--repetitions", type=int, default=5)
    parser.add_argument("--checkpoints", type=numbers, default=POINTS)
    parser.add_argument("--restore", type=Path, default=RESTORE)
    parser.add_argument("--sof", type=Path, default=BOARD/"output_files/de1_soc_craft21.sof")
    parser.add_argument("--timeout-ms", type=int, default=900000)
    parser.add_argument("--campaign")
    parser.add_argument("--cpu", type=int)
    parser.add_argument("--perf-events", default="cycles,instructions,cache-references,cache-misses")
    args = parser.parse_args()
    try:
        if args.operation == "report":
            report()
        else:
            args.validate = args.operation == "validate"
            if args.validate and (args.model != "fpga" or args.experiment != "A"):
                parser.error("La validación usa FPGA y una configuración")
            RESULTS.mkdir(exist_ok=True)
            with (RESULTS/".benchmark.lock").open("a") as lock:
                try:
                    fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
                except BlockingIOError as error:
                    raise ValueError("Hay otra campaña de medición en curso") from error
                with tempfile.TemporaryDirectory() as build_dir:
                    if args.operation == "profile":
                        if args.model == "fpga":
                            parser.error("Use perfil CPU con sequential o simd")
                        profile_cpu(args, Path(build_dir))
                    else:
                        measure(args, Path(build_dir))
    except (ValueError, OSError, IndexError) as error:
        parser.exit(1, f"ERROR: {error}\n")

if __name__ == "__main__":
    main()
