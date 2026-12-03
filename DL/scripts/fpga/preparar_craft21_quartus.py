#!/usr/bin/env python3
"""Genera las imágenes del proyecto permanente y registra su procedencia."""

import argparse
from hashlib import sha256
import re
from pathlib import Path
from shutil import copyfile


def load_data(path, capacity):
    # Lee bytes en formato readmemh, incluso comentarios y direcciones @hex.
    text = re.sub(r"//[^\n]*|/\*.*?\*/", " ", path.read_text(), flags=re.S)
    image = bytearray(capacity)
    address = 0
    for token in text.split():
        if token.startswith("@"):
            address = int(token[1:], 16)
        else:
            value = int(token, 16)
            if not 0 <= value <= 255:
                raise ValueError(f"byte inválido en {path}: {token}")
            if 0 <= address < capacity:
                image[address] = value
            address += 1
    return image


def pack_data_words(byte_image, word_image, capacity):
    image = load_data(byte_image, capacity)
    with word_image.open("w") as output:
        for offset in range(0, capacity, 4):
            word = int.from_bytes(image[offset:offset + 4], "little")
            output.write(f"{word:08x}\n")


BOARD = Path(__file__).resolve().parents[2] / "rtl/board"
REVISION = "de1_soc_craft21"
DATA_RAM_WORDS = 512  # RAM_ADDR_WIDTH=11 en el top de placa.
OUTPUT = BOARD / "output_files"
SOF = OUTPUT / f"{REVISION}.sof"
MANIFEST = OUTPUT / "compilacion.sha256"
BEFORE = OUTPUT / "entradas.sha256"
QSF = BOARD / f"{REVISION}.qsf"


def lane_files():
    return [f"{kind}_{lane:02x}.hex" for lane in range(32) for kind in ("w", "b", "lf")]


def resource_files():
    return lane_files() + ["m2_hist_img.hex", "m2_hist_lbl.hex", "m2_hist_lut.hex"]


def prepare_resources(fixture):
    for name, expected in (("hash", ["f052da51f1c726b8"]), ("epocas", ["5511ed575", "0"])):
        reference = fixture / f"m2_hist_{name}.hex"
        if reference.read_text().lower().split() != expected:
            raise ValueError(f"Referencia m2_hist incorrecta: {reference}")
    resources = resource_files()
    for name in resources:
        if not (fixture / name).is_file():
            raise ValueError(f"Falta la precarga {fixture / name}")
    programs = BOARD / "programs"
    programs.mkdir(exist_ok=True)
    pack_data_words(fixture / "programs/data.hex", programs / "data_words.hex", 4 * DATA_RAM_WORDS)
    for name in resources:
        copyfile(fixture / name, BOARD / name)
    write_program()


def write_program():
    from gen_craft21_train import NOP, ROM_WORDS, dynamic_program, write_hex

    program = dynamic_program()
    if len(program) > ROM_WORDS:
        raise ValueError("El programa Craft21 excede la ROM")
    write_hex(BOARD / "programs/program.hex", program + [NOP] * (ROM_WORDS - len(program)), 8)


def inputs():
    assignments = re.findall(r"^set_global_assignment -name SYSTEMVERILOG_FILE (\S+)",
                             QSF.read_text(), flags=re.M)
    if not assignments:
        raise ValueError(f"No hay fuentes SystemVerilog en {QSF}")
    script_dir = "../../scripts/fpga"
    return sorted(set(assignments + resource_files() + [
        f"{REVISION}.qpf", f"{REVISION}.qsf", f"{REVISION}.sdc",
        "preparar_quartus.tcl", "registrar_quartus.tcl",
        "programs/program.hex", "programs/data_words.hex",
        f"{script_dir}/preparar_craft21_quartus.py",
        f"{script_dir}/gen_craft21_train.py",
    ]))


def manifest(paths):
    return "".join(f"{sha256((BOARD / path).read_bytes()).hexdigest()}  {path}\n"
                   for path in paths)


def before_compile():
    OUTPUT.mkdir(exist_ok=True)
    MANIFEST.unlink(missing_ok=True)
    required = resource_files() + ["programs/data_words.hex"]
    if any(not (BOARD / name).is_file() for name in required):
        raise ValueError("Faltan las precargas de placa. Ejecute preparar_craft21_quartus.py con el directorio m2_hist.")
    data_words = BOARD / "programs/data_words.hex"
    with data_words.open("r+") as image:
        contents = image.read()
        words = len(contents.splitlines())
        if words > DATA_RAM_WORDS:
            raise ValueError("La imagen de datos excede la RAM de placa")
        if words < DATA_RAM_WORDS:
            if contents and not contents.endswith("\n"):
                image.write("\n")
            image.write("00000000\n" * (DATA_RAM_WORDS - words))
    write_program()
    BEFORE.write_text(manifest(inputs()))
    print(f"Firmware actualizado. Entradas verificables en {BEFORE}")


def after_compile():
    current = manifest(inputs())
    if BEFORE.read_text() != current:
        raise ValueError("Las fuentes, asignaciones o imágenes cambiaron durante la compilación. Compile nuevamente.")
    if SOF.stat().st_mtime_ns < BEFORE.stat().st_mtime_ns:
        raise ValueError("El SOF es anterior a esta compilación")
    MANIFEST.write_text(current + manifest([f"output_files/{REVISION}.sof"]))
    # La cadena física tiene el HPS primero y la FPGA en el índice 2.
    (BOARD / f"{REVISION}_jtag.cdf").write_text(f"""JedecChain;
    FileRevision(JESD32A);
    DefaultMfr(6E);
    P ActionCode(Ign)
        Device PartName(SOCVHPS) MfrSpec(OpMask(0));
    P ActionCode(Cfg)
        Device PartName(5CSEMA5) Path("{OUTPUT.as_posix()}/") File("{SOF.name}") MfrSpec(OpMask(1));
ChainEnd;

AlteraBegin;
    ChainType(JTAG);
AlteraEnd;
""")
    print(f"SOF verificado: {SOF}. Manifiesto: {MANIFEST}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("fixture", type=Path, nargs="?", help="Directorio m2_hist generado por make fpga-prep")
    hook = parser.add_mutually_exclusive_group()
    hook.add_argument("--antes", action="store_true", help="Hook previo de Quartus")
    hook.add_argument("--despues", action="store_true", help="Hook posterior de Quartus")
    args = parser.parse_args()
    if (args.fixture is None) == (not args.antes and not args.despues):
        parser.error("Indique un directorio m2_hist o una opción de hook")
    try:
        if args.antes:
            before_compile()
        elif args.despues:
            after_compile()
        else:
            prepare_resources(args.fixture)
    except (OSError, ValueError) as error:
        parser.exit(1, f"{error}\n")


if __name__ == "__main__":
    main()
