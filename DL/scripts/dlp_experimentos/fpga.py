"""Configuración, medición y lectura de recursos de la FPGA."""
import re

from .comun import BOARD, DATA, PHASES, RTL, SRC, event, read_csv, run, sha


def board_resources(sof):
    """Verifica el manifiesto del SOF y lee la frecuencia, Fmax y los recursos que reporta Quartus."""
    manifest = BOARD / "output_files/compilacion.sha256"
    run(["sha256sum", "-c", "--quiet", str(manifest)], BOARD)
    built = BOARD / "output_files/de1_soc_craft21.sof"
    if sha(sof) != sha(built):
        raise ValueError("El SOF indicado no coincide con la compilación y sus reportes")
    stem = built.with_suffix("")
    fit = stem.with_suffix(".fit.summary")
    sta = stem.with_suffix(".sta.rpt")
    fit_text, sta_text = fit.read_text(), sta.read_text()
    if min(fit.stat().st_mtime, sta.stat().st_mtime) < (BOARD / "output_files/entradas.sha256").stat().st_mtime:
        raise ValueError("Reportes de Quartus anteriores a la compilación")
    result = {"sof_sha256": sha(sof), "fit_sha256": sha(fit), "sta_sha256": sha(sta)}
    for name, label in (("alm", "Logic utilization (in ALMs)"),
                        ("m10k", "Total RAM Blocks"), ("dsp", "Total DSP Blocks")):
        used, total = re.search(rf"{re.escape(label)}\s*:\s*([\d,]+) / ([\d,]+)", fit_text).groups()
        result.update({f"{name}_usados": int(used.replace(",", "")),
                       f"{name}_disponibles": int(total.replace(",", ""))})
    result["registros"] = int(re.search(r"Total registers\s*:\s*([\d,]+)", fit_text)[1].replace(",", ""))
    period = float(re.search(r"(?m)^; CORE_CLK\s*; Generated\s*; ([\d.]+)", sta_text)[1])
    result["frecuencia_hz"] = round(1e9 / period)
    fmax = re.findall(r"(?m)^;\s*([\d.]+) MHz\s*;\s*[\d.]+ MHz\s*;\s*CORE_CLK\s*;", sta_text)
    if fmax:
        result["fmax_core_mhz"] = min(map(float, fmax))
    return result


def make_fpga(target, **variables):
    output = run(["make", "-C", str(RTL), target,
                  *(f"{key.upper()}={value}" for key, value in variables.items())])
    for line in output.splitlines():
        if line.startswith(("Cable:", "SDRAM ", "Configuración verificada", "Estado:")):
            print(line, flush=True)
    return output


def transfer(stage, size, seconds):
    """Registra tiempo JTAG en ms y ancho de banda útil en MB/s decimales."""
    return {"etapa": stage, "bytes_utiles": size, "tiempo_ms": 1000*seconds,
            "ancho_banda_MB_s": size / seconds / 1e6 if size and seconds > 0 else None}


def emulate(images, epochs, initial, executable, evaluate=False, final=None):
    cmd = [str(executable), "fixed", str(epochs), f"--n={images}", f"--pesos={initial}",
           f"--datos={DATA}", "--redondeo=estocastico", "--semilla=1"]
    if evaluate:
        cmd += ["--evaluar"]
    if final:
        cmd += [f"--volcar={final}"]
    output = run(cmd, SRC)
    mse, acc = re.findall(r"MSE promedio: ([\deE.+-]+) \| Accuracy: ([\d.]+)%", output)[-1]
    return float(mse), float(acc), event(output, r"^Checksum parametros: ([\da-f]+)")[0].zfill(16)


def fpga(images, epochs, prefix, folder, hz, timeout, final=None):
    """Corre el entrenamiento por JTAG y devuelve el historial, el tiempo en ms, las lanes, el perfil y la salida del comando."""
    config = make_fpga("fpga-configure", epochs=epochs, images=images, restore=prefix, auto=1)
    restore_s, = event(config, r"Restauración JTAG: ([\d.]+) s")
    config_s, = event(config, r"Configuración y carga JTAG: ([\d.]+) s")
    path = folder / "fpga.csv"
    options = {"params_bin": final} if final else {}
    output = make_fpga("fpga-results", csv=path, timeout_ms=timeout, auto=1, **options)
    history = read_csv(path)
    if len(history) != epochs or any(
        (int(row["epoca"]), int(row["epocas"]), int(row["imagenes"]), int(row["hz"])) !=
        (index, epochs, images, hz) for index, row in enumerate(history, 1)
    ):
        raise ValueError("El historial JTAG no corresponde a la corrida solicitada")
    total = int(history[-1]["ciclos_cpu_total"])
    if not 0 < total <= 2**32 - 1:
        raise ValueError("Contador total fuera de rango")
    phase = {name: sum(int(row[name]) for row in history) for name in PHASES}
    busy = sum(int(row["busy"]) for row in history)
    measured = sum(int(row["ciclos_epoca"]) for row in history)
    if not sum(phase.values()) <= busy <= measured <= total:
        raise ValueError("Intervalos de los contadores de FPGA incompatibles")
    cycles = 0
    samples = images * epochs
    for row in history:
        cycles += int(row["ciclos_epoca"])
        row.update(ciclos_acumulados=cycles, tiempo_acumulado_ms=cycles*1000/hz,
                   accuracy_pct=100*float(row["accuracy"]))
    lanes = int(history[-1]["cfg"]) & 0xffff
    if not lanes:
        raise ValueError("CFG declaró cero lanes")
    profile = {"frecuencia_hz": hz, "ciclos_totales": total, "ciclos_por_imagen": total/samples,
               "ciclos_busy": busy, "utilizacion_acelerador_pct": 100*busy/total,
               "ancho_banda_sdram_MB_s": 785*samples*hz/phase["loadx"]/1e6,
               "tiempo_carga_imagen_ms": 1000*phase["loadx"]/hz/samples}
    for name, count in phase.items():
        profile.update({f"ciclos_{name}": count, f"tiempo_{name}_ms": 1000*count/hz,
                        f"porcentaje_{name}": 100*count/total})
    size, elapsed = event(output, r"Historial JTAG: (\d+) bytes, ([\d.]+) s")
    communication = [transfer("restauracion", 109588*4, float(restore_s)),
                     transfer("restauracion_y_configuracion", None, float(config_s)),
                     transfer("recuperacion_historial", int(size), float(elapsed))]
    if final is not None:
        elapsed, words = event(output, r"Recuperación JTAG: ([\d.]+) s \((\d+) palabras\)")
        if final.stat().st_size != int(words)*4:
            raise ValueError("El archivo de parámetros FPGA quedó incompleto")
        communication.append(transfer("recuperacion_parametros", int(words)*4, float(elapsed)))
    return history, 1000*total/hz, lanes, profile, communication, output


def initialize_dataset(required):
    """Revisa si MNIST ya está cargado y lo carga si hace falta. Devuelve el cable, el tamaño y los tiempos."""
    info = make_fpga("fpga-info", reset=1)
    cable, = event(info, r"^Cable: (.+)")
    status, count = event(info, r"SDRAM_STATUS=0x([\dA-F]+).*imágenes cargadas=(\d+)")
    status, count = int(status, 16), int(count)
    if not status & 1:
        raise ValueError("SDRAM sin inicializar")
    if status & 2:
        if count < required:
            raise ValueError(f"MNIST residente solo tiene {count} imágenes. Cargue explícitamente al menos {required}.")
        output = make_fpga("fpga-load-dataset", dataset_dir=DATA, dataset_count=count, verify=1)
    else:
        count = required
        output = make_fpga("fpga-load-dataset", dataset_dir=DATA, dataset_count=count)
    events = [transfer("mnist_" + step, int(size), float(seconds)) for step, size, seconds in
              re.findall(r"SDRAM (carga|verificación): (\d+) bytes, ([\d.]+) s", output)]
    if not events:
        raise ValueError("Falta confirmación de la verificación de MNIST")
    return cable, count, events
