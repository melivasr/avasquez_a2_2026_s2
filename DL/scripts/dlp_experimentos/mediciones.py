"""Corre las pruebas y guarda los resultados de cada corrida."""
import platform
import re
import shutil
import tempfile
from datetime import datetime, timezone
from pathlib import Path

from .comun import (DATA, RESULTS, SCALABILITY_EPOCHS, SIMD, SRC, WARMUP_EPOCHS, WARMUP_IMAGES,
                    digest, event, run, save_meta, sha, warmup_metadata, warmup_runs, write_csv)
from .cpu import cpu_measure
from .fpga import board_resources, emulate, fpga, initialize_dataset
from .gpu import GPU, GPU_GROUP, GPU_LOCAL, gpu_measure
from .parametros import compare_floating, numerical, prepare_initial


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
    if args.experiment == "B" and args.epochs != SCALABILITY_EPOCHS:
        raise ValueError(f"La escalabilidad usa {SCALABILITY_EPOCHS} épocas fijas")
    if args.model == "fpga" and (args.epochs > 41 or max(sizes)*args.epochs > 300000):
        raise ValueError("La campaña excede el historial o el límite de muestras FPGA")
    if args.model == "gpu" and args.experiment == "A" and 0 in args.checkpoints:
        raise ValueError("GPU captura el historial de entrenamiento desde la época 1")
    paths = ("train-images-idx3-ubyte", "train-labels-idx1-ubyte")
    dataset = {name: sha(DATA/name) for name in paths}
    prefix = args.restore.resolve()
    sequential_exe, emulator_exe = build_dir/"main", build_dir/"emulador"
    cpu_dir = SIMD if args.model == "simd" else SRC
    cpu_exe = build_dir/"main_simd" if args.model == "simd" else sequential_exe
    if args.model == "gpu":
        cpu_dir, cpu_exe = GPU, build_dir/"mlp_gpu"
    target = emulator_exe if args.model == "fpga" else cpu_exe
    builds = [["make", "-C", str(cpu_dir), f"BUILD_DIR={build_dir}", target]]
    if args.validate:
        builds.append(["make", "-C", str(SRC), f"BUILD_DIR={build_dir}", sequential_exe])
    compilation = []
    for build in builds:
        build = list(map(str, build))
        compilation.extend(line for line in run([*build, "-n"]).splitlines() if " -std=" in line)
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
    if args.model == "gpu":
        meta.update(gpu_sha256=sha(cpu_exe), gpu_configuracion=f"local={GPU_LOCAL}, grupo={GPU_GROUP}")
        if args.gpu_p is not None:
            meta.update(gpu_p=args.gpu_p, gpu_p_justificacion=args.gpu_p_basis)
        gpu_identity = None
    warmups = 0 if args.validate else args.warmup
    meta["calentamiento"] = warmup_metadata(warmups)
    if args.model == "fpga":
        resources = board_resources(args.sof.resolve())
        meta.update(sof=str(args.sof.resolve()), emulador_sha256=sha(emulator_exe),
                    identidad_sof="SOF local indicado por el operador y verificado por manifiesto")
        cable, resident, events = initialize_dataset(max(max(sizes), WARMUP_IMAGES if warmups else 0))
        meta.update(cable=cable, mnist_residente=resident)
        write_csv(folder/"resources.csv", [{"campana": identifier, **resources}])
        write_csv(folder/"jtag.csv", [{"campana": identifier, **event} for event in events])
        if not args.validate:
            (folder/"capturas").mkdir()
    save_meta(folder, meta)
    if warmups:
        with tempfile.TemporaryDirectory() as warm_dir:
            work = Path(warm_dir)
            for _ in warmup_runs(warmups, args.model):
                if args.model == "gpu":
                    _, _, identity = gpu_measure(WARMUP_IMAGES, WARMUP_EPOCHS, initial, work, cpu_exe)
                    if gpu_identity is not None and identity != gpu_identity:
                        raise ValueError("La GPU o su precisión cambiaron durante el calentamiento")
                    gpu_identity = identity
                elif args.model == "fpga":
                    fpga(WARMUP_IMAGES, WARMUP_EPOCHS, prefix, work, resources["frecuencia_hz"], args.timeout_ms)
                else:
                    cpu_measure(WARMUP_IMAGES, WARMUP_EPOCHS, initial, work, cpu_exe, cwd=cpu_dir)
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
                row = {**base, "repeticion": repetition, "inicio_utc": datetime.now(timezone.utc).isoformat()}
                samples = images*args.epochs
                floating_final = work/"final.bin" if args.validate and args.model != "fpga" else None
                if args.model == "gpu":
                    history, duration, identity = gpu_measure(images, args.epochs, initial, work, cpu_exe, final=floating_final)
                    if gpu_identity is not None and identity != gpu_identity:
                        raise ValueError("La GPU o su precisión cambiaron durante la campaña")
                    gpu_identity = identity
                    meta.update(gpu_modelo=identity[0], precision=identity[1])
                    lanes = args.gpu_p
                    row.update(gpu_local=GPU_LOCAL, gpu_grupo=min(GPU_GROUP, images), precision=identity[1])
                elif args.model != "fpga":
                    history, duration = cpu_measure(images, args.epochs, initial, work, cpu_exe, cwd=cpu_dir, final=floating_final)
                    lanes = 4 if args.model == "simd" else 1
                else:
                    capture = not args.validate and repetition == 1
                    final = work/"fpga-q20.bin" if args.validate or capture else None
                    history, duration, lanes, profile, comm, output = fpga(
                        images, args.epochs, prefix, work, resources["frecuencia_hz"], args.timeout_ms, final)
                    if not args.validate:
                        stem = f"{images}-{args.epochs}-{repetition}"
                        captures = folder/"capturas"
                        shutil.copyfile(work/"fpga.csv", captures/f"{stem}-training.csv")
                        (captures/f"{stem}.log").write_text(output)
                        if capture:
                            checksum, = event(output, r"^Checksum FPGA: ([\da-f]+)")
                            target = captures/f"{images}-{args.epochs}-final-q20.bin"
                            shutil.copyfile(final, target)
                            row.update(checksum_fpga=checksum, parametros_finales=str(target.relative_to(folder)))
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
                                           "sequential_final_sha256": sha(seq),
                                           **numerical(initial, seq, fixed, final)})
                        # El dump fijo coincide con FPGA según la comprobación anterior.
                        shutil.copyfile(fixed, folder/f"final-{repetition}.bin")
                    if args.experiment in ("A", "B"):
                        profiles.append({**row, "muestras_procesadas": samples, **profile})
                    events.extend({**row, **entry} for entry in comm)
                if floating_final is not None:
                    seq = work/"seq-final.bin"
                    seq_hist, _ = cpu_measure(images, args.epochs, initial, work, sequential_exe, final=seq)
                    ref_mse, ref_acc = (float(seq_hist[-1][key]) for key in ("mse", "accuracy_pct"))
                    mse, acc = (float(history[-1][key]) for key in ("mse", "accuracy_pct"))
                    validation.append({**row, "precision": meta["precision"], "inicial_sha256": sha(initial),
                                       "sequential_final_sha256": sha(seq), "modelo_final_sha256": sha(floating_final),
                                       "mse_diferencia_absoluta": abs(mse-ref_mse),
                                       "mse_diferencia_relativa": abs(mse-ref_mse)/ref_mse if ref_mse else None,
                                       "accuracy_diferencia_pp": acc-ref_acc,
                                       **compare_floating(seq, floating_final)})
                    if args.model == "gpu":
                        shutil.copyfile(floating_final, folder/f"final-{repetition}.bin")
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
