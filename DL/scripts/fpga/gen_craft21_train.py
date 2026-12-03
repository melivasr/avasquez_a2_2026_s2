#!/usr/bin/env python3
"""Genera el programa Craft21 y los archivos de encendido de los 32 lanes."""

import argparse
from pathlib import Path

from preparar_craft21_quartus import pack_data_words


ROM_WORDS = 16384
NOP = 0x00580000
FREEZE = 0x00600000
SETMODE = 0x0e00000b
CLRSTAT = 0x0c00000b
LOADX = 0x0200000b


def reg(index):
    if not 0 <= index < 32:
        raise ValueError(f"invalid register x{index}")
    return index


def field(value, width, signed=False):
    minimum = -(1 << (width - 1)) if signed else 0
    maximum = (1 << (width - int(signed))) - 1
    if not minimum <= value <= maximum:
        raise ValueError(f"{value} does not fit in {width} bits")
    return value & ((1 << width) - 1)


def addi(rd, rs, immediate, variant=0):
    return ((field(immediate, 16, variant == 2) << 16) |
            (variant << 14) | (reg(rs) << 9) | (reg(rd) << 4) | 1)


def lw(rd, base, offset):
    offset = field(offset, 13, signed=True)
    high = (offset >> 5) << 20
    low = offset & 31
    return high | (1 << 19) | (low << 14) | (reg(rd) << 4) | (reg(base) << 9) | 2


def sw(rs, base, offset):
    offset = field(offset, 13, signed=True)
    high = (offset >> 5) << 20
    low = offset & 31
    return high | (reg(rs) << 14) | (low << 4) | (reg(base) << 9) | 2


def bne(rs1, rs2, words):
    offset = field(words, 13, signed=True)
    return ((offset >> 5) << 24) | (1 << 19) | (reg(rs2) << 14) | (
        reg(rs1) << 9) | ((offset & 31) << 4) | 6


def beq(rs1, rs2, words):
    offset = field(words, 13, signed=True)
    return ((offset >> 5) << 24) | (reg(rs2) << 14) | (
        reg(rs1) << 9) | ((offset & 31) << 4) | 6


def and_reg(rd, rs1, rs2):
    return (8 << 19) | (reg(rs2) << 14) | (reg(rs1) << 9) | (reg(rd) << 4)


def write_hex(path, values, digits):
    with path.open("w") as out:
        out.writelines(f"{value:0{digits}x}\n" for value in values)


def cmd_value(value):
    return [addi(2, 0, value >> 16, 1), addi(2, 2, value & 0xffff)]


def diagnose():
    return [sw(2, 0, 0x120), sw(3, 0, 0x124), sw(8, 0, 0x128)]


def issue_command(value, argument=None, limit=256, diagnostics=(), terminal_offset=None):
    program = [sw(argument, 1, 8)] if argument is not None else []
    program += [*cmd_value(value), addi(5, 0, limit), sw(2, 1, 4)]
    handler = [*diagnose(), *diagnostics]
    if terminal_offset is not None:
        handler += [addi(8, 8, 1), sw(8, 1, terminal_offset)]
    handler += [FREEZE]
    program += [
        lw(3, 1, 12), and_reg(4, 3, 6), bne(4, 0, 7),
        and_reg(4, 3, 7), beq(4, 9, 6 + len(handler)),
        addi(5, 5, -1, 2), bne(5, 0, -6),
        addi(8, 0, 2), bne(8, 0, 2), addi(8, 0, 1),
        *handler,
    ]
    return program


def pack_lanes(source, output):
    weights = [[0] * 4096 for _ in range(32)]
    biases = [[0] * 8 for _ in range(32)]
    seeds = [[0] * 8 for _ in range(32)]

    def load(name, count, bits):
        values = [int(word, 16) for word in Path(f"{source}_{name}_pre.hex").read_text().split()]
        if len(values) != count or any(not 0 <= v < (1 << bits) for v in values):
            raise ValueError(f"Dimensión o ancho incorrecto para {source}_{name}_pre.hex")
        return values

    weight_base = pass_base = 0
    for layer, (rows, cols) in enumerate(((128, 784), (64, 128), (10, 64)), start=1):
        w = load(f"W{layer}", rows * cols, 24)
        b = load(f"b{layer}", rows, 24)
        lf = load(f"lf{layer}", rows, 32)
        for row in range(rows):
            iteration, lane = divmod(row, 32)
            first = weight_base + iteration * cols
            weights[lane][first:first + cols] = w[row * cols:(row + 1) * cols]
            biases[lane][pass_base + iteration] = b[row]
            seeds[lane][pass_base + iteration] = lf[row]
        passes = (rows + 31) // 32
        weight_base += passes * cols
        pass_base += passes

    for lane in range(32):
        for kind, banks, digits in (("w", weights, 6), ("b", biases, 6), ("lf", seeds, 8)):
            write_hex(output / f"{kind}_{lane:02x}.hex", banks[lane], digits)


def train_program(images):
    # RAM 0x120–0x128: CMD, STATUS y motivo conforme al programa anterior.
    # RAM 0x130–0x134: época e imagen del diagnóstico.
    # RAM 0x140–0x14C: e² bajo, e² alto, hits, FINISHED.
    diagnostics = [sw(14, 0, 0x130), sw(10, 0, 0x134)]
    program = [addi(1, 0, 1, 1), addi(6, 0, 4), addi(7, 0, 3), addi(9, 0, 2),
               addi(14, 0, 0), addi(10, 0, -1, 2), addi(12, 0, 1)]
    program += issue_command(SETMODE, 12, diagnostics=diagnostics)
    program += issue_command(CLRSTAT, diagnostics=diagnostics)
    for image in range(images):
        program.append(addi(10, 0, image))
        program += issue_command(LOADX, 10, diagnostics=diagnostics)
        # Todos los gradientes se calculan antes de modificar parámetros.
        for cmd in (0x0400100B, 0x0400200B, 0x0400300B, 0x0600000B, 0x0800300B,
                    0x0800200B, 0x0A00300B, 0x0A00200B, 0x0A00100B):
            program += issue_command(cmd, limit=1024, diagnostics=diagnostics)
    for register_offset, ram_address in ((0x28, 0x140), (0x2C, 0x144), (0x30, 0x148)):
        program.extend([lw(3, 1, register_offset), sw(3, 0, ram_address)])
    return [*program, sw(12, 0, 0x14C), FREEZE]


# Una época se desenrolla en ROM. Cada imagen añade el mismo número de palabras.
MAX_IMAGES = (ROM_WORDS - len(train_program(0))) // (len(train_program(1)) - len(train_program(0)))


def dynamic_program(*, setmode=SETMODE, loadx_limit=1024):
    # 0x180 en adelante: 40 bytes por época, sin duplicar la RAM.
    diagnostics = [sw(14, 0, 0x130), sw(10, 0, 0x134)]
    program = [addi(1, 0, 1, 1), addi(6, 0, 4), addi(7, 0, 3), addi(9, 0, 2),
               addi(14, 0, 0), addi(10, 0, -1, 2), addi(12, 0, 1),
               lw(17, 1, 0x50), lw(18, 1, 0x54), addi(16, 0, 0x180)]
    program += issue_command(setmode, 12, diagnostics=diagnostics, terminal_offset=0x60)
    epoch = len(program)
    program += [addi(10, 0, 0), lw(19, 1, 0x5c)]
    program += issue_command(CLRSTAT, diagnostics=diagnostics, terminal_offset=0x60)
    image = len(program)
    program += issue_command(LOADX, 10, limit=loadx_limit, diagnostics=diagnostics, terminal_offset=0x60)
    for cmd in (0x0400100B, 0x0400200B, 0x0400300B, 0x0600000B, 0x0800300B,
                0x0800200B, 0x0A00300B, 0x0A00200B, 0x0A00100B):
        program += issue_command(cmd, limit=1024, diagnostics=diagnostics, terminal_offset=0x60)
    program.append(addi(10, 10, 1))
    program.append(bne(10, 18, image - len(program)))
    for index, offset in enumerate((0x28, 0x2c, 0x30, 0x10, 0x14, 0x18, 0x1c, 0x20, 0x24)):
        program.extend([lw(3, 1, offset), sw(3, 16, 4 * index)])
    sub_elapsed = (1 << 19) | (19 << 14) | (3 << 9) | (3 << 4)
    program += [lw(3, 1, 0x5c), sub_elapsed, sw(3, 16, 36),
                addi(16, 16, 40), addi(14, 14, 1)]
    program.append(bne(14, 17, epoch - len(program)))
    return [*program, sw(12, 1, 0x60), FREEZE]


def prepare_questa(output, reference, images):
    rtl = Path(__file__).resolve().parents[2] / "rtl"
    prefix = reference.name
    if not prefix.isascii() or not prefix.replace("_", "").isalnum():
        raise ValueError(f"Prefijo inválido para Questa: {prefix}")
    (output / "tb_craft21_questa.sv").write_text(
        "module tb_craft21_questa;\n"
        f'    tb_craft21_train #(.N({images}), .PRE("{prefix}")) test();\n'
        "endmodule\n"
    )
    (output / "run_questa.do").write_text(f"""# Ejecutar en el Transcript de Questa.
catch {{quit -sim}}
set rtl {{{rtl}}}
cd {{{output.resolve()}}}
if {{![file isdirectory questa_work]}} {{vlib questa_work}}
vmap craft21_work [file normalize questa_work]
set files [list]
foreach dir {{TOP DE IF MEM utils}} {{
    foreach src [glob [file join $rtl cpu $dir *.sv]] {{lappend files $src}}
}}
foreach module {{dl_periph dl_avalon motor_dl lane_mac rom_dataset delta_out sigmoide_lut}} {{
    lappend files [file join $rtl acelerador ${{module}}.sv]
}}
lappend files [file join $rtl craft21_dl_top.sv]
lappend files [file join $rtl cpu tb tb_craft21_train.sv]
lappend files tb_craft21_questa.sv
vlog -sv -work craft21_work {{*}}$files
vsim -t 1ps -onfinish stop -voptargs=+acc craft21_work.tb_craft21_questa
run -all
""")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("reference", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("images", type=int, metavar="N", help=f"Imágenes por época (1–{MAX_IMAGES})")
    args = parser.parse_args()
    if not 1 <= args.images <= MAX_IMAGES:
        parser.error(f"N debe estar entre 1 y {MAX_IMAGES}")
    program = train_program(args.images)
    programs = args.output / "programs"
    programs.mkdir(parents=True, exist_ok=True)
    pack_lanes(args.reference, args.output)
    write_hex(programs / "program.hex", program + [NOP] * (ROM_WORDS - len(program)), 8)
    write_hex(programs / "data.hex", bytes(65536), 2)
    pack_data_words(programs / "data.hex", programs / "data_words.hex", 65536)
    prepare_questa(args.output, args.reference, args.images)


if __name__ == "__main__":
    main()
