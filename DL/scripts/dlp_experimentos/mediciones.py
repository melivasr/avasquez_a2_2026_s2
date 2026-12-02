"""Corre las pruebas y guarda los resultados de cada corrida."""
import platform
import re
import tempfile
from datetime import datetime, timezone
from pathlib import Path

from .comun import DATA, RESULTS, SIMD, SRC, digest, event, run, save_meta, sha, write_csv
from .cpu import cpu_measure
from .fpga import board_resources, emulate, fpga, initialize_dataset
from .parametros import numerical, prepare_initial


def measure(args, build_dir):
    """Corre la comparación principal (A) o la prueba de escalabilidad (B).

    La compilación usa build_dir. Los CSV y los datos de la corrida quedan
    en resultados/<modelo>/<campaña>. El reporte toma las corridas que
    terminaron bien, según metadata.json."""
    if args.repetitions < 1 or args.epochs < 1:
        raise ValueError("Épocas y repeticiones deben ser positivas")
    sizes = args.images_list if args.experiment == "B" else (args.images,)
    if any(not 1 <= n <= 60000 for n in sizes) or len(set(sizes)) != len(sizes):
        raise ValueError("Configure tamaños únicos entre 1 y 60 000")
    if args.experiment == "B" and args.epochs != 1:
        raise ValueError("La escalabilidad usa una época")
    if args.model == "fpga" and (args.epochs > 41 or max(sizes)*args.epochs > 300000):
        raise ValueError("La campaña excede el historial o el límite de muestras FPGA")
    paths = ("train-images-idx3-ubyte", "train-labels-idx1-ubyte")
    dataset = {name: sha(DATA/name) for name in paths}
    prefix = args.restore.resolve()
    sequential_exe, emulator_exe = build_dir/"main", build_dir/"emulador"
    cpu_dir = SIMD if args.model == "simd" else SRC
    cpu_exe = build_dir/"main_simd" if args.model == "simd" else sequential_exe
    targets = [emulator_exe, sequential_exe] if args.validate else [
        emulator_exe if args.model == "fpga" else cpu_exe]
    build = ["make", "-C", str(cpu_dir), f"BUILD_DIR={build_dir}", *targets]
    compilation = [line for line in run([*build, "-n"]).splitlines() if " -std=" in line]
    run(build)
    # Cada corrida va en una carpeta distinta para cuidar los resultados anteriores.
    identifier = datetime.now(timezone.utc).strftime(f"{args.experiment}-%Y%m%dT%H%M%S%fZ")
    if args.validate:
        identifier = "validacion-" + identifier
    folder = RESULTS / args.model / identifier
    folder.mkdir(parents=True)
    initial = folder / "inicial-f64.bin"
    hashes = prepare_initial(prefix, initial)
    common = {"dataset": dataset, "precarga": hashes, "seed": 1, "learning_rate": .1,
              "orden": "primeras N imágenes, orden IDX", "topologia": [784,128,64,10]}
    meta = {"campana": identifier, "experimento": args.experiment, "modelo": args.model,
            "completa": False, "validacion": args.validate, "imagenes": sizes, "epocas": args.epochs,
            "repeticiones": args.repetitions, "checkpoints": sorted(set(args.checkpoints)),
            "commit": run(["git", "rev-parse", "HEAD"]).strip(),
            "working_tree": run(["git", "status", "--porcelain", "--untracked-files=normal"]).splitlines(),
            "hardware_host": platform.uname()._asdict(),
            "compilacion": " | ".join(compilation), **common}
    if Path("/proc/cpuinfo").exists():
        info = Path("/proc/cpuinfo").read_text()
        for name in ("model name", "cpu MHz"):
            match = re.search(rf"^{name}\s*:\s*(.+)", info, re.M)
            if match:
                meta["hardware_host"][name] = match[1]
    if args.model == "sequential" or args.validate:
        meta["sequential_sha256"] = sha(sequential_exe)
    save_meta(folder, meta)
    if args.model == "simd":
        meta.update(simd_sha256=sha(cpu_exe), precision="FP64", ancho_vector=4)
    if args.model == "fpga":
        resources = board_resources(args.sof.resolve())
        meta.update(sof=str(args.sof.resolve()), emulador_sha256=sha(emulator_exe),
                    identidad_sof="SOF local indicado por el operador y verificado por manifiesto")
        cable, resident, events = initialize_dataset(max(sizes))
        meta.update(cable=cable, mnist_residente=resident)
        write_csv(folder/"resources.csv", [{"campana": identifier, **resources}])
        write_csv(folder/"jtag.csv", [{"campana": identifier, **event} for event in events])
        save_meta(folder, meta)
    benchmarks, training, profiles, validation = [], [], [], []
    for images in sizes:
        with tempfile.TemporaryDirectory() as temp:
            work = Path(temp)
            # Si dos implementaciones corren con la misma carga, comparten este ID.
            config_id = digest({**common, "imagenes": images, "epocas": args.epochs,
                                "experimento": args.experiment})
            base = {"campana": identifier, "modelo": args.model, "config_id": config_id,
                    "experimento": args.experiment, "imagenes_por_epoca": images, "epocas": args.epochs}
            points = {p for p in args.checkpoints if 0 <= p <= args.epochs} | {args.epochs}
            # Medimos el estado inicial aparte, antes de cronometrar el entrenamiento.
            initial_eval = None
            if args.experiment == "A" and 0 in points:
                if args.model != "fpga":
                    hist, _ = cpu_measure(images, 1, initial, work, cpu_exe, evaluate=True, cwd=cpu_dir)
                    initial_eval = {k: hist[0][k] for k in ("mse", "accuracy_pct")}
                else:
                    mse, acc, _ = emulate(images, 1, initial, emulator_exe, evaluate=True)
                    initial_eval = {"mse": mse, "accuracy_pct": acc}
            for repetition in range(1, args.repetitions+1):
                print(f"{identifier} | {args.model} | {images} × {args.epochs} | repetición {repetition}", flush=True)
                row = {**base, "repeticion": repetition}
                samples = images*args.epochs
                if args.model != "fpga":
                    history, duration = cpu_measure(images, args.epochs, initial, work, cpu_exe, cwd=cpu_dir)
                    lanes = 4 if args.model == "simd" else 1
                else:
                    final = work/"fpga-q20.bin" if args.validate else None
                    history, duration, lanes, profile, comm, output = fpga(
                        images, args.epochs, prefix, work, resources["frecuencia_hz"], args.timeout_ms, final)
                    if args.validate:
                        fixed, seq = work/"fixed-final.bin", work/"seq-final.bin"
                        _, _, expected = emulate(images, args.epochs, initial, emulator_exe, final=fixed)
                        actual, = event(output, r"^Checksum FPGA: ([\da-f]+)")
                        if actual != expected:
                            raise ValueError(f"Checksum FPGA {actual} != emulador {expected}")
                        seq_hist, _ = cpu_measure(images, args.epochs, initial, work, sequential_exe, final=seq)
                        ref_mse, ref_acc = (float(seq_hist[-1][key]) for key in ("mse", "accuracy_pct"))
                        mse, acc = (float(history[-1][key]) for key in ("mse", "accuracy_pct"))
                        validation.append({**row, "checksum_fpga": actual, "checksum_emulador": expected,
                                           "mse_diferencia_absoluta": abs(mse-ref_mse),
                                           "mse_diferencia_relativa": abs(mse-ref_mse)/ref_mse if ref_mse else None,
                                           "accuracy_diferencia_pp": acc-ref_acc,
                                           **numerical(initial, seq, fixed, final)})
                    if args.experiment in ("A", "B"):
                        profiles.append({**row, "muestras_procesadas": samples, **profile})
                    events.extend({**row, **entry} for entry in comm)
                if duration <= 0 or len(history) != args.epochs:
                    raise ValueError("Medición incompleta")
                benchmarks.append({**row, "unidades_paralelas": lanes, "muestras_procesadas": samples,
                                   "tiempo_total_ms": duration, "throughput_img_s": samples*1000/duration,
                                   "latencia_ms": duration/samples, "mse": history[-1]["mse"],
                                   "accuracy_pct": history[-1]["accuracy_pct"],
                                   "ciclos_totales": profile["ciclos_totales"] if args.model == "fpga" else None,
                                   "ciclos_por_imagen": profile["ciclos_por_imagen"] if args.model == "fpga" else None})
                if args.experiment == "A":
                    if initial_eval is not None:
                        training.append({**row, "epoca": 0, "muestras_procesadas": 0,
                                         "tiempo_acumulado_ms": 0,
                                         "ciclos_acumulados": 0 if args.model == "fpga" else None,
                                         "metodo": "evaluacion_emulador_fijo" if args.model == "fpga" else "evaluacion",
                                         **initial_eval})
                    for entry in history:
                        epoch = int(entry["epoca"])
                        if epoch in points:
                            training.append({**row, "epoca": epoch, "muestras_procesadas": epoch*images,
                                             "metodo": "durante_entrenamiento", **{k: entry.get(k) for k in
                                             ("tiempo_acumulado_ms", "ciclos_acumulados", "mse", "accuracy_pct")}})
                if args.validate:
                    write_csv(folder/"validation.csv", validation)
                else:
                    write_csv(folder/"benchmark.csv", benchmarks)
                    write_csv(folder/"training.csv", training)
                    write_csv(folder/"profiling.csv", profiles)
                if args.model == "fpga":
                    write_csv(folder/"jtag.csv", [{**{"campana": identifier}, **event} for event in events])
    meta["completa"] = True
    save_meta(folder, meta)
    print(folder)
